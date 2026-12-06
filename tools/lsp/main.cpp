// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- main.cpp - p3-lsp, the p3 language server ------------------*- C++ -*-===//
//
// p3-lsp [--debounce-ms=N] [--default-mode=iso|tp|objfpc]
//
// Speaks the Language Server Protocol on standard input and output.
//
//===----------------------------------------------------------------------===//
#include "p3/LSP/Server.h"

#include "llvm/ADT/StringRef.h"
#include "llvm/Support/InitLLVM.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

int main(int argc, char **argv) {
  llvm::InitLLVM X(argc, argv);
  p3::lsp::ServerOptions Opts;
  for (int I = 1; I < argc; ++I) {
    llvm::StringRef A = argv[I];
    if (A.consume_front("--debounce-ms=")) {
      Opts.DebounceMs = static_cast<unsigned>(std::strtoul(A.str().c_str(), nullptr, 10));
    } else if (A.consume_front("--default-mode=")) {
      if (A != "iso" && A != "tp" && A != "objfpc") {
        std::fprintf(stderr, "p3-lsp: unknown mode '%s'\n", A.str().c_str());
        return 2;
      }
      Opts.DefaultMode = A.str();
    } else if (A == "--help" || A == "-h") {
      std::puts("usage: p3-lsp [--debounce-ms=N] [--default-mode=iso|tp|objfpc]\n"
                "The p3 language server, on standard input and output.");
      return 0;
    } else if (A == "--stdio") {
      // (the editors' habit: stdio is the only transport)
    } else {
      std::fprintf(stderr, "p3-lsp: unknown option '%s'\n", argv[I]);
      return 2;
    }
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
