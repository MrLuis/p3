// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Analysis.h - Checks a file the way `p3 --check` does -------*- C++ -*-===//
//
// The language server's analysis is the compiler's own: a Driver run with
// Action::Check (parse, units, Sema) over the editor's unsaved text, giving
// its diagnostics as data. Nothing from the workspace runs: no generators and
// no compiletime functions (CompilerOptions::AnalysisOnly).
//
//===----------------------------------------------------------------------===//
#ifndef P3_LSP_ANALYSIS_H
#define P3_LSP_ANALYSIS_H

#include "p3/Basic/Diagnostics.h"
#include "p3/LSP/Complete.h"
#include "p3/Driver/Driver.h"
#include "p3/LSP/Index.h"
#include "p3/LSP/Positions.h"

#include "llvm/ADT/StringMap.h"

#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace p3::lsp {

/// The unsaved text of open files, by absolute path.
using Overlay = llvm::StringMap<std::string>;

struct FileDiagnostic {
  std::string Path; ///< the file the diagnostic is in
  Severity Sev = Severity::Error;
  Position Begin, End;
  std::string Message;
};

struct AnalysisResult {
  std::vector<FileDiagnostic> Diagnostics;
  bool Crashed = false; ///< the analysis crashed; Diagnostics are not trusted
  /// The declarations and their uses; null if the file does not parse (Sema
  /// did not run), when the caller keeps the last one it had.
  std::shared_ptr<SymbolIndex> Index;
  CompletionResult Completion; ///< if Opts.Request was set
  /// What the analysis read: files (the contents' hash; 0: not there) and
  /// directories searched (the hash of the sources' names). Empty if it
  /// cannot be told from these when the analysis would differ.
  std::vector<std::pair<std::string, uint64_t>> Files, Dirs;
};

struct AnalysisOptions {
  std::string File;                         ///< the root: a program or a unit
  std::string DefaultMode = "objfpc";       ///< when no p3.json says
  std::vector<std::string> IncludeDirs;     ///< -I, for tools without a p3.json
  PosEncoding Encoding = PosEncoding::UTF16;
  /// A completion or signature help query, answered while the tree is alive.
  const CompletionRequest *Request = nullptr;
};

/// Analyses Opts.File with Text standing in for the files in it.
AnalysisResult analyze(const AnalysisOptions &Opts, const Overlay &Text);

/// A file as the driver read it has code spliced in (what a generator wrote);
/// the editor shows it as written: offsets in the spliced text -> in the text
/// without the spliced code, and that text itself. Offsets in the spliced code
/// are the start of it.
size_t splicedToOriginal(llvm::ArrayRef<SpliceRange> Spliced, size_t Offset);
std::string withoutSplices(llvm::StringRef Text, llvm::ArrayRef<SpliceRange> Spliced);

/// The absolute, normalised form of a path (the key of an Overlay).
std::string overlayKey(llvm::StringRef Path);

} // namespace p3::lsp

#endif // P3_LSP_ANALYSIS_H
