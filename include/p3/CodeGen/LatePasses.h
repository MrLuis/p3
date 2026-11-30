// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- LatePasses.h - p3's own passes, after LLVM's pipeline ----*- C++ -*-===//
#ifndef P3_CODEGEN_LATEPASSES_H
#define P3_CODEGEN_LATEPASSES_H

#include "llvm-c/TargetMachine.h"
#include "llvm-c/Types.h"

namespace llvm {
class Module;
class TargetMachine;
} // namespace llvm

namespace p3 {

/// Runs p3's passes on M, which LLVM's -O2 or -O3 pipeline (OptLevel) has
/// optimized, and that pipeline again after each pass that changes M. Not for
/// -Os, -Oz or builds with profile instrumentation or data.
void runLatePasses(llvm::Module &M, llvm::TargetMachine &TM, unsigned OptLevel);

} // namespace p3

/// runLatePasses for the self-hosted compiler (selfhost/pcllvm.pas).
extern "C" void p3_run_late_passes(LLVMModuleRef M, LLVMTargetMachineRef TM,
                                   unsigned OptLevel);

#endif // P3_CODEGEN_LATEPASSES_H
