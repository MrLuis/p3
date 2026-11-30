// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- LatePasses.h - the optimizer both compilers share --------*- C++ -*-===//
#ifndef P3_CODEGEN_LATEPASSES_H
#define P3_CODEGEN_LATEPASSES_H

#include "llvm-c/TargetMachine.h"
#include "llvm-c/Types.h"

#include <string>

namespace llvm {
class Module;
class TargetMachine;
} // namespace llvm

namespace p3 {

/// Runs LLVM's pipeline for OptLevel and SizeLevel (1: -Os, 2: -Oz) on M,
/// with profile instrumentation (ProfileGen) or data (ProfileUse) if given.
/// At -O2 and -O3 without either, then p3's own passes, and the pipeline
/// again after each one that changes M.
void optimizeModule(llvm::Module &M, llvm::TargetMachine &TM, unsigned OptLevel,
                    unsigned SizeLevel = 0,
                    const std::string &ProfileGen = std::string(),
                    const std::string &ProfileUse = std::string());

} // namespace p3

/// optimizeModule for the self-hosted compiler (selfhost/pcllvm.pas), which
/// has no profile options.
extern "C" void p3_optimize_module(LLVMModuleRef M, LLVMTargetMachineRef TM,
                                   unsigned OptLevel, unsigned SizeLevel);

#endif // P3_CODEGEN_LATEPASSES_H
