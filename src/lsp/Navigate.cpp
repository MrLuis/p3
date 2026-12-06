// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Navigate.cpp - References, highlights, rename, workspace symbols ---===//
//
// Over the indexes of the open files and of the projects' main programs (a
// program's index holds the units it uses). A symbol is the same one in every
// index by where it is declared: the file and the offset of its name.
//
// Rename is meant to leave a project that compiles, so it refuses what it
// cannot do completely: library and predeclared names, a name that is also
// written where the analysis does not look (a conditional section, a
// directive, a macro, a unit no analysed program uses), a clash with a name of
// the same scope, a file with edits the last analysis did not see; and, last,
// it analyses the project once more with the edits made, and refuses if that
// has errors it did not have.
//
//===----------------------------------------------------------------------===//

#include "p3/Basic/LangOptions.h"
#include "p3/LSP/Server.h"
#include "p3/Lexer/TokenKinds.h"

#include "llvm/Support/FileSystem.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Path.h"

#include <algorithm>
#include <set>
#include <tuple>

using namespace p3;
using namespace p3::lsp;
using llvm::json::Array;
using llvm::json::Object;
using llvm::json::Value;

namespace {

using Key = std::pair<std::string, unsigned>; ///< where a symbol's name is declared

Key keyOf(const SymbolIndex &I, const Symbol &S) { return {I.Files[S.File], S.NameBegin}; }

bool isWordChar(char C) { return std::isalnum(static_cast<unsigned char>(C)) || C == '_'; }

struct Hit {
  unsigned Begin;
  bool Special; ///< in a directive, or between {$if...} and {$endif}
};

/// The places Name is written as a word of Text outside strings and comments
/// (a directive's text counts, with the conditional sections).
std::vector<Hit> scanWords(llvm::StringRef T, llvm::StringRef Name) {
  std::vector<Hit> Hits;
  int Cond = 0;
  size_t I = 0, N = T.size();
  auto Words = [&](size_t B, size_t E, bool Special) {
    for (size_t K = B; K < E;) {
      if (isWordChar(T[K])) {
        size_t W = K;
        while (K < E && isWordChar(T[K]))
          ++K;
        if (!std::isdigit(static_cast<unsigned char>(T[W])) && T.slice(W, K).equals_insensitive(Name))
          Hits.push_back({static_cast<unsigned>(W), Special});
      } else
        ++K;
    }
  };
  while (I < N) {
    char C = T[I];
    if (C == '\'') {
      size_t J = I + 1;
      while (J < N && T[J] != '\'' && T[J] != '\n')
        ++J;
      I = J + 1;
    } else if (C == '/' && I + 1 < N && T[I + 1] == '/') {
      size_t J = T.find('\n', I);
      I = J == llvm::StringRef::npos ? N : J;
    } else if (C == '{') {
      size_t J = T.find('}', I);
      if (J == llvm::StringRef::npos)
        J = N - 1;
      if (I + 1 < N && T[I + 1] == '$') {
        llvm::StringRef D = T.slice(I + 2, J);
        std::string L = D.lower();
        if (llvm::StringRef(L).starts_with("endif") || llvm::StringRef(L).starts_with("ifend"))
          Cond = std::max(0, Cond - 1);
        else if (llvm::StringRef(L).starts_with("if"))
          ++Cond;
        Words(I + 2, J, true);
      }
      I = J + 1;
    } else if (C == '(' && I + 1 < N && T[I + 1] == '*') {
      size_t J = T.find("*)", I + 2);
      I = J == llvm::StringRef::npos ? N : J + 2;
    } else if (isWordChar(C)) {
      size_t J = I;
      while (J < N && isWordChar(T[J]))
        ++J;
      if (!std::isdigit(static_cast<unsigned char>(C)) && T.slice(I, J).equals_insensitive(Name))
        Hits.push_back({static_cast<unsigned>(I), Cond > 0});
      I = J;
    } else
      ++I;
  }
  return Hits;
}

std::string lineOf(llvm::StringRef T, size_t Off) {
  return std::to_string(1 + std::count(T.begin(), T.begin() + std::min(Off, T.size()), '\n'));
}

} // namespace

std::vector<std::shared_ptr<SymbolIndex>> Server::allIndexes() {
  std::vector<std::shared_ptr<SymbolIndex>> L;
  std::vector<std::string> Names;
  for (auto &KV : Indexes)
    Names.push_back(KV.first().str());
  std::sort(Names.begin(), Names.end());
  for (const std::string &N : Names) {
    auto &I = Indexes.find(N)->second;
    if (I && std::find(L.begin(), L.end(), I) == L.end())
      L.push_back(I);
  }
  return L;
}

std::string Server::projectMain(const std::string &File) {
  std::string Dir = llvm::sys::path::parent_path(File).str();
  while (!Dir.empty()) {
    llvm::SmallString<256> J(Dir);
    llvm::sys::path::append(J, "p3.json");
    if (llvm::sys::fs::exists(J)) {
      auto B = llvm::MemoryBuffer::getFile(J);
      if (!B)
        return "";
      auto V = llvm::json::parse((*B)->getBuffer());
      if (!V)
        return (void)llvm::consumeError(V.takeError()), "";
      const Object *O = V->getAsObject();
      auto Main = O ? O->getString("main") : std::nullopt;
      if (!Main)
        return "";
      llvm::SmallString<256> M(Dir);
      llvm::sys::path::append(M, *Main);
      return llvm::sys::fs::exists(M) ? overlayKey(M) : "";
    }
    std::string Up = llvm::sys::path::parent_path(Dir).str();
    if (Up == Dir)
      break;
    Dir = std::move(Up); // (a copy: a StringRef into Dir cannot be assigned to it)
  }
  return "";
}

void Server::collectRoots(std::vector<std::string> &Open, std::vector<std::string> &Project) {
  for (auto &KV : Docs) {
    llvm::StringRef Ext = llvm::sys::path::extension(KV.second.Path);
    if (Ext.equals_insensitive(".pas") || Ext.equals_insensitive(".pp"))
      Open.push_back(KV.first().str());
  }
  std::sort(Open.begin(), Open.end());
  std::set<std::string> Mains;
  for (const std::string &F : Open)
    if (std::string M = projectMain(F); !M.empty())
      Mains.insert(M);
  for (const std::string &Dir : WorkspaceFolders)
    if (std::string M = projectMain(Dir + "/x"); !M.empty())
      Mains.insert(M);
  for (const std::string &M : Mains)
    if (!Docs.count(M))
      Project.push_back(M);
}

bool Server::findTarget(const Object &P, Target &T) {
  unsigned File;
  size_t Off;
  std::shared_ptr<SymbolIndex> Idx;
  if (!queryTarget(P, Idx, File, Off, true))
    return false;
  int S = -1;
  if (const Reference *R = Idx->referenceAt(File, Off))
    S = static_cast<int>(R->Sym);
  else
    S = Idx->declarationAt(File, Off);
  if (S < 0)
    return false;
  T.Idx = Idx;
  T.File = File;
  T.Sym = static_cast<unsigned>(S);
  T.Offset = Off;
  // the symbol, and the methods it overrides or is overridden by
  auto Idxs = allIndexes();
  std::set<Key> Keys{keyOf(*Idx, Idx->Symbols[S])};
  for (bool Changed = true; Changed;) {
    Changed = false;
    for (auto &I : Idxs)
      for (const Symbol &Sym : I->Symbols) {
        if (Sym.Overrides < 0)
          continue;
        Key A = keyOf(*I, Sym), B = keyOf(*I, I->Symbols[Sym.Overrides]);
        bool HasA = Keys.count(A), HasB = Keys.count(B);
        if (HasA && !HasB) {
          Keys.insert(B);
          Changed = true;
        } else if (HasB && !HasA) {
          Keys.insert(A);
          Changed = true;
        }
      }
  }
  std::set<std::pair<std::string, unsigned>> Seen;
  auto Add = [&](const std::shared_ptr<SymbolIndex> &I, unsigned F, unsigned B, unsigned E, bool Def) {
    if (!Seen.insert({I->Files[F], B}).second)
      return;
    T.Occs.push_back({I, F, B, E, Def});
  };
  for (auto &I : Idxs) {
    std::vector<char> Match(I->Symbols.size(), 0);
    for (size_t K = 0; K < I->Symbols.size(); ++K)
      if (Keys.count(keyOf(*I, I->Symbols[K]))) {
        Match[K] = 1;
        Add(I, I->Symbols[K].File, I->Symbols[K].NameBegin, I->Symbols[K].NameEnd, true);
      }
    for (const Reference &R : I->Refs)
      if (Match[R.Sym])
        Add(I, R.File, R.Begin, R.End, false);
  }
  return true;
}

Value Server::references(const Object &P) {
  Target T;
  if (!findTarget(P, T))
    return nullptr;
  bool WithDecl = true;
  if (const Object *C = P.getObject("context"))
    WithDecl = C->getBoolean("includeDeclaration").value_or(true);
  Array Out;
  for (const Occurrence &O : T.Occs) {
    if (O.Def && !WithDecl)
      continue;
    Value R = range(*O.Idx, O.File, O.Begin, O.End);
    if (R.kind() == Value::Null)
      continue;
    Out.push_back(Object{{"uri", pathToUri(O.Idx->Files[O.File])}, {"range", std::move(R)}});
  }
  return Out;
}

Value Server::documentHighlight(const Object &P) {
  Target T;
  if (!findTarget(P, T))
    return nullptr;
  const std::string &Here = T.Idx->Files[T.File];
  Array Out;
  for (const Occurrence &O : T.Occs) {
    if (O.Idx->Files[O.File] != Here)
      continue;
    Value R = range(*O.Idx, O.File, O.Begin, O.End);
    if (R.kind() == Value::Null)
      continue;
    Out.push_back(Object{{"range", std::move(R)}, {"kind", O.Def ? 3 : 2}}); // write : read
  }
  return Out;
}

std::string Server::renameProblem(const Target &T, const std::string &NewName,
                                  std::map<std::string, std::string> &NewTexts) {
  const SymbolIndex &Idx = *T.Idx;
  const Symbol &Sym = Idx.Symbols[T.Sym];
  const std::string &DefPath = Idx.Files[Sym.File];
  if (Sym.Kind == SymKind::Unit || Sym.Kind == SymKind::Program)
    return "a unit or program is named by its file; rename the file and the heading by hand";
  if (!Idx.LibraryDir.empty() && llvm::StringRef(DefPath).starts_with(Idx.LibraryDir))
    return "'" + Sym.Name + "' is declared in p3's unit library, which a project does not edit";
  if (NewName.empty())
    return ""; // (a check for prepareRename)
  // a name
  bool Valid = !NewName.empty() && !std::isdigit(static_cast<unsigned char>(NewName[0]));
  for (char C : NewName)
    Valid = Valid && isWordChar(C);
  if (!Valid)
    return "'" + NewName + "' is not an identifier";
  if (tok::getKeywordKind(llvm::StringRef(NewName).lower(), LangOptions::forMode(LangMode::ObjFPC)) !=
      tok::identifier)
    return "'" + NewName + "' is a reserved word";
  // the same scope
  for (size_t K = 0; K < Idx.Symbols.size(); ++K) {
    const Symbol &O = Idx.Symbols[K];
    if (K != T.Sym && O.File == Sym.File && O.Parent == Sym.Parent && O.InOutline &&
        llvm::StringRef(O.Name).equals_insensitive(NewName))
      return "'" + NewName + "' is already declared in the same scope";
  }
  // the files to edit: not changed since they were analysed
  std::set<std::string> Files;
  for (const Occurrence &O : T.Occs) {
    const std::string &Path = O.Idx->Files[O.File];
    Files.insert(Path);
    auto D = Docs.find(Path);
    if (D != Docs.end() && D->second.Text != O.Idx->Texts[O.File])
      return "'" + llvm::sys::path::filename(Path).str() +
             "' has changes that do not parse; fix them first";
  }
  // other places the name is written
  std::map<std::string, std::set<unsigned>> Known;
  for (const Occurrence &O : T.Occs)
    Known[O.Idx->Files[O.File]].insert(O.Begin);
  for (const std::string &Path : Files) {
    const Occurrence *Any = nullptr;
    for (const Occurrence &O : T.Occs)
      if (O.Idx->Files[O.File] == Path) {
        Any = &O;
        break;
      }
    llvm::StringRef Text = Any->Idx->Texts[Any->File];
    for (const Hit &H : scanWords(Text, Sym.Name))
      if (H.Special && !Known[Path].count(H.Begin))
        return "'" + Sym.Name + "' is also written in " + llvm::sys::path::filename(Path).str() +
               ":" + lineOf(Text, H.Begin) +
               ", in a directive or a conditional section, which the analysis does not see";
  }
  // units no analysed program uses
  std::set<std::string> Analysed;
  for (auto &I : allIndexes())
    Analysed.insert(I->Files.begin(), I->Files.end());
  for (const std::string &Dir : Idx.SearchDirs) {
    std::error_code EC;
    for (llvm::sys::fs::directory_iterator It(Dir, EC), End; !EC && It != End; It.increment(EC)) {
      llvm::StringRef Ext = llvm::sys::path::extension(It->path());
      if (!Ext.equals_insensitive(".pas") && !Ext.equals_insensitive(".pp"))
        continue;
      std::string Path = overlayKey(It->path());
      if (Analysed.count(Path))
        continue;
      std::string Text;
      if (auto D = Docs.find(Path); D != Docs.end())
        Text = D->second.Text;
      else if (auto B = llvm::MemoryBuffer::getFile(Path))
        Text = (*B)->getBuffer().str();
      if (!scanWords(Text, Sym.Name).empty())
        return "'" + Sym.Name + "' is also written in " + llvm::sys::path::filename(Path).str() +
               ", which no analysed program uses";
    }
  }
  // the new texts
  for (const std::string &Path : Files) {
    const Occurrence *Any = nullptr;
    std::vector<const Occurrence *> Here;
    for (const Occurrence &O : T.Occs)
      if (O.Idx->Files[O.File] == Path) {
        Any = &O;
        Here.push_back(&O);
      }
    std::sort(Here.begin(), Here.end(),
              [](const Occurrence *A, const Occurrence *B) { return A->Begin > B->Begin; });
    std::string Text = Any->Idx->Texts[Any->File];
    for (const Occurrence *O : Here)
      Text.replace(O->Begin, O->End - O->Begin, NewName);
    NewTexts[Path] = std::move(Text);
  }
  // and the project still has no errors it did not have
  std::vector<std::string> Open, Project;
  collectRoots(Open, Project);
  Overlay Before, After;
  for (auto &KV : Docs)
    Before[KV.first()] = After[KV.first()] = KV.second.Text;
  for (auto &KV : NewTexts)
    After[KV.first] = KV.second;
  auto Errors = [&](const Overlay &O, std::set<std::string> &Out) {
    std::vector<std::string> All = Open;
    All.insert(All.end(), Project.begin(), Project.end());
    for (const std::string &Root : All) {
      AnalysisOptions AO;
      AO.File = Root;
      AO.DefaultMode = Opts.DefaultMode;
      AO.Encoding = Encoding;
      AnalysisResult R = analyze(AO, O);
      if (R.Crashed)
        return false;
      for (const FileDiagnostic &D : R.Diagnostics)
        if (D.Sev == Severity::Error)
          Out.insert(llvm::sys::path::filename(D.Path).str() + ":" + std::to_string(D.Begin.Line + 1) +
                     ": " + D.Message);
    }
    return true;
  };
  std::set<std::string> ErrBefore, ErrAfter;
  if (!Errors(Before, ErrBefore) || !Errors(After, ErrAfter))
    return "the analysis failed";
  for (const std::string &E : ErrAfter)
    if (!ErrBefore.count(E)) {
      // (lines moved? the same message in the same file is not new)
      std::string Msg = E.substr(E.find(": ") + 2), File = E.substr(0, E.find(':'));
      bool Old = false;
      for (const std::string &B : ErrBefore)
        if (B.substr(0, B.find(':')) == File && B.substr(B.find(": ") + 2) == Msg)
          Old = true;
      if (!Old)
        return "renaming it would make the project fail to compile (" + E + ")";
    }
  return "";
}

Value Server::prepareRename(const Object &P) {
  Target T;
  if (!findTarget(P, T)) {
    RequestError = "there is no name here that can be renamed";
    return nullptr;
  }
  std::map<std::string, std::string> Unused;
  std::string Problem = renameProblem(T, "", Unused);
  if (!Problem.empty()) {
    RequestError = Problem;
    return nullptr;
  }
  for (const Occurrence &O : T.Occs)
    if (O.Idx == T.Idx && O.File == T.File && O.Begin <= T.Offset && T.Offset <= O.End) {
      Value R = range(*T.Idx, T.File, O.Begin, O.End);
      if (R.kind() == Value::Null)
        break;
      return Object{{"range", std::move(R)}, {"placeholder", T.Idx->Symbols[T.Sym].Name}};
    }
  RequestError = "there is no name here that can be renamed";
  return nullptr;
}

Value Server::rename(const Object &P) {
  auto NewName = P.getString("newName");
  Target T;
  if (!NewName || !findTarget(P, T)) {
    RequestError = "there is no name here that can be renamed";
    return nullptr;
  }
  if (llvm::StringRef(*NewName) == T.Idx->Symbols[T.Sym].Name)
    return Object{{"changes", Object{}}};
  std::map<std::string, std::string> NewTexts;
  std::string Problem = renameProblem(T, NewName->str(), NewTexts);
  if (!Problem.empty()) {
    RequestError = Problem;
    return nullptr;
  }
  Object Changes;
  std::map<std::string, Array> ByUri;
  std::vector<const Occurrence *> Sorted;
  for (const Occurrence &O : T.Occs)
    Sorted.push_back(&O);
  std::sort(Sorted.begin(), Sorted.end(), [](const Occurrence *A, const Occurrence *B) {
    return std::make_pair(A->Idx->Files[A->File], A->Begin) < std::make_pair(B->Idx->Files[B->File], B->Begin);
  });
  for (const Occurrence *O : Sorted) {
    llvm::StringRef Text = O->Idx->Texts[O->File];
    Position B = positionAt(Text, O->Begin, Encoding), E = positionAt(Text, O->End, Encoding);
    ByUri[pathToUri(O->Idx->Files[O->File])].push_back(Object{
        {"range", Object{{"start", Object{{"line", B.Line}, {"character", B.Character}}},
                         {"end", Object{{"line", E.Line}, {"character", E.Character}}}}},
        {"newText", *NewName}});
  }
  for (auto &KV : ByUri)
    Changes[KV.first] = std::move(KV.second);
  return Object{{"changes", std::move(Changes)}};
}

Value Server::workspaceSymbols(const Object &P) {
  std::string Q = P.getString("query").value_or("").str();
  std::transform(Q.begin(), Q.end(), Q.begin(), [](unsigned char C) { return std::tolower(C); });
  auto Matches = [&](const std::string &Name) {
    std::string L = Name;
    std::transform(L.begin(), L.end(), L.begin(), [](unsigned char C) { return std::tolower(C); });
    size_t K = 0;
    for (char C : L)
      if (K < Q.size() && C == Q[K])
        ++K;
    return K == Q.size(); // a subsequence
  };
  struct Item {
    int Rank;
    std::string Name;
    Value J;
  };
  std::vector<Item> Items;
  std::set<std::pair<std::string, unsigned>> Seen;
  for (auto &I : allIndexes())
    for (const Symbol &S : I->Symbols) {
      if (!S.InOutline || S.Kind == SymKind::Param || S.Kind == SymKind::Label)
        continue;
      if (S.Parent >= 0) {
        SymKind PK = I->Symbols[S.Parent].Kind;
        if ((PK == SymKind::Routine || PK == SymKind::Method || PK == SymKind::Constructor) &&
            S.Kind != SymKind::Routine)
          continue; // a local
      }
      if (!Matches(S.Name) || !Seen.insert({I->Files[S.File], S.NameBegin}).second)
        continue;
      Value R = range(*I, S.File, S.NameBegin, S.NameEnd);
      if (R.kind() == Value::Null)
        continue;
      std::string L = S.Name;
      std::transform(L.begin(), L.end(), L.begin(), [](unsigned char C) { return std::tolower(C); });
      int Rank = L == Q ? 0 : llvm::StringRef(L).starts_with(Q) ? 1 : L.find(Q) != std::string::npos ? 2 : 3;
      Object O{{"name", S.Name},
               {"kind", lspSymbolKindOf(S.Kind)},
               {"location", Object{{"uri", pathToUri(I->Files[S.File])}, {"range", std::move(R)}}}};
      if (S.Parent >= 0)
        O["containerName"] = I->Symbols[S.Parent].Name;
      Items.push_back({Rank, S.Name, std::move(O)});
    }
  std::stable_sort(Items.begin(), Items.end(), [](const Item &A, const Item &B) {
    return std::make_pair(A.Rank, llvm::StringRef(A.Name).lower()) < std::make_pair(B.Rank, llvm::StringRef(B.Name).lower());
  });
  Array Out;
  for (Item &It : Items) {
    if (Out.size() >= 200)
      break;
    Out.push_back(std::move(It.J));
  }
  return Out;
}
