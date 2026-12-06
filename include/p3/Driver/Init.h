// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Init.h - p3 init, the project scaffolder -------------------*- C++ -*-===//
//
// `p3 init [<name>] [--mode=iso|tp|objfpc]` writes a new project: p3.json
// (with dev and release tasks), src/<name>.pas, src/lib/ and .gitignore.
// With a name it is made in the directory <name>; without one (or with
// ".") in the current directory, named after it. Nothing is overwritten:
// it stops if any of the files exists. The self-hosted compiler does the
// same (selfhost/pcinit.pas), with the same files.
//
//===----------------------------------------------------------------------===//
#ifndef P3_DRIVER_INIT_H
#define P3_DRIVER_INIT_H

#include "llvm/ADT/ArrayRef.h"

namespace p3 {

/// Runs `p3 init` with the arguments after the word "init". Returns the
/// exit status (0, or 1 after reporting an error).
int runInit(llvm::ArrayRef<const char *> Args);

} // namespace p3

#endif // P3_DRIVER_INIT_H
