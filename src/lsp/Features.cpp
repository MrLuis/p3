// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Features.cpp - Folding ranges and semantic tokens ------------------===//
//
// Folding reads the text as it is now (it works while the file does not
// parse): comments, begin/case/try/record/class/... up to their end, repeat ..
// until, and {$region} and {$ifdef} sections. Semantic tokens colour the names
// the checker resolved, from the index of the last good analysis, mapped onto
// the current text by the lines the edit left alone.
//
//===----------------------------------------------------------------------===//

#include "p3/LSP/Refactor.h"
#include "p3/LSP/Server.h"

#include "llvm/ADT/StringExtras.h"
#include "llvm/Support/xxhash.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/FileSystem.h"

#include <algorithm>
#include <cctype>
#include <map>
#include <set>

using namespace p3;
using namespace p3::lsp;
using llvm::json::Array;
using llvm::json::Object;
using llvm::json::Value;

namespace {

bool identStart(char C) { return std::isalpha(static_cast<unsigned char>(C)) || C == '_'; }
bool identChar(char C) { return std::isalnum(static_cast<unsigned char>(C)) || C == '_'; }

struct Fold {
  unsigned Start, End; ///< lines, 0-based; End is the last line folded
  const char *Kind;    ///< "comment", "region" or null
};

} // namespace

Value Server::foldingRanges(const Object &P) {
  const Object *TD = P.getObject("textDocument");
  std::string Path;
  if (!TD || !TD->getString("uri") || !uriToPath(*TD->getString("uri"), Path))
    return Array();
  auto It = Docs.find(overlayKey(Path));
  if (It == Docs.end())
    return Array();
  llvm::StringRef T = It->second.Text;

  std::vector<Fold> Folds;
  unsigned Line = 0;
  struct Open {
    unsigned Line;
    int Kind; ///< 0 begin-like (ends with `end`), 1 repeat, 2 record-like (a `case` inside is a variant)
  };
  std::vector<Open> Stack;
  std::vector<unsigned> Regions, Ifs;
  std::string Prev; ///< the previous word (lowercase), or "=" / "packed" for the type keywords
  size_t I = 0, N = T.size();
  auto fold = [&](unsigned S, unsigned E, const char *K) {
    if (E > S)
      Folds.push_back({S, E, K});
  };
  auto lower = [](llvm::StringRef S) { return S.lower(); };
  while (I < N) {
    char C = T[I];
    if (C == '\n') {
      ++Line;
      ++I;
      continue;
    }
    if (C == '\'') { // a string: to the closing quote on the line
      ++I;
      while (I < N && T[I] != '\n') {
        if (T[I] == '\'') {
          if (I + 1 < N && T[I + 1] == '\'') {
            I += 2;
            continue;
          }
          ++I;
          break;
        }
        ++I;
      }
      Prev.clear();
      continue;
    }
    if (C == '/' && I + 1 < N && T[I + 1] == '/') {
      while (I < N && T[I] != '\n')
        ++I;
      continue;
    }
    bool Brace = C == '{', Paren = C == '(' && I + 1 < N && T[I + 1] == '*';
    if (Brace || Paren) {
      unsigned S = Line;
      size_t Begin = I;
      I += Paren ? 2 : 1;
      while (I < N) {
        if (Brace ? T[I] == '}' : (T[I] == '*' && I + 1 < N && T[I + 1] == ')'))
          break;
        if (T[I] == '\n')
          ++Line;
        ++I;
      }
      llvm::StringRef Body = T.substr(Begin, I - Begin);
      I = std::min(N, I + (Paren ? 2 : 1));
      if (Brace && Body.size() > 1 && Body[1] == '$') { // a directive
        std::string D = lower(Body.drop_front(2).take_while(identChar));
        if (D == "region")
          Regions.push_back(S);
        else if (D == "endregion") {
          if (!Regions.empty()) {
            fold(Regions.back(), Line, "region"); // (the whole region, its end too)
            Regions.pop_back();
          }
        } else if (D == "ifdef" || D == "ifndef" || D == "if" || D == "ifopt")
          Ifs.push_back(S);
        else if (D == "endif" || D == "ifend") {
          if (!Ifs.empty()) {
            fold(Ifs.back(), Line - 1, "region"); // ($endif stays visible)
            Ifs.pop_back();
          }
        }
      } else
        fold(S, Line, "comment");
      continue;
    }
    if (identStart(C)) {
      size_t B = I;
      while (I < N && identChar(T[I]))
        ++I;
      std::string W = lower(T.substr(B, I - B));
      if (B > 0 && T[B - 1] == '@') // (`@end` in an asm block is a label)
        W.insert(0, "@");
      if (W == "begin" || W == "try" || W == "asm")
        Stack.push_back({Line, 0});
      else if (W == "repeat")
        Stack.push_back({Line, 1});
      else if (W == "case") {
        if (Stack.empty() || Stack.back().Kind != 2)
          Stack.push_back({Line, 0});
      } else if (W == "record" || W == "object" || W == "class" || W == "interface" ||
                 W == "dispinterface") {
        // a type: after `=` (or `packed`), and not `class of`, `class;`, `class procedure`
        size_t J = I;
        while (J < N && (T[J] == ' ' || T[J] == '\t'))
          ++J;
        llvm::StringRef Rest = T.substr(J);
        std::string Next = lower(Rest.take_while(identChar));
        bool Forward = J < N && T[J] == ';';
        bool Modifier = W == "class" && (Next == "of" || Next == "procedure" || Next == "function" ||
                                         Next == "constructor" || Next == "destructor" ||
                                         Next == "operator" || Next == "var" || Next == "property");
        if ((Prev == "=" || Prev == "packed") && !Forward && !Modifier)
          Stack.push_back({Line, 2});
      } else if (W == "end") {
        if (!Stack.empty() && Stack.back().Kind != 1) {
          // the lines up to the one before `end`: the closing line stays visible
          fold(Stack.back().Line, Line - 1, nullptr);
          Stack.pop_back();
        }
      } else if (W == "until") {
        if (!Stack.empty() && Stack.back().Kind == 1) {
          fold(Stack.back().Line, Line - 1, nullptr);
          Stack.pop_back();
        }
      }
      Prev = W;
      continue;
    }
    if (C == '=')
      Prev = "=";
    else if (!std::isspace(static_cast<unsigned char>(C)))
      Prev.clear();
    ++I;
  }
  std::sort(Folds.begin(), Folds.end(), [](const Fold &A, const Fold &B) {
    return A.Start != B.Start ? A.Start < B.Start : A.End > B.End;
  });
  Array R;
  for (const Fold &F : Folds) {
    Object O{{"startLine", F.Start}, {"endLine", F.End}};
    if (F.Kind)
      O["kind"] = F.Kind;
    R.push_back(std::move(O));
  }
  return R;
}

namespace {

/// The legend: indexes into these are what a token carries.
const char *const TokenTypes[] = {"namespace", "type",     "class",    "interface", "struct",
                                  "enum",      "enumMember", "function", "method",    "property",
                                  "variable",  "parameter"};
const char *const TokenModifiers[] = {"declaration", "readonly", "defaultLibrary"};

int tokenType(SymKind K) {
  switch (K) {
  case SymKind::Program: case SymKind::Unit: return 0;
  case SymKind::Type: return 1;
  case SymKind::Class: return 2;
  case SymKind::Interface: return 3;
  case SymKind::Record: return 4;
  case SymKind::Enum: return 5;
  case SymKind::EnumMember: return 6;
  case SymKind::Routine: return 7;
  case SymKind::Method: case SymKind::Constructor: return 8;
  case SymKind::Property: return 9;
  case SymKind::Var: case SymKind::Const: case SymKind::Field: return 10;
  case SymKind::Param: return 11;
  case SymKind::Label: return -1;
  }
  return -1;
}

} // namespace

Value Server::semanticTokensLegend() {
  Array Types, Mods;
  for (const char *T : TokenTypes)
    Types.push_back(T);
  for (const char *M : TokenModifiers)
    Mods.push_back(M);
  return Object{{"tokenTypes", std::move(Types)}, {"tokenModifiers", std::move(Mods)}};
}

Value Server::semanticTokens(const Object &P) {
  std::shared_ptr<SymbolIndex> Idx;
  unsigned File;
  size_t Off = 0;
  Array Data;
  if (!queryTarget(P, Idx, File, Off, false))
    return Object{{"data", std::move(Data)}};
  EditMap M = editMap(*Idx, File);
  llvm::StringRef Text = Idx->Texts[File];
  if (!M.Same)
    Text = Docs.find(Idx->Files[File])->second.Text;

  struct Tok {
    size_t Begin, End;
    int Type;
    unsigned Mods;
  };
  std::vector<Tok> Toks;
  auto add = [&](unsigned Sym, unsigned B, unsigned E, bool Decl) {
    const Symbol &S = Idx->Symbols[Sym];
    int Ty = tokenType(S.Kind);
    if (Ty < 0)
      return;
    unsigned Mods = (Decl ? 1u : 0u) | (S.Kind == SymKind::Const || S.Kind == SymKind::EnumMember ? 2u : 0u);
    if (!Idx->LibraryDir.empty() && S.File < Idx->Files.size() &&
        llvm::StringRef(Idx->Files[S.File]).starts_with(Idx->LibraryDir))
      Mods |= 4u;
    size_t NB = B, NE = E;
    if (!M.Same && (!M.toNew(B, NB) || !M.toNew(E, NE)))
      return;
    if (NE <= NB || NE > Text.size() || Text.substr(NB, NE - NB).contains('\n'))
      return;
    Toks.push_back({NB, NE, Ty, Mods});
  };
  for (size_t S = 0; S < Idx->Symbols.size(); ++S)
    if (Idx->Symbols[S].File == File && Idx->Symbols[S].NameEnd > Idx->Symbols[S].NameBegin)
      add(static_cast<unsigned>(S), Idx->Symbols[S].NameBegin, Idx->Symbols[S].NameEnd, true);
  for (const Reference &R : Idx->Refs)
    if (R.File == File)
      add(R.Sym, R.Begin, R.End, false);
  std::sort(Toks.begin(), Toks.end(), [](const Tok &A, const Tok &B) { return A.Begin < B.Begin; });
  unsigned PrevLine = 0, PrevChar = 0;
  size_t PrevEnd = 0;
  bool First = true;
  for (const Tok &T : Toks) {
    if (!First && T.Begin < PrevEnd)
      continue; // (a name written twice for the same place)
    First = false;
    PrevEnd = T.End;
    Position B = positionAt(Text, T.Begin, Encoding), E = positionAt(Text, T.End, Encoding);
    unsigned DL = B.Line - PrevLine;
    unsigned DC = DL ? B.Character : B.Character - PrevChar;
    Data.push_back(DL);
    Data.push_back(DC);
    Data.push_back(E.Character - B.Character);
    Data.push_back(T.Type);
    Data.push_back(T.Mods);
    PrevLine = B.Line;
    PrevChar = B.Character;
  }
  return Object{{"data", std::move(Data)}};
}

Value Server::inlayHints(const Object &P) {
  std::shared_ptr<SymbolIndex> Idx;
  unsigned File;
  size_t Off = 0;
  Array R;
  if (!queryTarget(P, Idx, File, Off, false))
    return R;
  EditMap M = editMap(*Idx, File);
  llvm::StringRef Text = Idx->Texts[File];
  if (!M.Same)
    Text = Docs.find(Idx->Files[File])->second.Text;
  // the range the client shows (all of the text if it does not say)
  size_t From = 0, To = Text.size();
  if (const Object *Rg = P.getObject("range")) {
    auto at = [&](const Object *Pos) {
      Position Ps;
      Ps.Line = static_cast<unsigned>(Pos->getInteger("line").value_or(0));
      Ps.Character = static_cast<unsigned>(Pos->getInteger("character").value_or(0));
      return offsetAt(Text, Ps, Encoding);
    };
    if (const Object *S = Rg->getObject("start"))
      From = at(S);
    if (const Object *E = Rg->getObject("end"))
      To = at(E);
  }
  for (const InlayHint &H : Idx->Hints) {
    if (H.File != File)
      continue;
    size_t At = H.Offset;
    if (!M.Same && !M.toNew(H.Offset, At))
      continue;
    if (At < From || At > To)
      continue;
    Position Ps = positionAt(Text, At, Encoding);
    Object O{{"position", Object{{"line", Ps.Line}, {"character", Ps.Character}}},
             {"label", H.Label}};
    if (H.IsType)
      O["kind"] = 1;
    if (H.PadLeft)
      O["paddingLeft"] = true;
    R.push_back(std::move(O));
  }
  return R;
}

//===----------------------------------------------------------------------===//
// Quick fixes: from the diagnostics the client sends back (their messages),
// over the text as it is. Each is one edit to the file.
//===----------------------------------------------------------------------===//

std::vector<std::string> Server::usedUnitTexts(const std::string &File, llvm::StringRef Text) {
  // the units it uses, then the units they use, and so on: in the order the
  // clauses name them, at most 64
  std::map<std::string, std::string> Paths;
  forEachUnit(File, [&](const UnitInfo &U) { Paths.emplace(llvm::StringRef(U.Name).lower(), U.Path); });
  std::vector<std::string> Names = usedUnits(Text), Texts;
  std::set<std::string> Seen(Names.begin(), Names.end());
  for (size_t K = 0; K < Names.size(); ++K) {
    auto P = Paths.find(Names[K]);
    if (P == Paths.end())
      continue;
    std::string T;
    if (auto D = Docs.find(P->second); D != Docs.end())
      T = D->second.Text;
    else if (auto Buf = llvm::MemoryBuffer::getFile(P->second))
      T = (*Buf)->getBuffer().str();
    else
      continue;
    for (const std::string &N : usedUnits(T))
      if (Names.size() < 64 && Seen.insert(N).second)
        Names.push_back(N);
    Texts.push_back(std::move(T));
  }
  return Texts;
}

void Server::forEachUnit(const std::string &File,
                         llvm::function_ref<void(const UnitInfo &)> Fn) {
  unsigned FileNo;
  std::shared_ptr<SymbolIndex> Idx = indexFor(File, FileNo);
  std::vector<std::string> Dirs;
  if (Idx) {
    Dirs = Idx->SearchDirs;
    if (!Idx->LibraryDir.empty())
      Dirs.push_back(Idx->LibraryDir);
  } else {
    Dirs.push_back(llvm::sys::path::parent_path(File).str());
  }
  std::set<std::string> Seen{llvm::sys::path::stem(File).lower()};
  for (const std::string &Dir : Dirs) {
    std::error_code EC;
    std::vector<std::string> Paths;
    for (llvm::sys::fs::directory_iterator It(Dir, EC), End; !EC && It != End; It.increment(EC)) {
      llvm::StringRef Ext = llvm::sys::path::extension(It->path());
      if (Ext.equals_insensitive(".pas") || Ext.equals_insensitive(".pp"))
        Paths.push_back(It->path());
    }
    std::sort(Paths.begin(), Paths.end());
    for (const std::string &Path : Paths) {
      if (!Seen.insert(llvm::sys::path::stem(Path).lower()).second)
        continue;
      std::string Key = overlayKey(Path);
      // the editor's text if the unit is open, else the file's
      std::string Text;
      uint64_t Stamp;
      if (auto D = Docs.find(Key); D != Docs.end()) {
        Text = D->second.Text;
        Stamp = llvm::xxh3_64bits(Text) | 1;
      } else {
        llvm::sys::fs::file_status St;
        if (llvm::sys::fs::status(Path, St))
          continue;
        Stamp = (St.getLastModificationTime().time_since_epoch().count() * 31 + St.getSize()) << 1;
        if (auto C = UnitCache.find(Key); C != UnitCache.end() && C->second.Stamp == Stamp) {
          if (!C->second.Name.empty())
            Fn(C->second);
          continue;
        }
        auto Buf = llvm::MemoryBuffer::getFile(Path);
        if (!Buf)
          continue;
        Text = (*Buf)->getBuffer().str();
      }
      UnitInfo &U = UnitCache[Key];
      if (U.Stamp != Stamp) {
        UnitInterface I = scanUnitInterface(Text);
        U.Name = I.Name;
        U.Names = std::move(I.Names);
        U.Kinds = std::move(I.Kinds);
        U.Path = Key;
        std::string Low = llvm::StringRef(Text).lower();
        U.Keep = hasInitialization(Text) || Low.find("{$i ") != std::string::npos ||
                 Low.find("{$include ") != std::string::npos;
        U.Lower.clear();
        for (const std::string &N : U.Names)
          U.Lower.insert(llvm::StringRef(N).lower());
        U.Stamp = Stamp;
      }
      if (!U.Name.empty())
        Fn(U);
    }
  }
}

Value Server::codeActions(const Object &P) {
  Array R;
  const Object *TD = P.getObject("textDocument");
  const Object *Ctx = P.getObject("context");
  std::string Path;
  if (!TD || !Ctx || !TD->getString("uri") || !uriToPath(*TD->getString("uri"), Path))
    return R;
  auto It = Docs.find(overlayKey(Path));
  if (It == Docs.end())
    return R;
  static const llvm::json::Array NoDiags;
  const llvm::json::Array *Diags = Ctx->getArray("diagnostics");
  if (!Diags)
    Diags = &NoDiags;
  llvm::StringRef Text = It->second.Text;
  std::string URI = TD->getString("uri")->str();

  auto posOf = [&](const Object *O) {
    Position Ps;
    Ps.Line = static_cast<unsigned>(O->getInteger("line").value_or(0));
    Ps.Character = static_cast<unsigned>(O->getInteger("character").value_or(0));
    return Ps;
  };
  auto posJson = [](Position Ps) {
    return Object{{"line", Ps.Line}, {"character", Ps.Character}};
  };
  auto action = [&](const std::string &Title, const Value &Diag, Position B, Position E,
                    const std::string &NewText, bool Preferred) {
    Object Edit{{"range", Object{{"start", posJson(B)}, {"end", posJson(E)}}},
                {"newText", NewText}};
    Object A{{"title", Title},
             {"kind", "quickfix"},
             {"diagnostics", Array{Diag}},
             {"edit", Object{{"changes", Object{{URI, Array{std::move(Edit)}}}}}}};
    if (Preferred)
      A["isPreferred"] = true;
    R.push_back(std::move(A));
  };
  // class completion: the edits, in one action
  std::set<std::string> Completed; // the classes (lower case) already offered
  auto completion = [&](const ClassCompletion &CC, const Value *Diag) {
    if (!Completed.insert(llvm::StringRef(CC.ClassName).lower()).second)
      return;
    Array Edits;
    for (const TextEdit &Ed : CC.Edits) {
      Object Range{{"start", posJson(positionAt(Text, Ed.Begin, Encoding))},
                   {"end", posJson(positionAt(Text, Ed.End, Encoding))}};
      Edits.push_back(Object{{"range", std::move(Range)}, {"newText", Ed.NewText}});
    }
    Object A{{"title", "Complete class '" + CC.ClassName + "'"},
             {"kind", Diag ? "quickfix" : "refactor.rewrite"},
             {"edit", Object{{"changes", Object{{URI, std::move(Edits)}}}}}};
    if (Diag)
      A["diagnostics"] = Array{*Diag};
    R.push_back(std::move(A));
  };

  for (const Value &DV : *Diags) {
    const Object *D = DV.getAsObject();
    const Object *Rg = D ? D->getObject("range") : nullptr;
    auto Msg = D ? D->getString("message") : std::nullopt;
    if (!Rg || !Rg->getObject("start") || !Rg->getObject("end") || !Msg)
      continue;
    Position B = posOf(Rg->getObject("start")), E = posOf(Rg->getObject("end"));
    llvm::StringRef M = *Msg;

    // "method 'C.M' is declared but never implemented", "class 'C' has no method 'M'"
    if (M.starts_with("method '") && M.ends_with("' is declared but never implemented")) {
      llvm::StringRef Q = M.drop_front(8).drop_back(35);
      if (Q.contains('.'))
        if (auto CC = completeClassNamed(Text, Q.rsplit('.').first))
          completion(*CC, &DV);
    }
    if (M.starts_with("class '") && M.contains("' has no method '"))
      if (auto CC = completeClassNamed(
              Text, M.drop_front(7).take_until([](char C) { return C == '\''; })))
        completion(*CC, &DV);

    // "use of undeclared identifier 'X'", "unknown type name 'X'": the units
    // that declare it, added to `uses`
    for (llvm::StringRef Lead : {"use of undeclared identifier '", "unknown type name '"}) {
      if (!M.starts_with(Lead))
        continue;
      std::string Name = M.drop_front(Lead.size()).take_until([](char C) { return C == '\''; }).lower();
      std::vector<std::string> Used = usedUnits(Text), Units;
      forEachUnit(overlayKey(Path), [&](const UnitInfo &U) {
        if (U.Lower.count(Name) &&
            std::find(Used.begin(), Used.end(), llvm::StringRef(U.Name).lower()) == Used.end())
          Units.push_back(U.Name);
      });
      size_t At = offsetAt(Text, B, Encoding);
      for (size_t K = 0; K < Units.size() && K < 5; ++K)
        if (auto Ed = addToUses(Text, At, Units[K]))
          action("Add '" + Units[K] + "' to uses", DV, positionAt(Text, Ed->Begin, Encoding),
                 positionAt(Text, Ed->End, Encoding), Ed->NewText, Units.size() == 1);
    }

    // "...; did you mean 'name'?"
    size_t Q = M.find("did you mean '");
    if (Q != llvm::StringRef::npos) {
      llvm::StringRef Rest = M.substr(Q + 14);
      size_t End = Rest.find('\'');
      if (End != llvm::StringRef::npos && End > 0)
        action("Change to '" + Rest.substr(0, End).str() + "'", DV, B, E, Rest.substr(0, End).str(), true);
    }

    // "expected ';' between statements": the ';' goes where the next statement's
    // predecessor ends, which is where the diagnostic is
    if (M.starts_with("expected ';'")) {
      action("Insert ';'", DV, E, E, ";", true); // (the range is the token before it)
    }

    // "...need {$modeswitch NAME}": after the header's first ';'
    size_t MS = M.find("{$modeswitch ");
    if (MS != llvm::StringRef::npos) {
      llvm::StringRef Name = M.substr(MS + 13).take_while(identChar);
      if (!Name.empty() && !Text.contains("{$modeswitch " + Name.str())) {
        // the first ';' outside a comment or string: the end of `program x;`
        size_t I = 0;
        while (I < Text.size() && Text[I] != ';') {
          if (Text[I] == '{') {
            I = Text.find('}', I);
          } else if (Text.substr(I).starts_with("(*")) {
            size_t C = Text.find("*)", I);
            I = C == llvm::StringRef::npos ? C : C + 1;
          } else if (Text.substr(I).starts_with("//")) {
            I = Text.find('\n', I);
          }
          if (I == llvm::StringRef::npos)
            break;
          ++I;
        }
        if (I < Text.size()) {
          Position At = positionAt(Text, I + 1, Encoding);
          action("Add {$modeswitch " + Name.str() + "}", DV, At, At,
                 "\n{$modeswitch " + Name.str() + "}", false);
        }
      }
    }

    // "variable 'x' is declared but never used": the line, if it holds just that
    if (M.starts_with("variable '") && M.contains("is declared but never used")) {
      llvm::StringRef Name = M.substr(10).take_until([](char C) { return C == '\''; });
      size_t LB = offsetAt(Text, Position{B.Line, 0}, Encoding);
      size_t LE = Text.find('\n', LB);
      llvm::StringRef L = Text.substr(LB, LE == llvm::StringRef::npos ? llvm::StringRef::npos : LE - LB).rtrim();
      llvm::StringRef T = L.ltrim();
      if (T.starts_with(Name) && !identChar(T.size() > Name.size() ? T[Name.size()] : ' ') &&
          T.drop_front(Name.size()).ltrim().starts_with(":") && T.ends_with(";") &&
          !T.contains(',') && !T.contains('=') && LE != llvm::StringRef::npos)
        action("Remove the unused variable '" + Name.str() + "'", DV, Position{B.Line, 0},
               Position{B.Line + 1, 0}, "", false);
    }
  }
  // organise uses: from what the analysis saw (the text unchanged since) and
  // the words of the text
  unsigned FileNo;
  if (std::shared_ptr<SymbolIndex> Idx = indexFor(overlayKey(Path), FileNo);
      Idx && FileNo < Idx->Texts.size() && Idx->Texts[FileNo] == Text) {
    std::vector<std::string> Used = usedUnits(Text);
    std::map<std::string, unsigned> Words = wordsUsed(Text);
    std::vector<std::pair<size_t, size_t>> Ranges = usesRanges(Text);
    size_t Impl = implementationAt(Text);
    std::map<int, unsigned> ByFile; // what this file uses of each file's declarations
    for (const Reference &Ref : Idx->Refs) {
      if (Ref.File != FileNo || Ref.Sym >= Idx->Symbols.size())
        continue;
      bool InUses = false;
      for (auto [B, E] : Ranges)
        InUses |= B <= Ref.Begin && Ref.Begin < E;
      if (!InUses)
        ByFile[static_cast<int>(Idx->Symbols[Ref.Sym].File)] |=
            Impl == llvm::StringRef::npos || Ref.Begin < Impl ? 1 : 2;
    }
    std::map<std::string, UnitUse> Units;
    forEachUnit(overlayKey(Path), [&](const UnitInfo &U) {
      std::string Low = llvm::StringRef(U.Name).lower();
      int F = Idx->fileIndex(U.Path);
      if (F < 0 || std::find(Used.begin(), Used.end(), Low) == Used.end())
        return; // (a unit the analysis did not read: as it is)
      UnitUse &UU = Units[Low];
      UU.Names = U.Lower;
      UU.Initialization = U.Keep;
      UU.Where = ByFile.count(F) ? ByFile[F] : 0;
      for (const std::string &N : U.Lower)
        if (auto W = Words.find(N); W != Words.end())
          UU.Where |= W->second;
      if (auto W = Words.find(Low); W != Words.end())
        UU.Where |= W->second;
    });
    std::vector<TextEdit> Edits = organiseUses(Text, Units);
    if (!Edits.empty()) {
      Array Es;
      for (const TextEdit &Ed : Edits) {
        Object Range{{"start", posJson(positionAt(Text, Ed.Begin, Encoding))},
                     {"end", posJson(positionAt(Text, Ed.End, Encoding))}};
        Es.push_back(Object{{"range", std::move(Range)}, {"newText", Ed.NewText}});
      }
      R.push_back(Object{{"title", "Organise uses"},
                         {"kind", "source.organizeImports"},
                         {"edit", Object{{"changes", Object{{URI, std::move(Es)}}}}}});
    }
  }
  // from the class declaration, or a method body, at the start of the range
  if (const Object *Rg = P.getObject("range"); Rg && Rg->getObject("start"))
    if (auto CC = completeClassAt(Text, offsetAt(Text, posOf(Rg->getObject("start")), Encoding)))
      completion(*CC, nullptr);
  // implement an interface, override a virtual method: the class there (a
  // quick fix for an interface's methods not implemented)
  std::set<std::string> Implemented;
  std::optional<std::vector<std::string>> Others; // (read once)
  auto implementations = [&](size_t At, const Value *Diag) {
    if (!inClassDecl(Text, At))
      return;
    if (!Others)
      Others = usedUnitTexts(overlayKey(Path), Text);
    for (const Implementation &I : implementAt(Text, At, *Others)) {
      if (Diag && !llvm::StringRef(I.Title).starts_with("Implement interface"))
        continue;
      if (!Implemented.insert(I.Title).second)
        continue;
      Array Es;
      for (const TextEdit &Ed : I.Edits) {
        Object Range{{"start", posJson(positionAt(Text, Ed.Begin, Encoding))},
                     {"end", posJson(positionAt(Text, Ed.End, Encoding))}};
        Es.push_back(Object{{"range", std::move(Range)}, {"newText", Ed.NewText}});
      }
      Object A{{"title", I.Title},
               {"kind", Diag ? "quickfix" : "refactor.rewrite"},
               {"edit", Object{{"changes", Object{{URI, std::move(Es)}}}}}};
      if (Diag)
        A["diagnostics"] = Array{*Diag};
      R.push_back(std::move(A));
    }
  };
  for (const Value &D : *Diags)
    if (const Object *DO = D.getAsObject())
      if (auto Msg = DO->getString("message");
          Msg && Msg->starts_with("class '") && Msg->contains("' does not implement '"))
        if (const Object *DR = DO->getObject("range"); DR && DR->getObject("start"))
          implementations(offsetAt(Text, posOf(DR->getObject("start")), Encoding), &D);
  if (const Object *Rg = P.getObject("range"); Rg && Rg->getObject("start"))
    implementations(offsetAt(Text, posOf(Rg->getObject("start")), Encoding), nullptr);
  // change signature, at a heading's parameter or name: the edits when chosen
  if (const Object *Rg = P.getObject("range"); ResolveEdits && Rg && Rg->getObject("start")) {
    size_t At = offsetAt(Text, posOf(Rg->getObject("start")), Encoding);
    for (const SignatureChange &C : signatureChanges(URI, At))
      R.push_back(Object{{"title", C.Title},
                         {"kind", "refactor.rewrite"},
                         {"data", Object{{"uri", URI}, {"offset", static_cast<int64_t>(At)}}}});
  }
  // extract procedure, from the statements selected: the edits when chosen
  if (const Object *Rg = P.getObject("range");
      ResolveEdits && Rg && Rg->getObject("start") && Rg->getObject("end")) {
    size_t B = offsetAt(Text, posOf(Rg->getObject("start")), Encoding),
           E = offsetAt(Text, posOf(Rg->getObject("end")), Encoding);
    std::string Why;
    auto offer = [&](const std::string &Title, const char *Kind, const char *Op, size_t OB, size_t OE) {
      R.push_back(Object{{"title", Title},
                         {"kind", Kind},
                         {"data", Object{{"uri", URI},
                                         {"op", Op},
                                         {"offset", static_cast<int64_t>(OB)},
                                         {"end", static_cast<int64_t>(OE)}}}});
    };
    if (B < E && extractProcedure(Text, B, E, Why))
      offer("Extract procedure", "refactor.extract", "procedure", B, E);
    if (B < E && extractVariable(Text, B, E, Why))
      offer("Extract variable", "refactor.extract", "variable", B, E);
    if (B == E)
      if (auto X = inlineAt(URI, B, Why))
        offer("Inline variable '" + X->Name + "'", "refactor.inline", "inline", B, B);
    if (B == E && withAt(URI, B, Why))
      offer("Remove with", "refactor.rewrite", "with", B, B);
    if (B == E) {
      std::map<std::string, std::vector<TextEdit>> Es;
      std::map<std::string, std::string> NTs, Ts;
      if (encapsulationEdits(URI, B, Es, NTs, Ts).empty())
        offer("Encapsulate field", "refactor.rewrite", "encapsulate", B, B);
      // a unit's routine: public, private, or to a unit its file uses
      auto routine = [&](const std::string &Op, const std::string &Unit, std::string *Name) {
        std::map<std::string, std::vector<TextEdit>> Es2;
        std::map<std::string, std::string> NTs2, Ts2;
        return routineEdits(URI, B, Op, Unit, Es2, NTs2, Ts2, Name).empty();
      };
      Position Ps = positionAt(Text, B, Encoding);
      Object Q{{"textDocument", Object{{"uri", URI}}},
               {"position", Object{{"line", Ps.Line}, {"character", Ps.Character}}}};
      Target T;
      if (findTarget(Q, T) && T.Idx->Symbols[T.Sym].Kind == SymKind::Routine) {
        const std::string &Name = T.Idx->Symbols[T.Sym].Name;
        for (const char *Op : {"public", "private"})
          if (routine(Op, "", nullptr))
            offer("Make '" + Name + "' " + Op, "refactor.rewrite", Op, B, B);
        for (const std::string &U : usedUnits(T.Idx->Texts[T.Idx->Symbols[T.Sym].File])) {
          std::string As;
          if (routine("move", U, &As)) {
            R.push_back(Object{{"title", "Move '" + Name + "' to unit '" + As + "'"},
                               {"kind", "refactor.rewrite"},
                               {"data", Object{{"uri", URI},
                                               {"op", "move"},
                                               {"unit", As},
                                               {"offset", static_cast<int64_t>(B)},
                                               {"end", static_cast<int64_t>(B)}}}});
          }
        }
      }
    }
  }
  // what the client asked for (context.only): a kind or its subkinds
  if (const llvm::json::Array *Only = Ctx->getArray("only")) {
    Array Kept;
    for (Value &A : R) {
      llvm::StringRef K = *A.getAsObject()->getString("kind");
      for (const Value &O : *Only)
        if (auto S = O.getAsString(); S && (K == *S || K.starts_with(S->str() + "."))) {
          Kept.push_back(std::move(A));
          break;
        }
    }
    return Kept;
  }
  return R;
}
