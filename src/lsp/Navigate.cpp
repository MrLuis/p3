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

#include "p3/Basic/ByteOrderMark.h"
#include "p3/Basic/LangOptions.h"
#include "p3/LSP/Refactor.h"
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
      llvm::StringRef Text = (*B)->getBuffer();
      auto V = llvm::json::parse(Text.drop_front(byteOrderMark(Text)));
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
                                  std::map<std::string, std::string> &NewTexts, std::string *UnitPath) {
  const SymbolIndex &Idx = *T.Idx;
  const Symbol &Sym = Idx.Symbols[T.Sym];
  const std::string &DefPath = Idx.Files[Sym.File];
  bool IsUnit = Sym.Kind == SymKind::Unit;
  if (Sym.Kind == SymKind::Program || (IsUnit && !UnitPath))
    return "a unit or program is named by its file; rename the file and the heading by hand";
  if (!Idx.LibraryDir.empty() && llvm::StringRef(DefPath).starts_with(Idx.LibraryDir))
    return "'" + Sym.Name + "' is declared in p3's unit library, which a project does not edit";
  if (IsUnit && !llvm::sys::path::stem(DefPath).equals_insensitive(Sym.Name))
    return "the file of unit '" + Sym.Name + "' is not named after it; rename the file and the heading by hand";
  if (NewName.empty())
    return ""; // (a check for prepareRename)
  // a name; a unit's may have parts (Acme.Net.Http)
  llvm::SmallVector<llvm::StringRef, 4> Parts;
  if (IsUnit)
    llvm::StringRef(NewName).split(Parts, '.');
  else
    Parts.push_back(NewName);
  for (llvm::StringRef Part : Parts) {
    bool Valid = !Part.empty() && !std::isdigit(static_cast<unsigned char>(Part[0]));
    for (char C : Part)
      Valid = Valid && isWordChar(C);
    if (!Valid)
      return "'" + NewName + "' is not an identifier";
    if (tok::getKeywordKind(Part.lower(), LangOptions::forMode(LangMode::ObjFPC)) != tok::identifier)
      return "'" + Part.str() + "' is a reserved word";
  }
  // a unit: its new file, and no other unit of the name
  if (IsUnit) {
    if (UnitPath->empty()) {
      llvm::SmallString<256> P(llvm::sys::path::parent_path(DefPath));
      llvm::sys::path::append(P, NewName + llvm::sys::path::extension(DefPath).str());
      *UnitPath = overlayKey(P);
    }
    std::vector<std::string> Dirs = Idx.SearchDirs;
    Dirs.push_back(llvm::sys::path::parent_path(DefPath).str());
    if (!Idx.LibraryDir.empty())
      Dirs.push_back(Idx.LibraryDir);
    for (const std::string &Dir : Dirs)
      for (const char *Ext : {".pas", ".pp"}) {
        llvm::SmallString<256> P(Dir);
        llvm::sys::path::append(P, NewName + Ext);
        std::string K = overlayKey(P);
        if ((llvm::sys::fs::exists(P) || Docs.count(K)) && !llvm::StringRef(K).equals_insensitive(DefPath))
          return "there is already a unit named '" + NewName + "' (" + llvm::sys::path::filename(P).str() + ")";
      }
  }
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
  // and the project still has no errors it did not have (a unit's text at
  // its new path)
  if (IsUnit) {
    std::map<std::string, std::string> Moved = NewTexts;
    Moved[*UnitPath] = Moved[DefPath];
    Moved.erase(DefPath);
    return newErrorProblem(Moved, {}, "renaming it");
  }
  return newErrorProblem(NewTexts, {}, "renaming it");
}

std::string Server::newErrorProblem(const std::map<std::string, std::string> &NewTexts,
                                    const std::set<std::string> &Ignored, llvm::StringRef What) {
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
      for (const std::string &I : Ignored) // (an ignored message, perhaps with a hint after it)
        Old |= llvm::StringRef(Msg).starts_with(I);
      if (!Old)
        return What.str() + " would make the project fail to compile (" + E + ")";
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
  std::string UnitPath;
  std::string Problem = renameProblem(T, "", Unused, RenameFiles ? &UnitPath : nullptr);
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

std::map<std::string, Array> Server::renameEdits(const Target &T, const std::string &NewName) {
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
        {"newText", NewName}});
  }
  return ByUri;
}

Value Server::willRenameFiles(const Object &P) {
  const Array *Files = P.getArray("files");
  std::map<std::string, Array> All;
  for (const Value &F : Files ? *Files : Array()) {
    const Object *FO = F.getAsObject();
    auto Old = FO ? FO->getString("oldUri") : std::nullopt, New = FO ? FO->getString("newUri") : std::nullopt;
    std::string OldPath, NewPath;
    if (!Old || !New || !uriToPath(*Old, OldPath) || !uriToPath(*New, NewPath))
      continue;
    llvm::StringRef Ext = llvm::sys::path::extension(OldPath);
    if (!Ext.equals_insensitive(".pas") && !Ext.equals_insensitive(".pp"))
      continue;
    unsigned File;
    std::shared_ptr<SymbolIndex> Idx = indexFor(overlayKey(OldPath), File);
    if (!Idx)
      continue;
    int S = -1;
    for (size_t K = 0; K < Idx->Symbols.size(); ++K)
      if (Idx->Symbols[K].Kind == SymKind::Unit && Idx->Symbols[K].File == File)
        S = static_cast<int>(K);
    std::string NewName = llvm::sys::path::stem(NewPath).str();
    if (S < 0 || NewName == Idx->Symbols[S].Name)
      continue;
    llvm::StringRef Text = Idx->Texts[File];
    if (auto D = Docs.find(Idx->Files[File]); D != Docs.end())
      Text = D->second.Text;
    Position Ps = positionAt(Text, Idx->Symbols[S].NameBegin, Encoding);
    Object Q{{"textDocument", Object{{"uri", *Old}}},
             {"position", Object{{"line", Ps.Line}, {"character", Ps.Character}}}};
    Target T;
    if (!findTarget(Q, T))
      continue;
    std::map<std::string, std::string> NewTexts;
    std::string UnitPath = overlayKey(NewPath);
    std::string Problem = renameProblem(T, NewName, NewTexts, &UnitPath);
    if (!Problem.empty()) {
      RequestError = Problem;
      return nullptr;
    }
    for (auto &[URI, Es] : renameEdits(T, NewName))
      for (Value &E : Es)
        All[URI].push_back(std::move(E));
  }
  if (All.empty())
    return nullptr;
  Object Changes;
  for (auto &[URI, Es] : All)
    Changes[URI] = std::move(Es);
  return Object{{"changes", std::move(Changes)}};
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
  std::string UnitPath;
  std::string Problem = renameProblem(T, NewName->str(), NewTexts, RenameFiles ? &UnitPath : nullptr);
  if (!Problem.empty()) {
    RequestError = Problem;
    return nullptr;
  }
  std::map<std::string, Array> Edits = renameEdits(T, NewName->str());
  if (!UnitPath.empty()) { // the text edits, then the file's new name
    Array DC;
    for (auto &[URI, Es] : Edits)
      DC.push_back(Object{{"textDocument", Object{{"uri", URI}, {"version", nullptr}}}, {"edits", std::move(Es)}});
    DC.push_back(Object{{"kind", "rename"},
                        {"oldUri", pathToUri(T.Idx->Files[T.Idx->Symbols[T.Sym].File])},
                        {"newUri", pathToUri(UnitPath)}});
    return Object{{"documentChanges", std::move(DC)}};
  }
  Object Changes;
  for (auto &KV : Edits)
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

//===- Change signature ----------------------------------------------------===//
//
// From a heading: on a parameter, move it, remove it (if nothing uses it),
// change its mode; on the routine's name, when its other headings have other
// parameters, make them and the calls agree with this one. Every heading of
// the routine (forward, interface, method and overrides, bodies) and every
// call changes; parameters go together by name. The edits are made when the
// action is resolved, and refused if the project would then have errors it
// did not have.

namespace {
/// The heading whose name is at Begin, if it is one.
std::optional<Signature> headingAt(llvm::StringRef Text, unsigned Begin) {
  std::optional<Signature> S = signatureAt(Text, Begin);
  if (S && S->NameBegin != Begin)
    return std::nullopt;
  return S;
}

/// Whether Begin is the name of a parameter in a heading.
bool inParamList(llvm::StringRef Text, unsigned Begin) {
  std::optional<Signature> S = signatureAt(Text, Begin);
  if (S)
    for (auto [B, E] : S->ParamNames)
      if (B == Begin)
        return true;
  return false;
}
} // namespace

std::vector<Server::SignatureChange> Server::signatureChanges(const std::string &URI, size_t Offset) {
  std::vector<SignatureChange> R;
  std::string Path;
  if (!uriToPath(URI, Path))
    return R;
  auto D = Docs.find(overlayKey(Path));
  if (D == Docs.end())
    return R;
  llvm::StringRef Text = D->second.Text;
  std::optional<Signature> Sig = signatureAt(Text, Offset);
  if (!Sig)
    return R;
  int At = -1;
  for (size_t K = 0; K < Sig->ParamNames.size(); ++K)
    if (Sig->ParamNames[K].first <= Offset && Offset <= Sig->ParamNames[K].second)
      At = static_cast<int>(K);
  bool OnName = Sig->NameBegin <= Offset && Offset <= Sig->NameEnd;
  if (At < 0 && !OnName)
    return R;
  auto target = [&](size_t Off, Target &T) {
    Position Ps = positionAt(Text, Off, Encoding);
    Object Q{{"textDocument", Object{{"uri", URI}}},
             {"position", Object{{"line", Ps.Line}, {"character", Ps.Character}}}};
    return findTarget(Q, T);
  };
  SignatureChange C;
  if (!target(Sig->NameBegin, C.Routine))
    return R;
  const Symbol &Sym = C.Routine.Idx->Symbols[C.Routine.Sym];
  if (Sym.Kind != SymKind::Routine && Sym.Kind != SymKind::Method && Sym.Kind != SymKind::Constructor)
    return R;
  if (C.Routine.Idx->Texts[C.Routine.File] != Text)
    return R; // (not the text analysed)
  C.Name = Sym.Name;
  // its headings (a body's name is a reference), in order (file, offset)
  std::vector<std::tuple<std::string, unsigned, Signature>> Heads;
  for (const Occurrence &O : C.Routine.Occs)
    if (auto S = headingAt(O.Idx->Texts[O.File], O.Begin))
      Heads.push_back({O.Idx->Files[O.File], O.Begin, *S});
  std::sort(Heads.begin(), Heads.end(), [](const auto &A, const auto &B) {
    return std::tie(std::get<0>(A), std::get<1>(A)) < std::tie(std::get<0>(B), std::get<1>(B));
  });
  const Signature *Decl = nullptr; // the first that is not a body
  for (const auto &H : Heads)
    if (!std::get<2>(H).Body) {
      Decl = &std::get<2>(H);
      break;
    }
  auto valid = [](const std::vector<Param> &Ps) {
    bool Def = false;
    for (const Param &P : Ps) {
      if (!P.Default.empty() && (P.Mode == "var" || P.Mode == "out"))
        return false;
      if (Def && P.Default.empty())
        return false;
      Def |= !P.Default.empty();
    }
    return true;
  };
  if (At >= 0 && (!Decl || sameParams(Decl->Params, Sig->Params))) {
    C.Old = Decl ? Decl->Params : Sig->Params;
    size_t I = At, N = C.Old.size();
    const std::string &Name = C.Old[I].Name;
    auto add = [&](const std::string &Title, std::vector<Param> New, std::vector<int> From) {
      if (!valid(New))
        return;
      SignatureChange X = C;
      X.Title = Title;
      X.New = std::move(New);
      X.From = std::move(From);
      R.push_back(std::move(X));
    };
    std::vector<int> Id(N);
    for (size_t K = 0; K < N; ++K)
      Id[K] = static_cast<int>(K);
    auto swapped = [&](size_t A, size_t B) {
      std::vector<Param> P = C.Old;
      std::vector<int> F = Id;
      std::swap(P[A], P[B]);
      std::swap(F[A], F[B]);
      add(std::string("Move parameter '") + Name + "' " + (B < A ? "left" : "right"), P, F);
    };
    if (I > 0)
      swapped(I, I - 1);
    if (I + 1 < N)
      swapped(I, I + 1);
    Target PT;
    bool Used = !target(Sig->ParamNames[I].first, PT);
    for (const Occurrence &O : PT.Occs) // (a heading's names count as references)
      Used |= !O.Def && !inParamList(O.Idx->Texts[O.File], O.Begin);
    if (!Used) {
      std::vector<Param> P = C.Old;
      std::vector<int> F = Id;
      P.erase(P.begin() + I);
      F.erase(F.begin() + I);
      add("Remove parameter '" + Name + "'", P, F);
    }
    for (const char *M : {"var", "const", ""}) {
      if (C.Old[I].Mode == M)
        continue;
      std::vector<Param> P = C.Old;
      P[I].Mode = M;
      add(*M ? "Make parameter '" + Name + "' " + M : "Make '" + Name + "' a value parameter", P, Id);
    }
  }
  if (OnName) {
    // another heading with other parameters: they were these
    const Signature *Other = nullptr;
    for (const auto &H : Heads)
      if (!sameParams(std::get<2>(H).Params, Sig->Params)) {
        Other = &std::get<2>(H);
        break;
      }
    if (Other) {
      C.Old = Decl && sameParams(Decl->Params, Other->Params) ? Decl->Params : Other->Params;
      C.New = Sig->Params;
      for (Param &P : C.New) {
        int F = -1;
        for (size_t K = 0; K < C.Old.size(); ++K)
          if (llvm::StringRef(C.Old[K].Name).equals_insensitive(P.Name))
            F = static_cast<int>(K);
        C.From.push_back(F);
        if (Sig->Body && F >= 0)
          P.Default = C.Old[F].Default;
        if (F < 0 && P.Default.empty())
          C.Placeholders.insert("use of undeclared identifier '" + P.Name + "'");
      }
      if (valid(C.New)) {
        C.Title = "Change the signature of '" + C.Name + "' everywhere to this one";
        R.push_back(std::move(C));
      }
    }
  }
  return R;
}

std::string Server::signatureEdits(const SignatureChange &C,
                                   std::map<std::string, std::vector<TextEdit>> &Edits,
                                   std::map<std::string, std::string> &NewTexts) {
  const SymbolIndex &Idx = *C.Routine.Idx;
  const Symbol &Sym = Idx.Symbols[C.Routine.Sym];
  if (!Idx.LibraryDir.empty() && llvm::StringRef(Idx.Files[Sym.File]).starts_with(Idx.LibraryDir))
    return "'" + Sym.Name + "' is declared in p3's unit library, which a project does not edit";
  std::map<std::string, const Occurrence *> Any;
  std::map<std::string, std::set<unsigned>> Known;
  for (const Occurrence &O : C.Routine.Occs) {
    const std::string &Path = O.Idx->Files[O.File];
    Any.emplace(Path, &O);
    Known[Path].insert(O.Begin);
    auto D = Docs.find(Path);
    if (D != Docs.end() && D->second.Text != O.Idx->Texts[O.File])
      return "'" + llvm::sys::path::filename(Path).str() + "' has changes that do not parse; fix them first";
  }
  for (auto &[Path, O] : Any) {
    llvm::StringRef Text = O->Idx->Texts[O->File];
    for (const Hit &H : scanWords(Text, Sym.Name))
      if (H.Special && !Known[Path].count(H.Begin))
        return "'" + Sym.Name + "' is also written in " + llvm::sys::path::filename(Path).str() + ":" +
               lineOf(Text, H.Begin) + ", in a directive or a conditional section, which the analysis does not see";
  }
  // bodies leave the default values out, unless no other heading has them
  bool AllBodies = true;
  for (const Occurrence &O : C.Routine.Occs)
    if (auto S = headingAt(O.Idx->Texts[O.File], O.Begin))
      AllBodies &= S->Body;
  for (auto &[Path, Any0] : Any) {
    llvm::StringRef Text = Any0->Idx->Texts[Any0->File];
    std::vector<TextEdit> &Es = Edits[Path];
    std::vector<size_t> Ends;
    for (const Occurrence &O : C.Routine.Occs) {
      if (O.Idx->Files[O.File] != Path)
        continue;
      std::optional<Signature> S = headingAt(O.Idx->Texts[O.File], O.Begin);
      if (!S && O.Def)
        return "the heading at " + llvm::sys::path::filename(Path).str() + ":" + lineOf(Text, O.Begin) +
               " is not one this can change";
      if (!S) {
        Ends.push_back(O.End);
        continue;
      }
      bool Defaults = !S->Body || AllBodies;
      std::string New = renderParams(C.New, Defaults);
      if (Text.substr(S->ListBegin, S->ListEnd - S->ListBegin) != New)
        Es.push_back({S->ListBegin, S->ListEnd, New});
    }
    std::sort(Ends.begin(), Ends.end());
    std::vector<CallArgs> Calls = callArguments(Text, Ends);
    for (const CallArgs &CA : Calls)
      if (auto A = newArguments(CA, C.Old, C.New, C.From))
        Es.push_back({CA.Begin, CA.End, *A});
    std::sort(Es.begin(), Es.end(), [](const TextEdit &A, const TextEdit &B) { return A.Begin < B.Begin; });
    for (size_t K = 1; K < Es.size(); ++K)
      if (Es[K].Begin < Es[K - 1].End)
        return "the edits at " + llvm::sys::path::filename(Path).str() + ":" + lineOf(Text, Es[K].Begin) +
               " overlap";
    std::string NT = Text.str();
    for (auto It = Es.rbegin(); It != Es.rend(); ++It)
      NT.replace(It->Begin, It->End - It->Begin, It->NewText);
    if (Es.empty())
      Edits.erase(Path);
    else
      NewTexts[Path] = std::move(NT);
  }
  return "";
}

Value Server::resolveCodeAction(const Object &A) {
  const Object *D = A.getObject("data");
  auto Title = A.getString("title");
  auto URI = D ? D->getString("uri") : std::nullopt;
  auto Off = D ? D->getInteger("offset") : std::nullopt;
  if (!Title || !URI || !Off)
    return Object(A);
  if (auto Op = D->getString("op"); Op && *Op == "encapsulate")
    return resolveEncapsulation(A, URI->str(), static_cast<size_t>(*Off));
  if (auto Op = D->getString("op"); Op && (*Op == "public" || *Op == "private" || *Op == "move"))
    return resolveRoutine(A, URI->str(), static_cast<size_t>(*Off), Op->str(),
                          D->getString("unit").value_or("").str());
  if (auto Op = D->getString("op")) // extract procedure or variable, inline variable
    return resolveExtraction(A, URI->str(), static_cast<size_t>(*Off),
                             static_cast<size_t>(D->getInteger("end").value_or(*Off)), Op->str());
  for (SignatureChange &C : signatureChanges(URI->str(), static_cast<size_t>(*Off))) {
    if (C.Title != *Title)
      continue;
    std::map<std::string, std::vector<TextEdit>> Edits;
    std::map<std::string, std::string> NewTexts;
    std::string Problem = signatureEdits(C, Edits, NewTexts);
    if (Problem.empty() && NewTexts.empty())
      Problem = "there is nothing to change";
    if (Problem.empty())
      Problem = newErrorProblem(NewTexts, C.Placeholders, "the change");
    if (!Problem.empty()) {
      RequestError = Problem;
      return nullptr;
    }
    Object Changes;
    for (auto &[Path, Es] : Edits) {
      llvm::StringRef Text;
      for (const Occurrence &O : C.Routine.Occs)
        if (O.Idx->Files[O.File] == Path)
          Text = O.Idx->Texts[O.File];
      Array L;
      for (const TextEdit &Ed : Es) {
        Position B = positionAt(Text, Ed.Begin, Encoding), E = positionAt(Text, Ed.End, Encoding);
        L.push_back(Object{{"range", Object{{"start", Object{{"line", B.Line}, {"character", B.Character}}},
                                            {"end", Object{{"line", E.Line}, {"character", E.Character}}}}},
                           {"newText", Ed.NewText}});
      }
      Changes[pathToUri(Path)] = std::move(L);
    }
    Object R(A);
    R["edit"] = Object{{"changes", std::move(Changes)}};
    return R;
  }
  RequestError = "the code has changed: ask for the action again";
  return nullptr;
}

//===- Make public or private, move to another unit ------------------------===//

std::string Server::routineEdits(const std::string &URI, size_t Offset, const std::string &Op,
                                 const std::string &Unit, std::map<std::string, std::vector<TextEdit>> &Edits,
                                 std::map<std::string, std::string> &NewTexts,
                                 std::map<std::string, std::string> &Texts, std::string *UnitName) {
  std::string Path;
  auto D = uriToPath(URI, Path) ? Docs.find(overlayKey(Path)) : Docs.end();
  if (D == Docs.end())
    return "the document is not open";
  llvm::StringRef Text = D->second.Text;
  Position Ps = positionAt(Text, Offset, Encoding);
  Object Q{{"textDocument", Object{{"uri", URI}}}, {"position", Object{{"line", Ps.Line}, {"character", Ps.Character}}}};
  Target T;
  if (!findTarget(Q, T) || T.Idx->Symbols[T.Sym].Kind != SymKind::Routine)
    return "there is no routine here";
  const SymbolIndex &Idx = *T.Idx;
  const Symbol &Sym = Idx.Symbols[T.Sym];
  if (Sym.Parent >= 0 && Idx.Symbols[Sym.Parent].Kind != SymKind::Unit &&
      Idx.Symbols[Sym.Parent].Kind != SymKind::Program)
    return "a local routine cannot move";
  const std::string &DefPath = Idx.Files[Sym.File];
  if (!Idx.LibraryDir.empty() && llvm::StringRef(DefPath).starts_with(Idx.LibraryDir))
    return "'" + Sym.Name + "' is declared in p3's unit library, which a project does not edit";
  for (const Occurrence &O : T.Occs) {
    const std::string &P = O.Idx->Files[O.File];
    auto Doc = Docs.find(P);
    if (Doc != Docs.end() && Doc->second.Text != O.Idx->Texts[O.File])
      return "'" + llvm::sys::path::filename(P).str() + "' has changes that do not parse; fix them first";
    Texts[P] = O.Idx->Texts[O.File];
  }
  llvm::StringRef DefText = Idx.Texts[Sym.File];
  Texts[DefPath] = DefText.str();
  std::vector<size_t> Names, Uses;
  std::set<std::string> Others; // the other files that use it
  for (const Occurrence &O : T.Occs) {
    const std::string &P = O.Idx->Files[O.File];
    if (P != DefPath) {
      Others.insert(P);
      continue;
    }
    std::optional<Signature> S = signatureAt(DefText, O.Begin);
    if (S && S->NameBegin == O.Begin)
      Names.push_back(O.Begin);
    else
      Uses.push_back(O.Begin);
  }
  std::sort(Names.begin(), Names.end());
  Names.erase(std::unique(Names.begin(), Names.end()), Names.end());
  std::string Why;
  if (Op == "public" || Op == "private") {
    if (Op == "private" && !Others.empty())
      return "'" + Sym.Name + "' is used in " + llvm::sys::path::filename(*Others.begin()).str() +
             ", which could not see it then";
    std::optional<std::vector<TextEdit>> Es = changeVisibility(DefText, Names, Uses, Op == "public", Why);
    if (!Es)
      return Why;
    Edits[DefPath] = *Es;
  } else {
    // the other unit, one the routine's file uses
    std::vector<std::string> Used = usedUnits(DefText);
    if (std::find(Used.begin(), Used.end(), llvm::StringRef(Unit).lower()) == Used.end())
      return "the file does not use unit '" + Unit + "'";
    int US = -1;
    std::string SrcName;
    for (size_t K = 0; K < Idx.Symbols.size(); ++K) {
      const Symbol &S = Idx.Symbols[K];
      if (S.Kind == SymKind::Unit && llvm::StringRef(S.Name).equals_insensitive(Unit))
        US = static_cast<int>(K);
      if ((S.Kind == SymKind::Unit || S.Kind == SymKind::Program) && S.File == Sym.File)
        SrcName = S.Name;
    }
    if (US < 0)
      return "unit '" + Unit + "' has not been analysed";
    const std::string &DestPath = Idx.Files[Idx.Symbols[US].File];
    const std::string &DestName = Idx.Symbols[US].Name;
    if (UnitName)
      *UnitName = DestName;
    if (DestPath == DefPath)
      return "the routine is in that unit";
    if (!Idx.LibraryDir.empty() && llvm::StringRef(DestPath).starts_with(Idx.LibraryDir))
      return "unit '" + DestName + "' is in p3's unit library, which a project does not edit";
    if (auto Doc = Docs.find(DestPath); Doc != Docs.end() && Doc->second.Text != Idx.Texts[Idx.Symbols[US].File])
      return "'" + llvm::sys::path::filename(DestPath).str() + "' has changes that do not parse; fix them first";
    llvm::StringRef DestText = Idx.Texts[Idx.Symbols[US].File];
    Texts[DestPath] = DestText.str();
    std::optional<RoutineMove> M = moveRoutine(DefText, Names, DestText, Why);
    if (!M)
      return Why;
    Edits[DefPath] = M->SrcEdits;
    for (const TextEdit &E : M->DestEdits)
      Edits[DestPath].push_back(E);
    // its uses elsewhere: unit.name qualified with the other unit, which
    // their files use
    std::set<std::string> Added;
    for (const Occurrence &O : T.Occs) {
      const std::string &P = O.Idx->Files[O.File];
      if (P == DefPath)
        continue;
      llvm::StringRef FT = Texts[P];
      if (O.Begin > 1 && FT[O.Begin - 1] == '.') {
        size_t QB = O.Begin - 1;
        while (QB > 0 && isWordChar(FT[QB - 1]))
          --QB;
        if (FT.substr(QB, O.Begin - 1 - QB).equals_insensitive(SrcName))
          Edits[P].push_back({QB, O.Begin - 1, DestName});
      }
      if (P != DestPath && !Added.count(P)) {
        Added.insert(P);
        std::vector<std::string> FU = usedUnits(FT);
        if (std::find(FU.begin(), FU.end(), llvm::StringRef(DestName).lower()) == FU.end())
          if (std::optional<TextEdit> U = addToUses(FT, O.Begin, DestName))
            Edits[P].push_back(*U);
      }
    }
  }
  for (auto &[P, Es] : Edits) {
    std::stable_sort(Es.begin(), Es.end(), [](const TextEdit &A, const TextEdit &B) { return A.Begin < B.Begin; });
    for (size_t K = 1; K < Es.size(); ++K)
      if (Es[K].Begin < Es[K - 1].End)
        return "the edits at " + llvm::sys::path::filename(P).str() + ":" + lineOf(Texts[P], Es[K].Begin) +
               " overlap";
    std::string NT = Texts[P];
    for (auto It = Es.rbegin(); It != Es.rend(); ++It)
      NT.replace(It->Begin, It->End - It->Begin, It->NewText);
    NewTexts[P] = std::move(NT);
  }
  return "";
}

Value Server::resolveRoutine(const Object &A, const std::string &URI, size_t Offset, const std::string &Op,
                             const std::string &Unit) {
  std::map<std::string, std::vector<TextEdit>> Edits;
  std::map<std::string, std::string> NewTexts, Texts;
  std::string Problem = routineEdits(URI, Offset, Op, Unit, Edits, NewTexts, Texts);
  if (Problem.empty())
    Problem = newErrorProblem(NewTexts, {}, Op == "move" ? "moving it" : "the change");
  if (!Problem.empty()) {
    RequestError = Problem;
    return nullptr;
  }
  return withEdits(A, Edits, Texts);
}

Value Server::withEdits(const Object &A, const std::map<std::string, std::vector<TextEdit>> &Edits,
                        std::map<std::string, std::string> &Texts) {
  Object Changes;
  for (auto &[Path, Es] : Edits) {
    llvm::StringRef Text = Texts[Path];
    Array L;
    for (const TextEdit &Ed : Es) {
      Position B = positionAt(Text, Ed.Begin, Encoding), E = positionAt(Text, Ed.End, Encoding);
      L.push_back(Object{{"range", Object{{"start", Object{{"line", B.Line}, {"character", B.Character}}},
                                          {"end", Object{{"line", E.Line}, {"character", E.Character}}}}},
                         {"newText", Ed.NewText}});
    }
    Changes[pathToUri(Path)] = std::move(L);
  }
  Object R(A);
  R["edit"] = Object{{"changes", std::move(Changes)}};
  return R;
}

//===- Encapsulate field ---------------------------------------------------===//

std::string Server::encapsulationEdits(const std::string &URI, size_t Offset,
                                       std::map<std::string, std::vector<TextEdit>> &Edits,
                                       std::map<std::string, std::string> &NewTexts,
                                       std::map<std::string, std::string> &Texts) {
  std::string Path;
  auto D = uriToPath(URI, Path) ? Docs.find(overlayKey(Path)) : Docs.end();
  if (D == Docs.end())
    return "the document is not open";
  llvm::StringRef Text = D->second.Text;
  Position Ps = positionAt(Text, Offset, Encoding);
  Object Q{{"textDocument", Object{{"uri", URI}}}, {"position", Object{{"line", Ps.Line}, {"character", Ps.Character}}}};
  Target T;
  if (!findTarget(Q, T) || T.Idx->Symbols[T.Sym].Kind != SymKind::Field)
    return "there is no field here";
  const SymbolIndex &Idx = *T.Idx;
  const Symbol &Sym = Idx.Symbols[T.Sym];
  if (!Idx.LibraryDir.empty() && llvm::StringRef(Idx.Files[Sym.File]).starts_with(Idx.LibraryDir))
    return "'" + Sym.Name + "' is declared in p3's unit library, which a project does not edit";
  const Occurrence *Def = nullptr;
  for (const Occurrence &O : T.Occs) {
    const std::string &P = O.Idx->Files[O.File];
    auto Doc = Docs.find(P);
    if (Doc != Docs.end() && Doc->second.Text != O.Idx->Texts[O.File])
      return "'" + llvm::sys::path::filename(P).str() + "' has changes that do not parse; fix them first";
    Texts[P] = O.Idx->Texts[O.File];
    if (O.Def)
      Def = &O;
  }
  if (!Def)
    return "the field's declaration is not in the project";
  const std::string &DefPath = Def->Idx->Files[Def->File];
  llvm::StringRef DefText = Def->Idx->Texts[Def->File];
  std::string Why;
  std::optional<Encapsulation> X = encapsulateField(DefText, Def->Begin, Why);
  if (!X)
    return Why;
  Edits[DefPath] = X->Edits;
  for (const Occurrence &O : T.Occs) {
    if (O.Def)
      continue;
    const std::string &P = O.Idx->Files[O.File];
    bool In = false;
    if (P == DefPath)
      for (auto [B, E] : X->Inside)
        In |= B <= O.Begin && O.Begin < E;
    const std::string &New = In ? X->Field : X->Property;
    if (Texts[P].substr(O.Begin, O.End - O.Begin) != New)
      Edits[P].push_back({O.Begin, O.End, New});
  }
  for (auto &[P, Es] : Edits) {
    std::stable_sort(Es.begin(), Es.end(), [](const TextEdit &A, const TextEdit &B) { return A.Begin < B.Begin; });
    for (size_t K = 1; K < Es.size(); ++K)
      if (Es[K].Begin < Es[K - 1].End)
        return "the edits at " + llvm::sys::path::filename(P).str() + ":" + lineOf(Texts[P], Es[K].Begin) +
               " overlap";
    std::string NT = Texts[P];
    for (auto It = Es.rbegin(); It != Es.rend(); ++It)
      NT.replace(It->Begin, It->End - It->Begin, It->NewText);
    NewTexts[P] = std::move(NT);
  }
  return "";
}

Value Server::resolveEncapsulation(const Object &A, const std::string &URI, size_t Offset) {
  std::map<std::string, std::vector<TextEdit>> Edits;
  std::map<std::string, std::string> NewTexts, Texts;
  std::string Problem = encapsulationEdits(URI, Offset, Edits, NewTexts, Texts);
  if (Problem.empty())
    Problem = newErrorProblem(NewTexts, {}, "encapsulating it");
  if (!Problem.empty()) {
    RequestError = Problem;
    return nullptr;
  }
  Object Changes;
  for (auto &[Path, Es] : Edits) {
    llvm::StringRef Text = Texts[Path];
    Array L;
    for (const TextEdit &Ed : Es) {
      Position B = positionAt(Text, Ed.Begin, Encoding), E = positionAt(Text, Ed.End, Encoding);
      L.push_back(Object{{"range", Object{{"start", Object{{"line", B.Line}, {"character", B.Character}}},
                                          {"end", Object{{"line", E.Line}, {"character", E.Character}}}}},
                         {"newText", Ed.NewText}});
    }
    Changes[pathToUri(Path)] = std::move(L);
  }
  Object R(A);
  R["edit"] = Object{{"changes", std::move(Changes)}};
  return R;
}

//===- Extract procedure ---------------------------------------------------===//

std::optional<Extraction> Server::inlineAt(const std::string &URI, size_t Offset, std::string &Why) {
  std::string Path;
  auto D = uriToPath(URI, Path) ? Docs.find(overlayKey(Path)) : Docs.end();
  if (D == Docs.end())
    return std::nullopt;
  llvm::StringRef Text = D->second.Text;
  Position Ps = positionAt(Text, Offset, Encoding);
  Object Q{{"textDocument", Object{{"uri", URI}}}, {"position", Object{{"line", Ps.Line}, {"character", Ps.Character}}}};
  Target T;
  if (!findTarget(Q, T) || T.Idx->Symbols[T.Sym].Kind != SymKind::Var || T.Idx->Texts[T.File] != Text) {
    Why = "there is no variable here";
    return std::nullopt;
  }
  std::optional<size_t> Decl;
  std::vector<size_t> Refs;
  for (const Occurrence &O : T.Occs) {
    if (O.Idx->Files[O.File] != D->first()) {
      Why = "the variable is used in another file";
      return std::nullopt;
    }
    if (O.Def)
      Decl = O.Begin;
    else
      Refs.push_back(O.Begin);
  }
  if (!Decl) {
    Why = "the variable's declaration is not in this file";
    return std::nullopt;
  }
  std::sort(Refs.begin(), Refs.end());
  return inlineVariable(Text, *Decl, Refs, Why);
}

std::optional<Extraction> Server::withAt(const std::string &URI, size_t Offset, std::string &Why) {
  std::string Path;
  auto D = uriToPath(URI, Path) ? Docs.find(overlayKey(Path)) : Docs.end();
  if (D == Docs.end())
    return std::nullopt;
  llvm::StringRef Text = D->second.Text;
  Position Ps = positionAt(Text, Offset, Encoding);
  Object Q{{"textDocument", Object{{"uri", URI}}}, {"position", Object{{"line", Ps.Line}, {"character", Ps.Character}}}};
  std::shared_ptr<SymbolIndex> Idx;
  unsigned File;
  size_t Off;
  if (!queryTarget(Q, Idx, File, Off, true) || Idx->Texts[File] != Text) {
    Why = "the file has not been analysed";
    return std::nullopt;
  }
  std::vector<std::pair<size_t, size_t>> Uses;
  std::set<size_t> Calls;
  for (const Reference &R : Idx->Refs) {
    if (R.File != File)
      continue;
    if (R.With >= 0)
      Uses.push_back({R.Begin, static_cast<size_t>(R.With)});
    SymKind K = Idx->Symbols[R.Sym].Kind;
    if (K == SymKind::Routine || K == SymKind::Method || K == SymKind::Constructor)
      Calls.insert(R.Begin);
  }
  return removeWith(Text, Offset, Uses, Calls, Why);
}

Value Server::resolveExtraction(const Object &A, const std::string &URI, size_t Begin, size_t End,
                                const std::string &Op) {
  std::string Path;
  auto D = uriToPath(URI, Path) ? Docs.find(overlayKey(Path)) : Docs.end();
  if (D == Docs.end()) {
    RequestError = "the file is not open";
    return nullptr;
  }
  llvm::StringRef Text = D->second.Text;
  std::string Why;
  std::optional<Extraction> X = Op == "variable" ? extractVariable(Text, Begin, End, Why)
                                : Op == "inline" ? inlineAt(URI, Begin, Why)
                                : Op == "with"   ? withAt(URI, Begin, Why)
                                                 : extractProcedure(Text, Begin, End, Why);
  if (!X) {
    RequestError = Why;
    return nullptr;
  }
  std::string NT = Text.str();
  std::vector<TextEdit> Es = X->Edits;
  std::sort(Es.begin(), Es.end(), [](const TextEdit &P, const TextEdit &Q) { return P.Begin > Q.Begin; });
  for (const TextEdit &Ed : Es)
    NT.replace(Ed.Begin, Ed.End - Ed.Begin, Ed.NewText);
  std::string Problem =
      newErrorProblem({{D->first().str(), NT}}, {},
                      Op == "inline" ? "inlining it" : Op == "with" ? "removing it" : "extracting it");
  if (!Problem.empty()) {
    RequestError = Problem;
    return nullptr;
  }
  Array L;
  for (const TextEdit &Ed : X->Edits) {
    Position B = positionAt(Text, Ed.Begin, Encoding), E = positionAt(Text, Ed.End, Encoding);
    L.push_back(Object{{"range", Object{{"start", Object{{"line", B.Line}, {"character", B.Character}}},
                                        {"end", Object{{"line", E.Line}, {"character", E.Character}}}}},
                       {"newText", Ed.NewText}});
  }
  Object R(A);
  R["edit"] = Object{{"changes", Object{{URI, std::move(L)}}}};
  return R;
}
