// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Runner.h - what p3 test and p3 bench share ---------------*- C++ -*-===//
//
// Both commands find the procedures of units marked with an attribute, write a
// runner program for each unit (in memory, next to it), build it with the
// settings of the project file and run it.
//
//===----------------------------------------------------------------------===//
#ifndef P3_DRIVER_RUNNER_H
#define P3_DRIVER_RUNNER_H

#include "p3/Driver/CompilerOptions.h"
#include "p3/Driver/Driver.h"

#include <string>
#include <vector>

namespace p3::runner {

/// A marked procedure: the unit's and its own name as written, and where.
struct Marked {
  std::string Unit, Name, File;
  unsigned Line = 0;
  /// [Bench(n, ...)]: the size this one is run with; "?" for an argument that
  /// is not an integer literal.
  std::string Arg;
  std::string Status; ///< "ok", "fail" or "" (not run)
  std::string Message;
};

/// The source files named by Inputs: a file itself, a directory's below it.
bool expandInputs(const std::vector<std::string> &Inputs,
                  std::vector<std::string> &Files);

/// The options a runner and the discovery start from.
CompilerOptions baseOptions(const std::vector<std::string> &IncludeDirs);

/// The procedures marked [Attr], without parameters, in the interface of the
/// unit that V is, in the order declared. For "bench", also those with one
/// parameter and sizes, [Bench(10, 1000)]: once for each size.
void collectMarked(const AnalysisView &V, const std::string &File,
                   llvm::StringRef Attr, std::vector<Marked> &Out);

/// The same for the unit in File. False after a compile error (reported).
/// Programs, and units without any, give none.
bool findMarked(const std::string &File,
                const std::vector<std::string> &IncludeDirs,
                llvm::StringRef Attr, std::vector<Marked> &Out);

/// Builds Source, as the program Name.pas next to the unit File, with Opts,
/// and runs it once with each of Launches: what it wrote, all launches
/// together, and the last exit status that was not 0. False if it could not
/// be built.
bool buildAndRun(const std::string &File, llvm::StringRef Name,
                 const std::string &Source, CompilerOptions Opts,
                 const std::vector<std::vector<std::string>> &Launches,
                 std::string &Output,
                 int &Status);

} // namespace p3::runner

#endif // P3_DRIVER_RUNNER_H
