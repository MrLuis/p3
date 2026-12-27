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
class raw_ostream;
} // namespace llvm

namespace p3 {

/// Runs LLVM's pipeline for OptLevel and SizeLevel (1: -Os, 2: -Oz) on M,
/// with profile instrumentation (ProfileGen) or data (ProfileUse) if given.
/// At -O2 and -O3 without either, then p3's own passes, and the pipeline
/// again after each one that changes M; last, unless MergeChecks is false
/// (-fno-check-elision), mergeIndexChecks.
void optimizeModule(llvm::Module &M, llvm::TargetMachine &TM, unsigned OptLevel,
                    unsigned SizeLevel = 0,
                    const std::string &ProfileGen = std::string(),
                    const std::string &ProfileUse = std::string(),
                    bool MergeChecks = true);

/// Checks of neighbouring indexes (a[i], a[i + 1], ...) that follow each other
/// in a loop become one, before a copy of the code without them; the code with
/// them stays for when one would fail (MergeChecks.cpp). Run on optimized code.
void mergeIndexChecks(llvm::Module &M, llvm::TargetMachine &TM);

/// The builtins whose instruction depends on the processor the code is for
/// (and on the features of the routine that uses them), which the code
/// generators write as calls of p3.* functions: VectorLookup16 becomes
/// pshufb where the routine has SSSE3, tbl on AArch64, and a portable
/// expansion elsewhere. Run before the optimizer, for code that is not
/// written as LLVM IR text. True if it changed M.
bool lowerTargetBuiltins(llvm::Module &M, llvm::TargetMachine &TM);

/// -fno-omit-frame-pointer: every definition of M keeps its frame pointer.
/// Run after the optimizer, so that the runtime's routines linked in do too.
void keepFramePointers(llvm::Module &M);

/// Before U, a unit's IR, is linked into M: a symbol that one of them has
/// as dso_local, because asm names it, gets it in both. The linker keeps
/// what the definition says, and LLVM takes no other symbol in asm.
void shareDSOLocal(llvm::Module &M, llvm::Module &U);

/// x86: a routine with an asm block finds its variables from the frame
/// pointer, since a push in the block moves the stack pointer. LLVM cannot do
/// that where it aligns the stack for a variable that needs more than the
/// stack has (a vector of 32 bytes; anything of 16 on 32-bit Windows): those
/// are aligned here instead. Run after the optimizer, which can bring in the
/// variables of other routines.
void fixAsmFrames(llvm::Module &M);

/// Unwind tables (.eh_frame) for every definition of M, on hosted targets:
/// what profilers, heap tools and the C library's backtrace (as {$heapstats
/// debug} uses it) unwind through. Without them only the debug information
/// describes a routine's frame, which is missing without -g and slow to
/// unwind with. Run after the optimizer.
void addUnwindTables(llvm::Module &M);

/// p3 test --coverage: marks each source line of M's routines (it needs debug
/// locations) when it runs, and has the program append the table to File when
/// it ends (runtime/coverage.c).
void instrumentCoverage(llvm::Module &M, const std::string &File);

/// --report-checks: lists the range, overflow, division and nil checks that
/// M still has, each as `file:line:col: check remains: <message>` (sorted;
/// one line for a place that has several, with their number), and a count.
/// A hoisted check is at the position of its loop's bounds. Run after the
/// optimizer. The routines of the library (lib/pascal) are left out.
void reportChecks(llvm::Module &M, llvm::raw_ostream &OS);

} // namespace p3

/// reportChecks (to standard error) for the self-hosted compiler.
extern "C" void p3_report_checks(LLVMModuleRef M);

/// instrumentCoverage for the self-hosted compiler.
extern "C" void p3_instrument_coverage(LLVMModuleRef M, const char *File);

/// keepFramePointers for the self-hosted compiler.
extern "C" void p3_keep_frame_pointers(LLVMModuleRef M);

/// shareDSOLocal for the self-hosted compiler.
extern "C" void p3_share_dso_local(LLVMModuleRef M, LLVMModuleRef U);

/// fixAsmFrames for the self-hosted compiler.
extern "C" void p3_fix_asm_frames(LLVMModuleRef M);

/// addUnwindTables for the self-hosted compiler.
extern "C" void p3_add_unwind_tables(LLVMModuleRef M);

/// lowerTargetBuiltins for the self-hosted compiler.
extern "C" void p3_lower_target_builtins(LLVMModuleRef M, LLVMTargetMachineRef TM);

/// optimizeModule for the self-hosted compiler (selfhost/pcllvm.pas), which
/// has no profile options.
extern "C" void p3_optimize_module(LLVMModuleRef M, LLVMTargetMachineRef TM,
                                   unsigned OptLevel, unsigned SizeLevel,
                                   int MergeChecks);

#endif // P3_CODEGEN_LATEPASSES_H
