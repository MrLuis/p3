// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Profile.h - p3 profile -----------------------------------*- C++ -*-===//
//
// p3 profile [--profiler=samply|perf] [--save=FILE] [options] [file]
// [-- args]: builds the program for profiling and runs it under a sampling
// profiler. The build is p3 itself, with the hidden --profile-build=<file>
// (Driver.cpp), which writes the program's path to the file.
//
//===----------------------------------------------------------------------===//

#ifndef P3_DRIVER_PROFILE_H
#define P3_DRIVER_PROFILE_H

#include "llvm/ADT/ArrayRef.h"

#include <string>

namespace p3 {

/// Leading: the options before the word "profile"; Args: what follows it.
/// Self: this compiler's executable. Returns the exit status.
int runProfile(const std::string &Self, llvm::ArrayRef<const char *> Leading,
               llvm::ArrayRef<const char *> Args);

} // namespace p3

#endif
