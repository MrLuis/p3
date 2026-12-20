// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Test.h - p3 test, the unit test runner ---------------------*- C++ -*-===//
//
// `p3 test [--list] [--filter=TEXT] [--json] [-I dir]... <file|dir>...` runs
// the tests of the units in the files (a directory: its .pas, .pp, .p, .lpr
// and .dpr files, without the hidden directories). A test is a procedure
// without parameters, in the interface of a unit, marked [Test]; it fails by
// calling Fail or a Check routine of the testing unit (rtl/testing.pas), or
// by raising an exception. For each unit that has tests, p3 writes a small
// runner program in memory (one per unit, as a unit's names cannot clash
// with another's), compiles it with the settings of the project file, and
// runs it. --list only lists the tests; --json writes one JSON object (with
// the file and line of each test, for editors). The self-hosted compiler
// does the same (selfhost/pctest.pas).
//
//===----------------------------------------------------------------------===//
#ifndef P3_DRIVER_TEST_H
#define P3_DRIVER_TEST_H

#include "p3/Driver/CompilerOptions.h"

#include "llvm/ADT/ArrayRef.h"

namespace p3 {

/// Runs `p3 test` with the arguments after the word "test". Returns the exit
/// status (0; 1 after an error or if a test failed).
int runTest(llvm::ArrayRef<const char *> Args);

/// --list-tests and --list-benches: checks the unit in Opts.InputFile (running
/// nothing from the workspace) and writes its procedures marked [Attr],
/// "unit<TAB>procedure<TAB>line" each.
int runListTests(CompilerOptions Opts, llvm::StringRef Attr);

} // namespace p3

#endif // P3_DRIVER_TEST_H
