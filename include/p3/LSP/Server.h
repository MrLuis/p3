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
#include "p3/LSP/Refactor.h"

#include "llvm/Support/JSON.h"

#include <cstdio>
#include <map>
#include <set>
#include <string>
#include <vector>

namespace p3::lsp {

namespace json = llvm::json;

struct ServerOptions {
  unsigned DebounceMs = 150;
  std::string DefaultMode = "objfpc"; ///< for files outside a p3.json project
};

/// The LSP SymbolKind number of a symbol.
int lspSymbolKindOf(SymKind K);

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
  /// By root: its last analysis, which stands while what it read (Files,
  /// Dirs) is unchanged.
  llvm::StringMap<AnalysisResult> Analysed;
  bool unchanged(const AnalysisResult &R);
  /// The analysis of Root over the open files' Text: the last one, or a new
  /// one.
  AnalysisResult analyseRoot(const std::string &Root, const Overlay &Text);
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

  // --- workspace: references, highlights, rename, workspace symbols (Navigate.cpp)
  /// The directories of the workspace folders the client has open.
  std::vector<std::string> WorkspaceFolders;
  /// Set by a handler that fails: the message the client shows.
  std::string RequestError;
  /// The main program of the project (p3.json) above File, or "".
  std::string projectMain(const std::string &File);
  /// The open programs and units, and the projects' main programs not open:
  /// the roots whose indexes together hold the workspace's names.
  void collectRoots(std::vector<std::string> &Open, std::vector<std::string> &Project);
  /// A place a symbol is declared or used, in an index's text.
  struct Occurrence {
    std::shared_ptr<SymbolIndex> Idx;
    unsigned File = 0, Begin = 0, End = 0;
    bool Def = false;
  };
  /// The symbol at a request's position, and every place it appears (with
  /// the methods it overrides and those overriding it).
  struct Target {
    std::shared_ptr<SymbolIndex> Idx;
    unsigned File = 0, Sym = 0;
    size_t Offset = 0;
    std::vector<Occurrence> Occs;
  };
  bool findTarget(const llvm::json::Object &P, Target &T);
  std::vector<std::shared_ptr<SymbolIndex>> allIndexes();
  /// Why T cannot be renamed to NewName, or "" if it can (the edits made).
  /// A unit is renamed with its file, given UnitPath: its new path (if
  /// empty, set to the unit's directory, NewName and its extension).
  std::string renameProblem(const Target &T, const std::string &NewName,
                            std::map<std::string, std::string> &NewTexts, std::string *UnitPath = nullptr);
  /// Why the project would have errors it does not have with the new texts
  /// (What would do it), or "" (errors whose message starts with one of
  /// Ignored do not count).
  std::string newErrorProblem(const std::map<std::string, std::string> &NewTexts,
                              const std::set<std::string> &Ignored, llvm::StringRef What);
  /// Change signature: a change of a routine's parameters.
  struct SignatureChange {
    std::string Title, Name;
    Target Routine;
    std::vector<Param> Old, New;
    std::vector<int> From; ///< for each of New, its index in Old or -1
    std::set<std::string> Placeholders; ///< errors that do not count
  };
  /// The changes offered at Offset of the document (a heading's parameter or name).
  std::vector<SignatureChange> signatureChanges(const std::string &URI, size_t Offset);
  /// The edits (by file) and new texts of a change, or why it cannot be made.
  std::string signatureEdits(const SignatureChange &C, std::map<std::string, std::vector<TextEdit>> &Edits,
                             std::map<std::string, std::string> &NewTexts);
  json::Value resolveCodeAction(const llvm::json::Object &A);
  /// Extract procedure ("procedure") or variable ("variable") from
  /// [Begin, End), inline the variable at Begin ("inline"): the action with
  /// its edit, or a RequestError.
  json::Value resolveExtraction(const llvm::json::Object &A, const std::string &URI, size_t Begin,
                                size_t End, const std::string &Op);
  /// Inline variable: the variable at Offset of the document.
  std::optional<Extraction> inlineAt(const std::string &URI, size_t Offset, std::string &Why);
  /// Remove with: the with statement whose header holds Offset.
  std::optional<Extraction> withAt(const std::string &URI, size_t Offset, std::string &Why);
  /// Encapsulate field, the field at Offset of the document: the edits of
  /// each file, its new text, and (Texts) the texts the edits are to; or
  /// why not.
  std::string encapsulationEdits(const std::string &URI, size_t Offset,
                                 std::map<std::string, std::vector<TextEdit>> &Edits,
                                 std::map<std::string, std::string> &NewTexts,
                                 std::map<std::string, std::string> &Texts);
  json::Value resolveEncapsulation(const llvm::json::Object &A, const std::string &URI, size_t Offset);
  /// Make the routine at Offset public or private (Op), or move it to Unit
  /// ("move"): the edits of each file, the new texts, the texts the edits
  /// are to; or why not. UnitName: the other unit's name as written.
  std::string routineEdits(const std::string &URI, size_t Offset, const std::string &Op, const std::string &Unit,
                           std::map<std::string, std::vector<TextEdit>> &Edits,
                           std::map<std::string, std::string> &NewTexts, std::map<std::string, std::string> &Texts,
                           std::string *UnitName = nullptr);
  json::Value resolveRoutine(const llvm::json::Object &A, const std::string &URI, size_t Offset,
                             const std::string &Op, const std::string &Unit);
  /// The code action A with the edits (to Texts) as its edit.
  json::Value withEdits(const llvm::json::Object &A, const std::map<std::string, std::vector<TextEdit>> &Edits,
                        std::map<std::string, std::string> &Texts);
  bool ResolveEdits = false; ///< the client resolves a code action's edit
  bool RenameFiles = false;  ///< the client applies a RenameFile operation
  json::Value references(const llvm::json::Object &P);
  json::Value documentHighlight(const llvm::json::Object &P);
  json::Value prepareRename(const llvm::json::Object &P);
  json::Value rename(const llvm::json::Object &P);
  /// workspace/willRenameFiles: a unit's file renamed, the unit too.
  json::Value willRenameFiles(const llvm::json::Object &P);
  /// The edits renaming T, by URI.
  std::map<std::string, json::Array> renameEdits(const Target &T, const std::string &NewName);
  json::Value workspaceSymbols(const llvm::json::Object &P);

  // --- folding and colour (Features.cpp)
  json::Value foldingRanges(const llvm::json::Object &P);
  json::Value semanticTokens(const llvm::json::Object &P);
  json::Value inlayHints(const llvm::json::Object &P);
  json::Value codeActions(const llvm::json::Object &P);
  /// What a unit's interface declares, read again when its text changes.
  struct UnitInfo {
    std::string Name;               ///< as written in its heading
    std::vector<std::string> Names; ///< as written
    std::string Kinds;              ///< UnitInterface::Kinds
    std::string Path;               ///< as overlayKey gives it
    /// Not to be removed from `uses` though nothing of it is used: it has an
    /// initialization section, or an include file (names the scan misses).
    bool Keep = false;
    std::set<std::string> Lower;    ///< the same, in lower case
    uint64_t Stamp = 0;
  };
  llvm::StringMap<UnitInfo> UnitCache; ///< by path
  /// Calls Fn for each unit File's analysis can name in `uses` (the
  /// directories it searched, the first of a name only), not File itself.
  /// The texts of the units File (its text) uses, and of those they use, and
  /// so on (at most 64), in the order their uses clauses name them.
  std::vector<std::string> usedUnitTexts(const std::string &File, llvm::StringRef Text);
  void forEachUnit(const std::string &File, llvm::function_ref<void(const UnitInfo &)> Fn);
  static json::Value semanticTokensLegend();

  void analyseAll();
  void analyseProjects();
  bool ProjectsStale = true;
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
