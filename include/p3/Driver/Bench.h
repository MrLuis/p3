// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Bench.h - p3 bench, the benchmark runner -------------------*- C++ -*-===//
//
// `p3 bench [--list] [--filter=TEXT] [--json] [--time=SECONDS] [--count=N]
// [-O level] [-I dir]... <file|dir>...` times the benchmarks of the units in
// the files. A benchmark is a procedure without parameters, in the interface
// of a unit, marked [Bench]; one call is one operation. As p3 test does, p3
// writes a runner program for each unit and runs it; the benchmarking unit
// (rtl/benchmarking.pas) measures. The runner is built with the settings of
// the project file, at -O2 unless -O says otherwise. The self-hosted compiler
// does the same (selfhost/pcbench.pas).
//
//===----------------------------------------------------------------------===//
#ifndef P3_DRIVER_BENCH_H
#define P3_DRIVER_BENCH_H

#include "llvm/ADT/ArrayRef.h"

namespace p3 {

/// Runs `p3 bench` with the arguments after the word "bench". Returns the exit
/// status (0; 1 after an error or if a benchmark failed).
int runBench(llvm::ArrayRef<const char *> Args);

} // namespace p3

#endif // P3_DRIVER_BENCH_H
