// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/LSP/Server.h"

#include "p3/LSP/Transport.h"

#include "llvm/Support/Path.h"

#include <chrono>
#include <condition_variable>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>

using namespace p3;
using namespace p3::lsp;
namespace json = llvm::json;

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
  if (const json::Object *IO = Params.getObject("initializationOptions"))
    if (auto M = IO->getString("defaultMode"))
      Opts.DefaultMode = M->str();
  return json::Object{
      {"capabilities",
       json::Object{
           {"positionEncoding", Chosen},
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
  std::vector<std::string> Roots;
  for (auto &KV : Docs) {
    llvm::StringRef Ext = llvm::sys::path::extension(KV.second.Path);
    if (Ext.equals_insensitive(".pas") || Ext.equals_insensitive(".pp"))
      Roots.push_back(KV.first().str());
  }
  std::sort(Roots.begin(), Roots.end());
  for (const std::string &Root : Roots) {
    AnalysisOptions AO;
    AO.File = Root;
    AO.DefaultMode = Opts.DefaultMode;
    AO.Encoding = Encoding;
    AnalysisResult R = analyze(AO, Text);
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
