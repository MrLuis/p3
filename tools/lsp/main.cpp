// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- main.cpp - p3-lsp, the p3 language server ------------------*- C++ -*-===//
//
// p3-lsp [--debounce-ms=N] [--default-mode=iso|tp|objfpc|delphi]
//
// Speaks the Language Server Protocol on standard input and output.
//
//===----------------------------------------------------------------------===//
#include "p3/LSP/Analysis.h"
#include "p3/LSP/Server.h"

#include "llvm/ADT/StringRef.h"
#include "llvm/Support/InitLLVM.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/raw_ostream.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

int main(int argc, char **argv) {
  llvm::InitLLVM X(argc, argv);
  p3::lsp::ServerOptions Opts;
  std::string DumpFile, TruncFile;
  unsigned TruncStep = 1;
  std::vector<std::string> IncludeDirs;
  for (int I = 1; I < argc; ++I) {
    llvm::StringRef A = argv[I];
    if (A == "-I" && I + 1 < argc) {
      IncludeDirs.push_back(argv[++I]); // (with --dump-index)
      continue;
    }
    if (A == "--dump-index" && I + 1 < argc) {
      DumpFile = argv[++I]; // (for tests: the index of a file, as text)
      continue;
    }
    if (A == "--truncation-check" && I + 1 < argc) {
      TruncFile = argv[++I]; // (for tests: analyse every prefix of a file)
      continue;
    }
    if (A.consume_front("--truncation-step=")) {
      TruncStep = std::max(1u, static_cast<unsigned>(std::strtoul(A.str().c_str(), nullptr, 10)));
      continue;
    }
    if (A.consume_front("--debounce-ms=")) {
      Opts.DebounceMs = static_cast<unsigned>(std::strtoul(A.str().c_str(), nullptr, 10));
    } else if (A.consume_front("--default-mode=")) {
      if (A != "iso" && A != "tp" && A != "objfpc" && A != "delphi") {
        std::fprintf(stderr, "p3-lsp: unknown mode '%s'\n", A.str().c_str());
        return 2;
      }
      Opts.DefaultMode = A.str();
    } else if (A == "--help" || A == "-h") {
      std::puts("usage: p3-lsp [--debounce-ms=N] [--default-mode=iso|tp|objfpc|delphi]\n"
                "The p3 language server, on standard input and output.");
      return 0;
    } else if (A == "--stdio") {
      // (the editors' habit: stdio is the only transport)
    } else {
      std::fprintf(stderr, "p3-lsp: unknown option '%s'\n", argv[I]);
      return 2;
    }
  }
  if (!TruncFile.empty()) {
    // Cuts the file at every TruncStep-th byte, as typing would, and analyses
    // each prefix (the file itself comes from the overlay). Exit status 1 if
    // any analysis crashed.
    auto Buf = llvm::MemoryBuffer::getFile(TruncFile);
    if (!Buf) {
      std::fprintf(stderr, "p3-lsp: cannot read '%s'\n", TruncFile.c_str());
      return 2;
    }
    std::string Text = (*Buf)->getBuffer().str();
    p3::lsp::AnalysisOptions AO;
    AO.File = p3::lsp::overlayKey(TruncFile);
    AO.DefaultMode = Opts.DefaultMode;
    AO.IncludeDirs = IncludeDirs;
    unsigned Crashes = 0, Indexed = 0, Runs = 0;
    for (size_t N = 0; N <= Text.size(); N += TruncStep) {
      p3::lsp::Overlay O;
      O[AO.File] = Text.substr(0, N);
      p3::lsp::AnalysisResult R = p3::lsp::analyze(AO, O);
      ++Runs;
      Indexed += R.Index != nullptr;
      if (R.Crashed) {
        ++Crashes;
        if (Crashes <= 5)
          std::fprintf(stderr, "%s: crash at byte %zu\n", TruncFile.c_str(), N);
      }
    }
    std::printf("%s: %u prefixes, %u with an index, %u crashes\n",
                TruncFile.c_str(), Runs, Indexed, Crashes);
    return Crashes ? 1 : 0;
  }
  if (!DumpFile.empty()) {
    p3::lsp::AnalysisOptions AO;
    AO.File = p3::lsp::overlayKey(DumpFile);
    AO.DefaultMode = Opts.DefaultMode;
    AO.IncludeDirs = IncludeDirs;
    p3::lsp::AnalysisResult R = p3::lsp::analyze(AO, {});
    if (!R.Index) {
      for (const p3::lsp::FileDiagnostic &D : R.Diagnostics)
        std::fprintf(stderr, "%s:%u:%u: %s\n", D.Path.c_str(), D.Begin.Line + 1,
                     D.Begin.Character + 1, D.Message.c_str());
      std::fprintf(stderr, "p3-lsp: no index (the file does not parse)\n");
      return 1;
    }
    p3::lsp::dumpIndex(*R.Index, llvm::outs());
    return 0;
  }
#ifdef _WIN32
  _setmode(_fileno(stdin), _O_BINARY);
  _setmode(_fileno(stdout), _O_BINARY);
#endif
  int Code = p3::lsp::Server(Opts).run(stdin, stdout);
  // (the reader thread may still be blocked on the input: leave without
  // waiting for it, and without destroying what it uses)
  std::fflush(stdout);
  std::_Exit(Code);
}
