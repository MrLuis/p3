// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Backend.h - Target machine, optimization, file emission ----*- C++ -*-===//
#ifndef P3_CODEGEN_BACKEND_H
#define P3_CODEGEN_BACKEND_H

#include "p3/CodeGen/LatePasses.h" // optimizeModule
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/StringRef.h"

#include <memory>
#include <string>

namespace llvm {
class LLVMContext;
class Module;
class TargetMachine;
} // namespace llvm

namespace p3 {

struct AsmUse; // (CodeGen.h)
class DiagnosticsEngine;

/// Registers every LLVM target compiled into libLLVM (call once).
void initializeAllLLVMTargets();

/// Creates a TargetMachine for Triple (already normalized), or reports an
/// error and returns null.
std::unique_ptr<llvm::TargetMachine>
createTargetMachine(llvm::StringRef Triple, unsigned OptLevel,
                    llvm::StringRef CPU, llvm::StringRef Features,
                    DiagnosticsEngine &Diags);

/// Links the runtime's LLVM IR (libpascalrt.ll, at Path) into M, so that
/// the optimizer can inline the runtime's functions. With Internalize (the
/// default; not with -fno-internalize-runtime) they become M's own
/// internal copies, which the optimizer may specialize or delete;
/// otherwise they stay available_externally and calls that are not
/// inlined go to the library. The runtime's variables stay
/// available_externally either way (one copy, the library's). Without the
/// file M stays as it is; a file that cannot be read is reported as a
/// warning.
void linkRuntimeIR(llvm::Module &M, llvm::StringRef Path,
                   llvm::StringRef CPU, llvm::StringRef Features,
                   DiagnosticsEngine &Diags, bool Internalize = true);

/// The available_externally functions of M named in Names become internal
/// definitions: linked-in IR made the program's own.
void internalizeFunctions(llvm::Module &M, llvm::ArrayRef<std::string> Names);

/// Links the IR that each separately compiled unit left next to its object
/// (Path.o -> Path.ll): its definitions stay available_externally, so the
/// optimizer can inline inline routines while the objects still provide the
/// code. Missing files are ignored; a file that cannot be read is a warning.
void linkUnitIR(llvm::Module &M, llvm::ArrayRef<std::string> ObjectPaths,
                DiagnosticsEngine &Diags);

/// -fwhole-program: links each unit's IR (IRPaths) into M as full
/// definitions and makes the units' Pascal symbols (pas.*) internal, so
/// the program no longer links the units' objects. Unreadable or
/// unlinkable IR is an error (M is then partly linked): returns false.
bool linkUnitIRWhole(llvm::Module &M, llvm::ArrayRef<std::string> IRPaths,
                     DiagnosticsEngine &Diags);

/// Writes M as textual IR to Path (for the .ll next to a unit's object).
bool writeModuleIR(llvm::Module &M, llvm::StringRef Path,
                   DiagnosticsEngine &Diags);

/// Returns false (after reporting) if the module is malformed -- always an
/// internal compiler bug.
bool verifyModule(llvm::Module &M, DiagnosticsEngine &Diags);

enum class OutputKind { LLVMIR, Assembly, Object };

/// Has LLVM's assembler read each asm block of Uses on its own, for TM's
/// target, and reports its errors at the instructions' places in the source.
/// (In the program itself LLVM ends the compilation at the first one,
/// without a place.) False if there was one.
bool checkAsm(llvm::ArrayRef<AsmUse> Uses, llvm::TargetMachine &TM,
              llvm::LLVMContext &Ctx, DiagnosticsEngine &Diags);

/// Writes M to Path ("-" = stdout). Returns false on error (reported).
bool emitOutput(llvm::Module &M, llvm::TargetMachine &TM, OutputKind Kind,
                llvm::StringRef Path, DiagnosticsEngine &Diags);

} // namespace p3

#endif // P3_CODEGEN_BACKEND_H
