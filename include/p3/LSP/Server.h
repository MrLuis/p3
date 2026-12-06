// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Server.h - The p3 language server --------------------------*- C++ -*-===//
//
// JSON-RPC over a pair of C streams. One thread reads messages; the main
// thread handles them and, once the input has been quiet for the debounce
// time, analyses the open files and publishes their diagnostics. See
// localdocs/lsp-plan.md.
//
//===----------------------------------------------------------------------===//
#ifndef P3_LSP_SERVER_H
#define P3_LSP_SERVER_H

#include "p3/LSP/Analysis.h"

#include "llvm/Support/JSON.h"

#include <cstdio>
#include <set>
#include <string>

namespace p3::lsp {

namespace json = llvm::json;

struct ServerOptions {
  unsigned DebounceMs = 150;
  std::string DefaultMode = "objfpc"; ///< for files outside a p3.json project
};

class Server {
  ServerOptions Opts;
  std::FILE *Out = nullptr;

  bool Initialized = false, ShutdownRequested = false;
  PosEncoding Encoding = PosEncoding::UTF16;

  struct Document {
    std::string Path, Text;
    int Version = 0;
  };
  llvm::StringMap<Document> Docs; ///< by overlay key
  bool Dirty = false;
  llvm::StringMap<std::string> LastPublished; ///< by path: the last message
  /// The files diagnostics were published for, by the root they came from.
  llvm::StringMap<std::set<std::string>> PublishedBy;

  void send(const llvm::json::Value &V);
  void reply(const llvm::json::Value &ID, llvm::json::Value Result);
  void replyError(const llvm::json::Value &ID, int Code, llvm::StringRef Msg);
  void notify(llvm::StringRef Method, llvm::json::Value Params);

  /// Returns false at "exit".
  bool handle(const llvm::json::Value &Msg, int &ExitCode);
  llvm::json::Value initializeResult(const llvm::json::Object &Params);
  void didOpen(const llvm::json::Object &P);
  void didChange(const llvm::json::Object &P);
  void didClose(const llvm::json::Object &P);

  /// The index of the last good analysis of each open root.
  llvm::StringMap<std::shared_ptr<SymbolIndex>> Indexes;
  /// The index holding File (a root's own first), and File's number in it.
  std::shared_ptr<SymbolIndex> indexFor(const std::string &File, unsigned &FileNo);
  /// textDocument/{definition,hover,documentSymbol}
  json::Value definition(const llvm::json::Object &P);
  json::Value hover(const llvm::json::Object &P);
  json::Value completion(const llvm::json::Object &P);
  json::Value signatureHelp(const llvm::json::Object &P);
  /// Analyses the document with Text in its place, to answer Request.
  AnalysisResult query(const std::string &Key, const std::string &Text,
                       const CompletionRequest &Request);
  json::Value documentSymbols(const llvm::json::Object &P);
  bool queryTarget(const llvm::json::Object &P, std::shared_ptr<SymbolIndex> &Idx,
                   unsigned &File, size_t &Offset, bool NeedPosition);
  /// The index is of the text as last analysed; the document may have been
  /// edited since (and not parse). Offsets map between the two by what the
  /// edit left alone: the lines the two texts have in common (a diff).
  struct EditMap {
    bool Same = true;
    std::vector<int> OldToNew, NewToOld; ///< the lines left alone, else -1
    std::vector<size_t> OldStart, NewStart; ///< where each line starts
    bool toOld(size_t N, size_t &O) const;
    bool toNew(size_t N, size_t &O) const;
  };
  EditMap editMap(const SymbolIndex &Idx, unsigned File);
  /// A range of the indexed text as one of the current text: null if the
  /// edit changed it.
  json::Value range(const SymbolIndex &Idx, unsigned File, unsigned Begin, unsigned End);

  void analyseAll();
  void publish(const std::string &Path, const std::vector<FileDiagnostic> &D,
               std::optional<int> Version);

public:
  explicit Server(ServerOptions O) : Opts(std::move(O)) {}
  /// Serves until "exit" or the end of the input; returns the exit code (0
  /// after a shutdown request, else 1).
  int run(std::FILE *In, std::FILE *Out);
};

} // namespace p3::lsp

#endif // P3_LSP_SERVER_H
