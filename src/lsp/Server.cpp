// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/LSP/Server.h"
#include "p3/LSP/Refactor.h"
#include "p3/Support/InputHashes.h"

#include "p3/LSP/Transport.h"
#include "p3/Basic/UnitScopes.h"

#include "llvm/Support/Path.h"

#include <algorithm>
#include <chrono>
#include <functional>
#include <condition_variable>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>

using namespace p3;
using namespace p3::lsp;
namespace {

/// The reader thread's queue.
struct Inbox {
  std::mutex M;
  std::condition_variable CV;
  std::deque<std::string> Q;
  bool Closed = false;
};

int lspSeverity(Severity S) {
  switch (S) {
  case Severity::Warning: return 2;
  case Severity::Note: return 3;
  case Severity::Remark: return 3;
  default: return 1;
  }
}

} // namespace

void Server::send(const json::Value &V) {
  std::string S;
  llvm::raw_string_ostream OS(S);
  OS << V;
  writeMessage(Out, OS.str());
}

void Server::reply(const json::Value &ID, json::Value Result) {
  send(json::Object{{"jsonrpc", "2.0"}, {"id", ID}, {"result", std::move(Result)}});
}

void Server::replyError(const json::Value &ID, int Code, llvm::StringRef Msg) {
  send(json::Object{{"jsonrpc", "2.0"},
                    {"id", ID},
                    {"error", json::Object{{"code", Code}, {"message", Msg}}}});
}

void Server::notify(llvm::StringRef Method, json::Value Params) {
  send(json::Object{{"jsonrpc", "2.0"}, {"method", Method}, {"params", std::move(Params)}});
}

json::Value Server::initializeResult(const json::Object &Params) {
  // UTF-8 positions if the client offers them; else UTF-16, the default.
  const char *Chosen = "utf-16";
  if (const json::Object *Caps = Params.getObject("capabilities"))
    if (const json::Object *General = Caps->getObject("general"))
      if (const json::Array *Encs = General->getArray("positionEncodings"))
        for (const json::Value &E : *Encs)
          if (E.getAsString() == "utf-8") {
            Chosen = "utf-8";
            Encoding = PosEncoding::UTF8;
          }
  // code actions whose edit the client asks for when one is chosen
  if (const json::Object *Caps = Params.getObject("capabilities"))
    if (const json::Object *TD = Caps->getObject("textDocument"))
      if (const json::Object *CA = TD->getObject("codeAction"))
        if (const json::Object *RS = CA->getObject("resolveSupport"))
          if (const json::Array *Props = RS->getArray("properties"))
            for (const json::Value &V : *Props)
              ResolveEdits |= V.getAsString() == "edit";
  // renaming a unit renames its file, if the client can (a RenameFile operation)
  if (const json::Object *Caps = Params.getObject("capabilities"))
    if (const json::Object *WS = Caps->getObject("workspace"))
      if (const json::Object *WE = WS->getObject("workspaceEdit"))
        if (WE->getBoolean("documentChanges").value_or(false))
          if (const json::Array *Ops = WE->getArray("resourceOperations"))
            for (const json::Value &V : *Ops)
              RenameFiles |= V.getAsString() == "rename";
  // the workspace folders: their projects' programs are analysed too
  auto AddFolder = [&](llvm::StringRef URI) {
    std::string Path;
    if (uriToPath(URI, Path))
      WorkspaceFolders.push_back(overlayKey(Path));
  };
  if (const json::Array *WF = Params.getArray("workspaceFolders"))
    for (const json::Value &F : *WF)
      if (const json::Object *FO = F.getAsObject())
        if (auto U = FO->getString("uri"))
          AddFolder(*U);
  if (WorkspaceFolders.empty())
    if (auto U = Params.getString("rootUri"))
      AddFolder(*U);
  if (const json::Object *IO = Params.getObject("initializationOptions"))
    if (auto M = IO->getString("defaultMode"))
      Opts.DefaultMode = M->str();
  return json::Object{
      {"capabilities",
       json::Object{
           {"positionEncoding", Chosen},
           {"definitionProvider", true},
           {"hoverProvider", true},
           {"completionProvider",
            json::Object{{"triggerCharacters", json::Array{"."}}, {"resolveProvider", false}}},
           {"signatureHelpProvider",
            json::Object{{"triggerCharacters", json::Array{"(", ","}},
                         {"retriggerCharacters", json::Array{","}}}},
           {"documentSymbolProvider", true},
           {"referencesProvider", true},
           {"documentHighlightProvider", true},
           {"renameProvider", json::Object{{"prepareProvider", true}}},
           {"workspaceSymbolProvider", true},
           {"workspace",
            json::Object{{"fileOperations",
                          json::Object{{"willRename",
                                        json::Object{{"filters",
                                                      json::Array{json::Object{
                                                          {"scheme", "file"},
                                                          {"pattern", json::Object{{"glob", "**/*.{pas,pp}"},
                                                                                   {"options", json::Object{{"ignoreCase", true}}}}}}}}}}}}}},
           {"foldingRangeProvider", true},
           {"inlayHintProvider", true},
           {"codeActionProvider",
            json::Object{{"codeActionKinds", json::Array{"quickfix", "refactor.extract", "refactor.inline", "refactor.rewrite", "source.organizeImports"}},
                         {"resolveProvider", true}}},
           {"semanticTokensProvider",
            json::Object{{"legend", semanticTokensLegend()}, {"full", true}}},
           {"textDocumentSync",
            json::Object{{"openClose", true},
                         {"change", 1}, // the whole text
                         {"save", json::Object{{"includeText", false}}}}}}},
      {"serverInfo", json::Object{{"name", "p3-lsp"}, {"version", "0.1"}}}};
}

void Server::didOpen(const json::Object &P) {
  const json::Object *TD = P.getObject("textDocument");
  if (!TD)
    return;
  auto URI = TD->getString("uri");
  auto Text = TD->getString("text");
  std::string Path;
  if (!URI || !Text || !uriToPath(*URI, Path))
    return;
  Document &D = Docs[overlayKey(Path)];
  D.Path = overlayKey(Path);
  D.Text = Text->str();
  D.Version = static_cast<int>(TD->getInteger("version").value_or(0));
  Dirty = true;
}

void Server::didChange(const json::Object &P) {
  const json::Object *TD = P.getObject("textDocument");
  const json::Array *Changes = P.getArray("contentChanges");
  if (!TD || !Changes || Changes->empty())
    return;
  auto URI = TD->getString("uri");
  std::string Path;
  if (!URI || !uriToPath(*URI, Path))
    return;
  auto It = Docs.find(overlayKey(Path));
  if (It == Docs.end())
    return;
  // full-text sync: the last change holds the whole text
  if (const json::Object *C = Changes->back().getAsObject())
    if (auto Text = C->getString("text"))
      It->second.Text = Text->str();
  It->second.Version = static_cast<int>(TD->getInteger("version").value_or(It->second.Version + 1));
  Dirty = true;
}

void Server::didClose(const json::Object &P) {
  const json::Object *TD = P.getObject("textDocument");
  if (!TD)
    return;
  auto URI = TD->getString("uri");
  std::string Path;
  if (!URI || !uriToPath(*URI, Path))
    return;
  std::string Key = overlayKey(Path);
  Docs.erase(Key);
  Indexes.erase(Key);
  LastPublished.erase(Key); // (the clearing below is always sent)
  // what the closed file's analysis published goes away with it
  auto It = PublishedBy.find(Key);
  if (It != PublishedBy.end()) {
    for (const std::string &F : It->second)
      publish(F, {}, std::nullopt);
    PublishedBy.erase(It);
  }
  Dirty = true; // the others may have used its text
}

void Server::publish(const std::string &Path, const std::vector<FileDiagnostic> &D,
                     std::optional<int> Version) {
  json::Array Arr;
  for (const FileDiagnostic &F : D)
    Arr.push_back(json::Object{
        {"range",
         json::Object{{"start", json::Object{{"line", F.Begin.Line}, {"character", F.Begin.Character}}},
                      {"end", json::Object{{"line", F.End.Line}, {"character", F.End.Character}}}}},
        {"severity", lspSeverity(F.Sev)},
        {"source", "p3"},
        {"message", F.Message}});
  json::Object P{{"uri", pathToUri(Path)}, {"diagnostics", std::move(Arr)}};
  if (Version)
    P["version"] = *Version;
  // what the client has already: not sent again
  std::string Key;
  llvm::raw_string_ostream KS(Key);
  KS << json::Value(json::Object(P));
  auto Last = LastPublished.find(Path);
  if (Last != LastPublished.end() && Last->second == KS.str())
    return;
  LastPublished[Path] = KS.str();
  notify("textDocument/publishDiagnostics", std::move(P));
}

void Server::analyseAll() {
  Overlay Text;
  for (auto &KV : Docs)
    Text[KV.first()] = KV.second.Text;
  // Every open program or unit is a root (an include file is analysed
  // through the file that includes it).
  std::vector<std::string> Roots, ProjectRoots;
  collectRoots(Roots, ProjectRoots);
  (void)ProjectRoots; // (analysed when a request needs them: analyseProjects)
  for (const std::string &Root : Roots) {
    AnalysisResult R = analyseRoot(Root, Text);
    if (R.Index)
      Indexes[Root] = R.Index;
    if (R.Crashed) {
      std::fprintf(stderr, "p3-lsp: the analysis of %s crashed\n", Root.c_str());
      continue; // keep what was published
    }
    // The diagnostics by file. The root's own are always published; those in
    // other files, if not open (open ones are roots, with their own).
    std::map<std::string, std::vector<FileDiagnostic>> ByFile;
    ByFile[Root]; // (an empty list clears the root's)
    for (FileDiagnostic &F : R.Diagnostics) {
      std::string Key = F.Path.empty() ? Root : overlayKey(F.Path);
      if (Key != Root) {
        auto It = Docs.find(Key);
        if (It != Docs.end() && llvm::sys::path::extension(Key).equals_insensitive(".pas"))
          continue;
      }
      ByFile[Key].push_back(std::move(F));
    }
    std::set<std::string> Now;
    for (auto &KV : ByFile) {
      Now.insert(KV.first);
      auto D = Docs.find(KV.first);
      publish(KV.first, KV.second,
              D != Docs.end() ? std::optional<int>(D->second.Version) : std::nullopt);
    }
    // files it published for before and no longer: cleared
    for (const std::string &Old : PublishedBy[Root])
      if (!Now.count(Old))
        publish(Old, {}, std::nullopt);
    PublishedBy[Root] = std::move(Now);
  }
  Dirty = false;
  ProjectsStale = true; // (the text they were analysed from has changed)
}

/// The projects' main programs that are not open, analysed for what they know
/// (references, rename, workspace symbols) and publishing nothing. Not with
/// the open files' analyses: a project can be large, and the diagnostics of a
/// file being typed must not wait for it.
void Server::analyseProjects() {
  if (!ProjectsStale)
    return;
  ProjectsStale = false;
  Overlay Text;
  for (auto &KV : Docs)
    Text[KV.first()] = KV.second.Text;
  std::vector<std::string> Open, Project;
  collectRoots(Open, Project);
  for (const std::string &Root : Project) {
    AnalysisResult R = analyseRoot(Root, Text);
    if (R.Index)
      Indexes[Root] = R.Index;
  }
}

AnalysisResult Server::analyseRoot(const std::string &Root,
                                   const Overlay &Text) {
  auto It = Analysed.find(Root);
  if (It != Analysed.end() && unchanged(It->second))
    return It->second;
  if (std::getenv("P3_LSP_TRACE"))
    std::fprintf(stderr, "p3-lsp: analysed %s\n", Root.c_str());
  AnalysisOptions AO;
  AO.File = Root;
  AO.DefaultMode = Opts.DefaultMode;
  AO.Encoding = Encoding;
  AnalysisResult R = analyze(AO, Text);
  if (R.Files.empty())
    Analysed.erase(Root);
  else
    Analysed[Root] = R;
  return R;
}

bool Server::unchanged(const AnalysisResult &R) {
  for (const auto &[Path, Hash] : R.Files) {
    auto Doc = Docs.find(Path);
    uint64_t Now = Doc != Docs.end()
                       ? p3_hash_bytes(Doc->second.Text.data(),
                                       Doc->second.Text.size())
                       : p3_hash_file(Path.c_str());
    if (Now != Hash)
      return false;
  }
  for (const auto &[Dir, Hash] : R.Dirs)
    if (p3_hash_dir(Dir.c_str()) != Hash)
      return false;
  return true;
}

bool Server::handle(const json::Value &Msg, int &ExitCode) {
  const json::Object *O = Msg.getAsObject();
  if (!O)
    return true;
  auto Method = O->getString("method");
  const json::Value *ID = O->get("id");
  const json::Object *Params = O->getObject("params");
  json::Object Empty;
  if (!Params)
    Params = &Empty;
  if (!Method)
    return true; // a response to us: none are sent
  if (*Method == "exit") {
    ExitCode = ShutdownRequested ? 0 : 1;
    return false;
  }
  if (*Method == "initialize") {
    if (!ID)
      return true;
    Initialized = true;
    reply(*ID, initializeResult(*Params));
    return true;
  }
  if (!Initialized) {
    if (ID)
      replyError(*ID, -32002, "the server is not initialized");
    return true;
  }
  if (*Method == "shutdown") {
    ShutdownRequested = true;
    if (ID)
      reply(*ID, nullptr);
    return true;
  }
  if (ShutdownRequested) {
    if (ID)
      replyError(*ID, -32600, "the server is shutting down");
    return true;
  }
  if (*Method == "textDocument/completion" || *Method == "textDocument/signatureHelp") {
    if (!ID)
      return true;
    reply(*ID, *Method == "textDocument/completion" ? completion(*Params) : signatureHelp(*Params));
    return true;
  }
  if (*Method == "textDocument/references" || *Method == "textDocument/documentHighlight" ||
      *Method == "textDocument/prepareRename" || *Method == "textDocument/rename" ||
      *Method == "workspace/symbol" || *Method == "workspace/willRenameFiles") {
    if (!ID)
      return true;
    if (Dirty) // the answer is about the text as it is now
      analyseAll();
    analyseProjects();
    RequestError.clear();
    json::Value R = *Method == "textDocument/references"       ? references(*Params)
                    : *Method == "textDocument/documentHighlight" ? documentHighlight(*Params)
                    : *Method == "textDocument/prepareRename"   ? prepareRename(*Params)
                    : *Method == "textDocument/rename"          ? rename(*Params)
                    : *Method == "workspace/willRenameFiles"    ? willRenameFiles(*Params)
                                                                : workspaceSymbols(*Params);
    if (!RequestError.empty())
      replyError(*ID, -32803, RequestError); // RequestFailed: the client shows the message
    else
      reply(*ID, std::move(R));
    return true;
  }
  if (*Method == "codeAction/resolve") {
    if (!ID)
      return true;
    if (Dirty)
      analyseAll();
    analyseProjects();
    RequestError.clear();
    json::Value R = resolveCodeAction(*Params);
    if (!RequestError.empty())
      replyError(*ID, -32803, RequestError);
    else
      reply(*ID, std::move(R));
    return true;
  }
  if (*Method == "textDocument/foldingRange" || *Method == "textDocument/codeAction") {
    if (ID)
      reply(*ID, *Method == "textDocument/codeAction" ? codeActions(*Params) : foldingRanges(*Params));
    return true;
  }
  if (*Method == "textDocument/semanticTokens/full" || *Method == "textDocument/inlayHint") {
    if (!ID)
      return true;
    if (Dirty)
      analyseAll();
    reply(*ID, *Method == "textDocument/inlayHint" ? inlayHints(*Params) : semanticTokens(*Params));
    return true;
  }
  if (*Method == "textDocument/definition" || *Method == "textDocument/hover" ||
      *Method == "textDocument/documentSymbol") {
    if (!ID)
      return true;
    if (Dirty) // the answer is about the text as it is now
      analyseAll();
    reply(*ID, *Method == "textDocument/definition" ? definition(*Params)
               : *Method == "textDocument/hover"    ? hover(*Params)
                                                    : documentSymbols(*Params));
    return true;
  }
  if (*Method == "textDocument/didOpen")
    didOpen(*Params);
  else if (*Method == "textDocument/didChange")
    didChange(*Params);
  else if (*Method == "textDocument/didClose")
    didClose(*Params);
  else if (*Method == "textDocument/didSave")
    Dirty = true;
  else if (*Method == "workspace/didChangeConfiguration") {
    if (const json::Object *S = Params->getObject("settings"))
      if (const json::Object *P3 = S->getObject("p3"))
        if (auto M = P3->getString("defaultMode")) {
          Opts.DefaultMode = M->str();
          Dirty = true;
        }
  } else if (ID)
    replyError(*ID, -32601, "method not found: " + Method->str());
  // (other notifications, "initialized" and "$/..." among them, are ignored)
  return true;
}

//===----------------------------------------------------------------------===//
// Definition, hover, outline
//===----------------------------------------------------------------------===//

std::shared_ptr<SymbolIndex> Server::indexFor(const std::string &File, unsigned &FileNo) {
  auto Own = Indexes.find(File);
  if (Own != Indexes.end()) {
    int F = Own->second->fileIndex(File);
    if (F >= 0) {
      FileNo = static_cast<unsigned>(F);
      return Own->second;
    }
  }
  for (auto &KV : Indexes) {
    int F = KV.second->fileIndex(File);
    if (F >= 0) {
      FileNo = static_cast<unsigned>(F);
      return KV.second;
    }
  }
  return nullptr;
}

namespace {

/// The start of each line of Text (and a last one past the end).
std::vector<size_t> lineStarts(llvm::StringRef Text) {
  std::vector<size_t> S{0};
  for (size_t I = 0; I < Text.size(); ++I)
    if (Text[I] == '\n')
      S.push_back(I + 1);
  if (S.back() != Text.size())
    S.push_back(Text.size());
  return S;
}

/// Which lines of A are lines of B, in order: A's line I is B's line
/// To[I], or -1 (Myers' shortest edit script; beyond Limit edits, only the
/// common beginning and end are matched).
void diffLines(const std::vector<llvm::StringRef> &A, const std::vector<llvm::StringRef> &B,
               std::vector<int> &AToB, std::vector<int> &BToA) {
  const int N = static_cast<int>(A.size()), M = static_cast<int>(B.size());
  AToB.assign(N, -1);
  BToA.assign(M, -1);
  int Lo = 0;
  while (Lo < N && Lo < M && A[Lo] == B[Lo]) {
    AToB[Lo] = BToA[Lo] = Lo;
    ++Lo;
  }
  int HiA = N, HiB = M;
  while (HiA > Lo && HiB > Lo && A[HiA - 1] == B[HiB - 1]) {
    --HiA;
    --HiB;
    AToB[HiA] = HiB;
    BToA[HiB] = HiA;
  }
  const int Limit = 400;
  int Na = HiA - Lo, Nb = HiB - Lo;
  if (Na == 0 || Nb == 0)
    return;
  // Myers on the middle: V[k] is the furthest x on diagonal k
  std::vector<std::vector<int>> Trace;
  std::vector<int> V(2 * Limit + 3, 0);
  auto At = [&](std::vector<int> &Vec, int K) -> int & { return Vec[K + Limit + 1]; };
  int FoundD = -1;
  for (int D = 0; D <= std::min(Limit, Na + Nb) && FoundD < 0; ++D) {
    Trace.push_back(V);
    for (int K = -D; K <= D; K += 2) {
      int X = (K == -D || (K != D && At(V, K - 1) < At(V, K + 1))) ? At(V, K + 1)
                                                                  : At(V, K - 1) + 1;
      int Y = X - K;
      while (X < Na && Y < Nb && A[Lo + X] == B[Lo + Y]) {
        ++X;
        ++Y;
      }
      At(V, K) = X;
      if (X >= Na && Y >= Nb) {
        FoundD = D;
        break;
      }
    }
  }
  if (FoundD < 0)
    return; // too different: only the ends are known
  int X = Na, Y = Nb;
  for (int D = FoundD; D > 0; --D) {
    std::vector<int> &Prev = Trace[D];
    int K = X - Y;
    int PK = (K == -D || (K != D && At(Prev, K - 1) < At(Prev, K + 1))) ? K + 1 : K - 1;
    int PX = At(Prev, PK), PY = PX - PK;
    while (X > PX && Y > PY && X > 0 && Y > 0 && X - 1 >= 0 && A[Lo + X - 1] == B[Lo + Y - 1] &&
           (X - 1 > PX || Y - 1 > PY || (X - 1 == PX && Y - 1 == PY) ? true : true)) {
      // the diagonal run after the edit
      if (X - PX == (PK == K + 1 ? 0 : 1) && Y - PY == (PK == K + 1 ? 1 : 0))
        break;
      --X;
      --Y;
      AToB[Lo + X] = Lo + Y;
      BToA[Lo + Y] = Lo + X;
    }
    X = PX;
    Y = PY;
  }
  // (what remains at D = 0 is the diagonal from the start)
  while (X > 0 && Y > 0) {
    --X;
    --Y;
    AToB[Lo + X] = Lo + Y;
    BToA[Lo + Y] = Lo + X;
  }
}

} // namespace

bool Server::EditMap::toOld(size_t N, size_t &O) const {
  if (Same) { O = N; return true; }
  auto It = std::upper_bound(NewStart.begin(), NewStart.end(), N);
  size_t L = static_cast<size_t>(It - NewStart.begin()) - 1;
  if (L >= NewToOld.size() || NewToOld[L] < 0)
    return false; // on a line the edit changed
  O = OldStart[NewToOld[L]] + (N - NewStart[L]);
  return true;
}

bool Server::EditMap::toNew(size_t N, size_t &O) const {
  if (Same) { O = N; return true; }
  auto It = std::upper_bound(OldStart.begin(), OldStart.end(), N);
  size_t L = static_cast<size_t>(It - OldStart.begin()) - 1;
  if (L >= OldToNew.size() || OldToNew[L] < 0)
    return false;
  O = NewStart[OldToNew[L]] + (N - OldStart[L]);
  return true;
}

Server::EditMap Server::editMap(const SymbolIndex &Idx, unsigned File) {
  EditMap M;
  auto D = Docs.find(Idx.Files[File]);
  if (D == Docs.end() || D->second.Text == Idx.Texts[File])
    return M;
  const std::string &Old = Idx.Texts[File], &New = D->second.Text;
  M.Same = false;
  M.OldStart = lineStarts(Old);
  M.NewStart = lineStarts(New);
  auto Lines = [](const std::string &T, const std::vector<size_t> &S) {
    std::vector<llvm::StringRef> L;
    for (size_t I = 0; I + 1 < S.size(); ++I)
      L.push_back(llvm::StringRef(T).slice(S[I], S[I + 1]));
    return L;
  };
  diffLines(Lines(Old, M.OldStart), Lines(New, M.NewStart), M.OldToNew, M.NewToOld);
  return M;
}

json::Value Server::range(const SymbolIndex &Idx, unsigned File, unsigned Begin, unsigned End) {
  EditMap M = editMap(Idx, File);
  llvm::StringRef Text = Idx.Texts[File];
  if (!M.Same) {
    size_t B, E;
    if (!M.toNew(Begin, B) || !M.toNew(End, E))
      return nullptr;
    Begin = static_cast<unsigned>(B);
    End = static_cast<unsigned>(E);
    Text = Docs.find(Idx.Files[File])->second.Text;
  }
  Position B = positionAt(Text, Begin, Encoding);
  Position E = positionAt(Text, End, Encoding);
  return json::Object{{"start", json::Object{{"line", B.Line}, {"character", B.Character}}},
                      {"end", json::Object{{"line", E.Line}, {"character", E.Character}}}};
}

bool Server::queryTarget(const json::Object &P, std::shared_ptr<SymbolIndex> &Idx,
                         unsigned &File, size_t &Offset, bool NeedPosition) {
  const json::Object *TD = P.getObject("textDocument");
  if (!TD)
    return false;
  auto URI = TD->getString("uri");
  std::string Path;
  if (!URI || !uriToPath(*URI, Path))
    return false;
  Idx = indexFor(overlayKey(Path), File);
  if (!Idx)
    return false;
  if (NeedPosition) {
    const json::Object *Pos = P.getObject("position");
    if (!Pos)
      return false;
    Position Ps;
    Ps.Line = static_cast<unsigned>(Pos->getInteger("line").value_or(0));
    Ps.Character = static_cast<unsigned>(Pos->getInteger("character").value_or(0));
    EditMap M = editMap(*Idx, File);
    if (M.Same) {
      Offset = offsetAt(Idx->Texts[File], Ps, Encoding);
    } else {
      size_t Now = offsetAt(Docs.find(Idx->Files[File])->second.Text, Ps, Encoding);
      if (!M.toOld(Now, Offset))
        return false; // on what was just edited: nothing is known of it
    }
  }
  return true;
}

json::Value Server::definition(const json::Object &P) {
  std::shared_ptr<SymbolIndex> Idx;
  unsigned File;
  size_t Off;
  if (!queryTarget(P, Idx, File, Off, true))
    return nullptr;
  int S = -1;
  if (const Reference *R = Idx->referenceAt(File, Off))
    S = static_cast<int>(R->Sym);
  else
    S = Idx->declarationAt(File, Off);
  if (S < 0)
    return nullptr;
  const Symbol &Sym = Idx->Symbols[S];
  json::Value Range = range(*Idx, Sym.File, Sym.NameBegin, Sym.NameEnd);
  if (Range.kind() == json::Value::Null)
    return nullptr;
  return json::Object{{"uri", pathToUri(Idx->Files[Sym.File])}, {"range", std::move(Range)}};
}

json::Value Server::hover(const json::Object &P) {
  std::shared_ptr<SymbolIndex> Idx;
  unsigned File;
  size_t Off;
  if (!queryTarget(P, Idx, File, Off, true))
    return nullptr;
  int S = -1;
  unsigned B = 0, E = 0;
  if (const Reference *R = Idx->referenceAt(File, Off)) {
    S = static_cast<int>(R->Sym);
    B = R->Begin;
    E = R->End;
  } else if ((S = Idx->declarationAt(File, Off)) >= 0) {
    B = Idx->Symbols[S].NameBegin;
    E = Idx->Symbols[S].NameEnd;
  }
  if (S < 0)
    return nullptr;
  const Symbol &Sym = Idx->Symbols[S];
  std::string MD = "```pascal\n" + Sym.Detail + "\n```";
  if (!Sym.Doc.empty())
    MD += "\n\n" + Sym.Doc;
  json::Value Range = range(*Idx, File, B, E);
  if (Range.kind() == json::Value::Null)
    return nullptr;
  return json::Object{{"contents", json::Object{{"kind", "markdown"}, {"value", MD}}},
                      {"range", std::move(Range)}};
}

//===----------------------------------------------------------------------===//
// Completion and signature help
//===----------------------------------------------------------------------===//

namespace {

bool isWordChar(char C) { return std::isalnum(static_cast<unsigned char>(C)) || C == '_'; }

/// Is Off inside a comment or a string literal of Text?
bool inCommentOrString(llvm::StringRef T, size_t Off) {
  size_t I = 0;
  while (I < Off && I < T.size()) {
    char C = T[I];
    if (C == '\'') {
      size_t J = I + 1;
      while (J < T.size() && T[J] != '\'' && T[J] != '\n')
        ++J;
      if (Off <= J)
        return true;
      I = J + 1;
    } else if (C == '/' && I + 1 < T.size() && T[I + 1] == '/') {
      size_t J = T.find('\n', I);
      if (J == llvm::StringRef::npos || Off <= J)
        return true;
      I = J + 1;
    } else if (C == '{' || (C == '(' && I + 1 < T.size() && T[I + 1] == '*')) {
      bool Brace = C == '{';
      size_t J = Brace ? T.find('}', I + 1) : T.find("*)", I + 2);
      if (J == llvm::StringRef::npos || Off <= J)
        return true;
      I = J + (Brace ? 1 : 2);
    } else
      ++I;
  }
  return false;
}

/// Is the position (the start of a word) in the list of a `uses` clause: after
/// `uses` and names with commas between? Before: the parts of the unit's name
/// before the word (acme.net.), in lower case and without a scope (System.).
bool inUsesClause(llvm::StringRef T, size_t Pos, std::string &Before) {
  size_t I = Pos;
  while (I > 0 && T[I - 1] == '.') {
    size_t E = --I;
    while (I > 0 && isWordChar(T[I - 1]))
      --I;
    if (I == E)
      return false;
  }
  Before = withoutUnitScope(T.slice(I, Pos).lower()).str();
  if (isUnitScope(llvm::StringRef(Before).split('.').first))
    Before.clear(); // (the scope alone)
  for (;;) {
    while (I > 0 && std::isspace(static_cast<unsigned char>(T[I - 1])))
      --I;
    if (I == 0)
      return false;
    if (T[I - 1] == ',') { // a name before it
      --I;
      while (I > 0 && std::isspace(static_cast<unsigned char>(T[I - 1])))
        --I;
      size_t E = I;
      while (I > 0 && (isWordChar(T[I - 1]) || T[I - 1] == '.'))
        --I;
      if (I == E)
        return false;
      continue;
    }
    size_t E = I;
    while (I > 0 && isWordChar(T[I - 1]))
      --I;
    return T.slice(I, E).equals_insensitive("uses");
  }
}

int lspCompletionKind(SymKind K) {
  switch (K) {
  case SymKind::Program: case SymKind::Unit: return 9;
  case SymKind::Routine: return 3;
  case SymKind::Method: return 2;
  case SymKind::Constructor: return 4;
  case SymKind::Var: case SymKind::Param: case SymKind::Label: return 6;
  case SymKind::Const: return 21;
  case SymKind::Type: case SymKind::Class: return 7;
  case SymKind::Record: return 22;
  case SymKind::Interface: return 8;
  case SymKind::Enum: return 13;
  case SymKind::EnumMember: return 20;
  case SymKind::Field: return 5;
  case SymKind::Property: return 10;
  }
  return 1;
}

} // namespace

AnalysisResult Server::query(const std::string &Key, const std::string &Text,
                             const CompletionRequest &Request) {
  Overlay O;
  for (auto &KV : Docs)
    O[KV.first()] = KV.second.Text;
  O[Key] = Text;
  AnalysisOptions AO;
  AO.File = Key;
  AO.DefaultMode = Opts.DefaultMode;
  AO.Encoding = Encoding;
  AO.Request = &Request;
  return analyze(AO, O);
}

json::Value Server::completion(const json::Object &P) {
  const json::Object *TD = P.getObject("textDocument");
  const json::Object *Pos = P.getObject("position");
  if (!TD || !Pos)
    return nullptr;
  auto URI = TD->getString("uri");
  std::string Path;
  if (!URI || !uriToPath(*URI, Path))
    return nullptr;
  std::string Key = overlayKey(Path);
  auto D = Docs.find(Key);
  if (D == Docs.end())
    return nullptr;
  llvm::StringRef Ext = llvm::sys::path::extension(Key);
  if (!Ext.equals_insensitive(".pas") && !Ext.equals_insensitive(".pp"))
    return nullptr;
  const std::string &T = D->second.Text;
  Position Ps;
  Ps.Line = static_cast<unsigned>(Pos->getInteger("line").value_or(0));
  Ps.Character = static_cast<unsigned>(Pos->getInteger("character").value_or(0));
  size_t Off = offsetAt(T, Ps, Encoding);
  json::Object Empty{{"isIncomplete", false}, {"items", json::Array{}}};
  if (inCommentOrString(T, Off))
    return std::move(Empty);

  size_t WordBegin = Off, WordEnd = Off;
  while (WordBegin > 0 && isWordChar(T[WordBegin - 1]))
    --WordBegin;
  while (WordEnd < T.size() && isWordChar(T[WordEnd]))
    ++WordEnd;
  CompletionRequest Req;
  Req.File = Key;
  std::string Text = T;
  if (std::string Before; inUsesClause(T, WordBegin, Before)) {
    Req.What = CompletionRequest::Uses;
    Req.Placeholder = Before;
    Req.Offset = static_cast<unsigned>(Off);
  } else if (WordBegin > 0 && T[WordBegin - 1] == '.' && (WordBegin < 2 || T[WordBegin - 2] != '.')) {
    // a member: put a name of our own in its place, so the expression parses
    Req.What = CompletionRequest::Member;
    Req.Placeholder = "__p3c";
    Req.Offset = static_cast<unsigned>(WordBegin);
    // At the end of a line outside parentheses it is a statement of its own,
    // and the next line's is not yet separated from it: add the ';'.
    size_t LineBegin = T.rfind('\n', WordBegin) == std::string::npos ? 0 : T.rfind('\n', WordBegin) + 1;
    int Open = 0;
    for (size_t I = LineBegin; I < WordBegin; ++I)
      Open += T[I] == '(' || T[I] == '[' ? 1 : T[I] == ')' || T[I] == ']' ? -1 : 0;
    size_t After = WordEnd;
    while (After < T.size() && (T[After] == ' ' || T[After] == '\t'))
      ++After;
    bool LineEnd = After >= T.size() || T[After] == '\n' || T[After] == '\r';
    Text = T.substr(0, WordBegin) + Req.Placeholder + (LineEnd && Open <= 0 ? ";" : "") +
           T.substr(WordEnd);
  } else {
    Req.What = CompletionRequest::Scope;
    Req.Offset = static_cast<unsigned>(Off);
  }
  AnalysisResult R = query(Key, Text, Req);
  json::Array Items;
  std::set<std::string> Labels;
  for (const CompletionItem &I : R.Completion.Items) {
    json::Object O{{"label", I.Label}, {"kind", lspCompletionKind(I.Kind)}};
    if (!I.Detail.empty())
      O["detail"] = I.Detail;
    Items.push_back(std::move(O));
    Labels.insert(llvm::StringRef(I.Label).lower());
  }
  bool Incomplete = false;
  // Auto-import: the names of the units not used yet that start as the word
  // typed so far, with the edit that adds the unit to `uses`. Without a word,
  // none (and the client asks again once there is one).
  if (Req.What == CompletionRequest::Scope && R.Completion.Answered) {
    std::string Prefix = llvm::StringRef(T).substr(WordBegin, Off - WordBegin).lower();
    if (Prefix.empty()) {
      Incomplete = true;
    } else {
      std::vector<std::string> Used = usedUnits(T);
      std::vector<json::Object> Imports;
      forEachUnit(Key, [&](const UnitInfo &U) {
        std::string Unit = llvm::StringRef(U.Name).lower();
        if (std::find(Used.begin(), Used.end(), Unit) != Used.end())
          return;
        std::optional<TextEdit> Ed;
        for (size_t K = 0; K < U.Names.size(); ++K) {
          std::string Low = llvm::StringRef(U.Names[K]).lower();
          if (!llvm::StringRef(Low).starts_with(Prefix) || !Labels.insert(Low).second)
            continue;
          if (!Ed && !(Ed = addToUses(T, WordBegin, U.Name)))
            return;
          SymKind SK = U.Kinds[K] == 'r'   ? SymKind::Routine
                       : U.Kinds[K] == 't' ? SymKind::Type
                       : U.Kinds[K] == 'e' ? SymKind::EnumMember
                       : U.Kinds[K] == 'v' ? SymKind::Var
                                           : SymKind::Const;
          Position EB = positionAt(T, Ed->Begin, Encoding), EE = positionAt(T, Ed->End, Encoding);
          json::Object Range{{"start", json::Object{{"line", EB.Line}, {"character", EB.Character}}},
                             {"end", json::Object{{"line", EE.Line}, {"character", EE.Character}}}};
          Imports.push_back(json::Object{
              {"label", U.Names[K]},
              {"kind", lspCompletionKind(SK)},
              {"detail", "uses " + U.Name},
              {"sortText", "~" + Low},
              {"additionalTextEdits",
               json::Array{json::Object{{"range", std::move(Range)}, {"newText", Ed->NewText}}}}});
        }
      });
      std::sort(Imports.begin(), Imports.end(), [](const json::Object &A, const json::Object &B) {
        return *A.getString("sortText") < *B.getString("sortText");
      });
      for (json::Object &O : Imports)
        Items.push_back(std::move(O));
    }
  }
  return json::Object{{"isIncomplete", Incomplete}, {"items", std::move(Items)}};
}

json::Value Server::signatureHelp(const json::Object &P) {
  const json::Object *TD = P.getObject("textDocument");
  const json::Object *Pos = P.getObject("position");
  if (!TD || !Pos)
    return nullptr;
  auto URI = TD->getString("uri");
  std::string Path;
  if (!URI || !uriToPath(*URI, Path))
    return nullptr;
  std::string Key = overlayKey(Path);
  auto D = Docs.find(Key);
  if (D == Docs.end())
    return nullptr;
  const std::string &T = D->second.Text;
  Position Ps;
  Ps.Line = static_cast<unsigned>(Pos->getInteger("line").value_or(0));
  Ps.Character = static_cast<unsigned>(Pos->getInteger("character").value_or(0));
  size_t Off = offsetAt(T, Ps, Encoding);
  if (inCommentOrString(T, Off))
    return nullptr;
  // the '(' of the call the cursor is in
  size_t Paren = std::string::npos;
  int Depth = 0;
  for (size_t I = Off; I > 0 && Off - I < 4000; --I) {
    char C = T[I - 1];
    if (C == ')')
      ++Depth;
    else if (C == '(') {
      if (Depth == 0) {
        Paren = I - 1;
        break;
      }
      --Depth;
    } else if (C == ';' && Depth == 0)
      break;
  }
  if (Paren == std::string::npos)
    return nullptr;
  // the name before it
  size_t CalleeEnd = Paren;
  while (CalleeEnd > 0 && (T[CalleeEnd - 1] == ' ' || T[CalleeEnd - 1] == '\t'))
    --CalleeEnd;
  if (CalleeEnd == 0 || !isWordChar(T[CalleeEnd - 1]))
    return nullptr;
  // the active parameter: the commas of this level before the cursor
  unsigned Active = 0;
  Depth = 0;
  bool Str = false;
  for (size_t I = Paren + 1; I < Off; ++I) {
    char C = T[I];
    if (C == '\'')
      Str = !Str;
    else if (!Str) {
      if (C == '(' || C == '[')
        ++Depth;
      else if (C == ')' || C == ']')
        --Depth;
      else if (C == ',' && Depth == 0)
        ++Active;
    }
  }
  // the text without the argument list (to its ')' or the end of the statement)
  size_t Cut = Paren + 1;
  Depth = 1;
  Str = false;
  for (; Cut < T.size(); ++Cut) {
    char C = T[Cut];
    if (C == '\'')
      Str = !Str;
    else if (!Str) {
      if (C == '(')
        ++Depth;
      else if (C == ')' && --Depth == 0) {
        ++Cut;
        break;
      } else if (C == ';')
        break;
    }
  }
  std::string Text = T.substr(0, Paren) + T.substr(Cut);
  CompletionRequest Req;
  Req.What = CompletionRequest::Signature;
  Req.File = Key;
  Req.Offset = static_cast<unsigned>(CalleeEnd);
  AnalysisResult R = query(Key, Text, Req);
  if (R.Completion.Signatures.empty())
    return nullptr;
  json::Array Sigs;
  for (const SignatureInfo &S : R.Completion.Signatures) {
    json::Array Params;
    for (auto &[B, E] : S.Params)
      Params.push_back(json::Object{{"label", json::Array{B, E}}});
    Sigs.push_back(json::Object{{"label", S.Label}, {"parameters", std::move(Params)}});
  }
  return json::Object{{"signatures", std::move(Sigs)}, {"activeSignature", 0}, {"activeParameter", Active}};
}

namespace {
int lspSymbolKind(SymKind K) {
  switch (K) {
  case SymKind::Program: return 2;
  case SymKind::Unit: return 3;
  case SymKind::Routine: return 12;
  case SymKind::Method: return 6;
  case SymKind::Constructor: return 9;
  case SymKind::Var: case SymKind::Param: return 13;
  case SymKind::Const: return 14;
  case SymKind::Type: return 26;
  case SymKind::Class: return 5;
  case SymKind::Record: return 23;
  case SymKind::Interface: return 11;
  case SymKind::Enum: return 10;
  case SymKind::EnumMember: return 22;
  case SymKind::Field: return 8;
  case SymKind::Property: return 7;
  case SymKind::Label: return 20;
  }
  return 13;
}
} // namespace

int lsp::lspSymbolKindOf(SymKind K) { return lspSymbolKind(K); }

json::Value Server::documentSymbols(const json::Object &P) {
  std::shared_ptr<SymbolIndex> Idx;
  unsigned File;
  size_t Off = 0;
  if (!queryTarget(P, Idx, File, Off, false))
    return json::Array();
  const std::vector<Symbol> &Syms = Idx->Symbols;
  auto rangeIn = [&](const SymbolIndex &X, unsigned F, unsigned B, unsigned E) -> json::Value {
    json::Value R = range(X, F, B, E);
    if (R.kind() != json::Value::Null)
      return R;
    Position PB = positionAt(X.Texts[F], B, Encoding), PE = positionAt(X.Texts[F], E, Encoding);
    return json::Object{{"start", json::Object{{"line", PB.Line}, {"character", PB.Character}}},
                        {"end", json::Object{{"line", PE.Line}, {"character", PE.Character}}}};
  };
  // the end of each, containing its members'
  std::vector<unsigned> End(Syms.size());
  for (size_t I = 0; I < Syms.size(); ++I)
    End[I] = Syms[I].End;
  for (size_t I = Syms.size(); I-- > 0;)
    for (int Q = Syms[I].Parent; Q >= 0 && Syms[Q].File == Syms[I].File; Q = Syms[Q].Parent)
      End[Q] = std::max(End[Q], End[I]);
  std::function<json::Value(size_t)> Node = [&](size_t I) -> json::Value {
    json::Array Kids;
    for (size_t C = 0; C < Syms.size(); ++C)
      if (Syms[C].InOutline && Syms[C].Parent == static_cast<int>(I) && Syms[C].File == File)
        Kids.push_back(Node(C));
    // (a symbol the edit changed is shown where it was: the outline is of
    // the last good text)
    json::Object O{{"name", Syms[I].Name},
                   {"kind", lspSymbolKind(Syms[I].Kind)},
                   {"range", rangeIn(*Idx, File, Syms[I].Begin, End[I])},
                   {"selectionRange", rangeIn(*Idx, File, Syms[I].NameBegin, Syms[I].NameEnd)}};
    if (!Kids.empty())
      O["children"] = std::move(Kids);
    return O;
  };
  json::Array Top;
  for (size_t I = 0; I < Syms.size(); ++I)
    if (Syms[I].InOutline && Syms[I].File == File &&
        (Syms[I].Parent < 0 || Syms[Syms[I].Parent].File != File || !Syms[Syms[I].Parent].InOutline))
      Top.push_back(Node(I));
  return Top;
}

int Server::run(std::FILE *In, std::FILE *OutStream) {
  Out = OutStream;
  // (shared: after "exit" the reader may still be blocked in a read)
  auto BoxPtr = std::make_shared<Inbox>();
  Inbox &Box = *BoxPtr;
  std::thread Reader([BoxPtr, In] {
    Inbox &Box = *BoxPtr;
    std::string Body;
    while (readMessage(In, Body)) {
      std::lock_guard<std::mutex> L(Box.M);
      Box.Q.push_back(std::move(Body));
      Box.CV.notify_one();
    }
    std::lock_guard<std::mutex> L(Box.M);
    Box.Closed = true;
    Box.CV.notify_one();
  });
  int ExitCode = 1;
  bool Running = true;
  while (Running) {
    std::string Body;
    bool Have = false, Closed = false;
    {
      std::unique_lock<std::mutex> L(Box.M);
      auto Ready = [&] { return !Box.Q.empty() || Box.Closed; };
      if (Dirty && Initialized)
        // quiet for the debounce time: analyse
        Box.CV.wait_for(L, std::chrono::milliseconds(Opts.DebounceMs), Ready);
      else
        Box.CV.wait(L, Ready);
      if (!Box.Q.empty()) {
        Body = std::move(Box.Q.front());
        Box.Q.pop_front();
        Have = true;
      } else
        Closed = Box.Closed;
    }
    if (Have) {
      if (auto V = json::parse(Body))
        Running = handle(*V, ExitCode);
      else
        llvm::consumeError(V.takeError());
      continue;
    }
    if (Dirty && Initialized && !ShutdownRequested)
      analyseAll();
    else if (Closed)
      Running = false;
  }
  if (Running == false && !Box.Closed) {
    // "exit": the reader may be blocked on input; it ends with the process
    Reader.detach();
  } else
    Reader.join();
  return ExitCode;
}
