// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- CodeGen.h - AST -> LLVM IR ---------------------------------*- C++ -*-===//
#ifndef P3_CODEGEN_CODEGEN_H
#define P3_CODEGEN_CODEGEN_H

#include "p3/Basic/SourceLocation.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/StringRef.h"

#include <memory>
#include <optional>
#include <map>
#include <set>
#include <string>
#include <tuple>
#include <vector>

namespace llvm {
class Function;
class InlineAsm;
class LLVMContext;
class Module;
class Type;
class TargetMachine;
} // namespace llvm

namespace p3 {

class CheckDirectives;
class ProgramDecl;
class RoutineDecl;
class FieldDecl;
class VarDecl;
class UnitDecl;
class SourceManager;
struct LangOptions;

/// An asm block in the module.
struct AsmUse {
  llvm::InlineAsm *Text;
  /// What each operand points to; null: it is a symbol.
  llvm::SmallVector<llvm::Type *, 4> Operands;
  llvm::Function *Fn; ///< it is in (only until its attributes are set)
  std::string CPU, Features; ///< of the routine it is in
  SourceLocation Loc;
  llvm::ArrayRef<SourceLocation> Lines; ///< of Text's lines
};

/// Runtime checks. ISO 7185 calls these conditions "errors", so they are on
/// by default; -fno-range-checks / -fno-overflow-checks turn them off.
struct CodeGenOptions {
  /// Subrange assignment, array indices, chr/succ/pred/trunc/round results.
  bool RangeChecks = true;
  /// Integer + - * abs sqr and unary minus.
  bool OverflowChecks = true;
  bool Assertions = false;
  bool Contracts = false;
  /// Record allocations: true always, false never, unset auto
  /// (--memtracking).
  std::optional<bool> MemTracking;
  /// -ffast-math: set the fast-math flags on floating-point instructions.
  bool FastMath = false;
  /// -fno-omit-frame-pointer: a build for profilers, so -g also gives a
  /// unit's routines unit.routine as their linkage name.
  bool FramePointers = false;
  /// The target CPU and features (-mcpu / -mattr); the functions' target
  /// attributes carry them into the IR.
  std::string TargetCPU = "generic", TargetFeatures;
  /// {$R±} / {$Q±} switches found in the source (may be null).
  const CheckDirectives *Directives = nullptr;
  /// -g: emit DWARF debug information.
  bool DebugInfo = false;
  /// With -g: CodeView (Windows targets) rather than DWARF.
  bool CodeView = false;
  /// For the debug info's "optimized" flag.
  unsigned OptLevel = 0;
  /// -Os (1) / -Oz (2): optsize/minsize function attributes.
  unsigned SizeLevel = 0;
  /// Local arrays, records and strings start zeroed (-fzero-init; the
  /// default at -O0). Scalars, and what holds managed values or files,
  /// always do.
  bool ZeroInit = true;
  /// -fno-check-elision (hidden, for fuzzing the removal of checks): the
  /// front end proves nothing, hoists nothing and marks no arithmetic nsw,
  /// so every range and overflow check is emitted.
  bool NoCheckElision = false;
  /// --audit-proofs: the checks `p3 verify` proved, as "path:line:col:kind"
  /// (kind: overflow, range, index or div); one of them that fails at run
  /// time reports "proof violated: ..." instead of its usual error.
  bool AuditProofs = false;
  std::set<std::string> ProvedChecks;
  /// -felide-proved-checks: the routines whose checks `p3 verify` proved.
  /// Code that is not proved calls them through an entry that checks what the
  /// proof takes for granted.
  struct ProvedRoutine {
    std::set<std::string> Checks; ///< "file:line:col:kind"
    std::vector<const VarDecl *> Constants; ///< typed ones, read by it
    /// Those of Self that it names (true: and changes).
    std::vector<std::pair<const FieldDecl *, bool>> Fields;
  };
  std::map<const RoutineDecl *, ProvedRoutine> Elide;
  /// Where the checks left out are noted: file, line, column, message.
  std::set<std::tuple<std::string, unsigned, unsigned, std::string>> *Removed =
      nullptr;
  /// --report-kept-locals: where the locals that a try keeps in memory are
  /// noted, with the reason. Vars: the locals, by the place of each.
  struct KeptLocals {
    std::set<std::tuple<std::string, unsigned, unsigned, std::string>> Lines;
    std::set<std::string> Vars;
  } *Kept = nullptr;
  /// Keep the internal routines and data that nothing reachable refers to
  /// (-fkeep-unused); otherwise they are generated and then removed from
  /// the module (see removeUnreachable in CodeGen.cpp).
  bool KeepUnused = false;
  /// The units were compiled separately (each to its own object): their
  /// interface variables and routines are external symbols
  /// (pas.<unit>$<name>), and main calls their initialization functions
  /// (pas.<unit>$$init) instead of containing their code.
  bool SeparateUnits = false;
  /// -fprofile-instr-generate[=<file>]: the counters go in, and the
  /// profile runtime is linked (a nonempty value is the profraw path).
  std::string ProfileInstrGenerate;
  /// -fprofile-instr-use=<file>: optimize with the profile.
  std::string ProfileInstrUse;
  /// The asm blocks emitted are noted here, for checkAsm (Backend.h).
  std::vector<AsmUse> *AsmUses = nullptr;
};

/// Does a routine of M use scalable vectors (vector[*] of T) without a target
/// that has them (SVE on AArch64, or SME in streaming mode: -mattr=+sve,
/// or [Target('sve')]), or the matrix extension without SME? LLVM cannot
/// select the code and stops with an internal error, so the driver asks
/// first. Returns the error message, or "".
std::string scalableVectorsWithoutSVE(const llvm::Module &M);

/// Lowers a Sema-checked program to an LLVM module for TM's target.
/// The program body becomes `int main(int argc, char **argv)`; program
/// variables become internal globals; each procedure/function becomes an
/// internal function. SM is used to put source locations into runtime error
/// messages.
std::unique_ptr<llvm::Module>
generateModule(ProgramDecl &P, llvm::ArrayRef<UnitDecl *> Units,
               const SourceManager &SM,
               const LangOptions &LangOpts, const CodeGenOptions &CGOpts,
               llvm::LLVMContext &Ctx, llvm::TargetMachine &TM,
               llvm::StringRef SourceFileName);

/// Lowers unit U, compiled on its own, to a module: its interface
/// variables and routines are defined as external symbols
/// (pas.<unit>$<name>), its initialization part becomes the function
/// pas.<unit>$$init. Deps are the units it uses (dependency order), of which
/// only the interface symbols are declared.
std::unique_ptr<llvm::Module>
generateUnitModule(UnitDecl &U, llvm::ArrayRef<UnitDecl *> Deps,
                   const SourceManager &SM, const LangOptions &LangOpts,
                   const CodeGenOptions &CGOpts, llvm::LLVMContext &Ctx,
                   llvm::TargetMachine &TM, llvm::StringRef SourceFileName);

/// What R, a routine with a body, may change of the owners a hold is for (bit
/// 1 a string, bit 2 a dynamic array, bit 4 anything else): what the .p3i of
/// its unit says of it (see RoutineDecl::getEffectsHint). 7 is the unknown.
unsigned unitOwnerEffects(RoutineDecl *R);

} // namespace p3

#endif // P3_CODEGEN_CODEGEN_H
