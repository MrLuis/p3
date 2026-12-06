// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Format.h - p3 fmt, the source formatter --------------------*- C++ -*-===//
//
// `p3 fmt [--check] [--stdout] [--indent=N] <file|dir|->...` reindents and
// respaces Pascal source, keeping its line breaks, comments and compiler
// directives ({$...} lines keep their indentation; asm blocks are left as
// written). It scans the text by itself (no conditional compilation, no
// includes), so it formats every branch of an {$IFDEF}. Before a file is
// written the formatter checks that its tokens and comments are those of
// the input; if not it leaves the file alone and says so. Formatting a
// formatted file changes nothing. The self-hosted compiler does the same
// (selfhost/pcfmt.pas).
//
//===----------------------------------------------------------------------===//
#ifndef P3_DRIVER_FORMAT_H
#define P3_DRIVER_FORMAT_H

#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/StringRef.h"

#include <string>

namespace p3 {

struct FormatOptions {
  unsigned Indent = 2; ///< spaces per level
};

/// The formatted text of Src. Returns false (Out untouched, Err set) if the
/// result would not have the tokens of the input.
bool formatSource(llvm::StringRef Src, const FormatOptions &Opts,
                  std::string &Out, std::string &Err);

/// Runs `p3 fmt` with the arguments after the word "fmt". Returns the exit
/// status (0; 1 after an error, or with --check if a file would change).
int runFormat(llvm::ArrayRef<const char *> Args);

} // namespace p3

#endif // P3_DRIVER_FORMAT_H
