// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- CompilerOptions.h - Settings for one compiler run ----------*- C++ -*-===//
//
// Plain data describing what the user asked for. main.cpp fills it from the
// command line; tests and future tools can fill it directly.
//
//===----------------------------------------------------------------------===//
#ifndef P3_DRIVER_COMPILEROPTIONS_H
#define P3_DRIVER_COMPILEROPTIONS_H

#include "p3/Basic/LangOptions.h"

#include <optional>
#include <string>
#include <vector>

namespace p3 {

/// What the compiler should produce, in pipeline order.
enum class Action {
  EmitTokens, ///< --emit-tokens : dump lexer output
  EmitAST,    ///< --emit-ast    : dump the parsed AST
  EmitParseTree, ///< --emit-parse-tree : the AST without Sema, with units
  EmitModel,  ///< --emit-model=ATTR : the generator model of the types marked [ATTR]
  Check,      ///< --check / -fsyntax-only : check syntax and types only
  EmitLLVM,   ///< --emit-llvm   : textual LLVM IR (.ll)
  EmitSMT,    ///< --emit-smt    : the verification conditions, as SMT-LIB
  EmitAsm,    ///< -S            : target assembly (.s)
  EmitObj,    ///< -c            : object file (.o)
  EmitExe,    ///< (default)     : linked executable
};

enum class ColorMode { Auto, Always, Never };

struct CompilerOptions {
  std::string InputFile;
  std::string OutputFile;   ///< empty = derive from input / action
  Action Act = Action::EmitExe;
  LangMode Mode = LangMode::ISO;
  SafeLevel Safe = SafeLevel::Standard;
  unsigned OptLevel = 0;    ///< 0..3
  /// -Os (1) / -Oz (2): optimize for size rather than speed.
  unsigned SizeLevel = 0;
  bool DebugInfo = false;   ///< -g
  /// --debug-format=codeview: CodeView in the object and a .pdb next to the
  /// executable (Windows targets), rather than DWARF.
  bool CodeView = false;
  bool GivenDebugFormat = false; ///< --debug-format on the command line
  /// --verbose (and the project file's "verbose"): a report of the
  /// compilation (files, lines, warnings, unsafe and unchecked regions),
  /// as text or JSON, on the standard error.
  enum class VerboseMode { Off, Text, Json };
  VerboseMode Verbose = VerboseMode::Off;
  bool GivenVerbose = false; ///< on the command line (over the project file)
  /// --report-unsafe: what the build relied on (unsafe and unchecked regions,
  /// escape-hatch constructs, external declarations, {$R-}/{$Q-}), as text
  /// or JSON, on the standard error.
  VerboseMode ReportUnsafe = VerboseMode::Off;
  bool GivenReportUnsafe = false; ///< on the command line (over the project file)
  /// --report-unsafe-exclude: files whose path starts with one of these, or
  /// has it after a '/', are left out of the report.
  std::vector<std::string> ReportUnsafeExclude;
  /// --write-deps=FILE: after a successful compilation, the absolute path of
  /// every file it read, one on each line (a generator's build is keyed on them).
  std::string WriteDeps;
  std::string TargetTriple; ///< empty = host
  /// -mcpu / -mattr (and the project file's "cpu"): the target CPU and
  /// features passed to LLVM; "native" at -mcpu means the host CPU.
  std::string TargetCPU = "generic", TargetFeatures;
  bool GivenCPU = false;
  std::vector<std::string> IncludeDirs; ///< -I: where to look for units
  std::vector<std::string> LibraryDirs; ///< -L: passed to the linker
  std::vector<std::string> Libraries;   ///< -l: passed to the linker
  std::vector<std::string> Defines;     ///< -d: conditional symbols (NAME, NAME=value)
  /// --generator=FILE: source generators (programs starting `generator Name
  /// for Attr;`), built and run before the compilation, which then includes
  /// the code they write into --generated-dir (default: gen next to the input).
  std::vector<std::string> Generators;
  /// "tests" of the project file: the files and directories `p3 test` runs
  /// when it is given none.
  std::vector<std::string> TestPaths;
  /// "benches": the same for `p3 bench`.
  std::vector<std::string> BenchPaths;
  std::string GeneratedDir;
  unsigned GeneratorTimeout = 30; ///< seconds one generator may run
  bool GivenGeneratorTimeout = false;
  std::string ModelAttr;          ///< --emit-model's attribute
  /// For tools that analyse a program without building it (the language
  /// server): with Action::Check, nothing from the workspace is run, neither
  /// the generators nor compiletime functions (their constants stay
  /// deferred, as for --emit-ast).
  bool AnalysisOnly = false;
  /// With AnalysisOnly: Sema also runs on a tree with syntax errors (its
  /// own diagnostics muted), so the editor can still answer from what parsed.
  bool TolerantAnalysis = false;
  /// -fseparate-units: the program's units were compiled separately (with
  /// -c, to <unit>.o next to their sources); link those objects.
  bool SeparateUnits = false;
  /// -fwhole-program (with -fseparate-units, from -O1): link the units'
  /// IR as the program's own internal code instead of their objects.
  bool WholeProgram = false;
  /// -fincremental (with -fseparate-units): before linking, compile the
  /// units whose object is missing or out of date (`p3 -c`, which leaves
  /// the others alone) instead of stopping at a missing object.
  bool Incremental = false;
  ColorMode Color = ColorMode::Auto;
  unsigned ErrorLimit = 20; ///< 0 = unlimited
  bool WarningsAsErrors = false;
  bool WarnUnusedVariables = true; ///< -Wno-unused-variable disables
  bool WarnDeprecated = true;      ///< -Wno-deprecated disables
  bool WarnOwnedBackref = true;    ///< -Wno-owned-backref disables
  /// --Wunsafe / -Wno-unsafe (implied by --safe=checked if omitted).
  std::optional<bool> WarnUnsafe;
  bool RangeChecks = true;    ///< -fno-range-checks disables
  bool OverflowChecks = true; ///< -fno-overflow-checks disables
  bool Assertions = false;    ///< --fassertions: Assert is checked
  bool Contracts = false;     ///< --fcontracts: requires, ensures are checked
  /// p3 verify, and the project file's "verify": the solver ("": the one
  /// found), seconds for each check (0: the default) and whether ensures are
  /// left out (--fverify-checks-only).
  std::string VerifySolver;
  unsigned VerifySeconds = 0;
  bool VerifyChecksOnly = false;
  bool VerifyStrict = false; ///< (see verify::Options::Strict)
  /// --memtracking=on|off|auto: whether allocations are recorded for checked
  /// pointer arithmetic, where no {$memtracking} says. Unset is auto: when
  /// the program has checked pointer arithmetic anywhere.
  enum class MemTrackingMode { Auto, On, Off };
  std::optional<MemTrackingMode> MemTracking;
  /// -ffast-math: set the fast-math flags on floating-point instructions
  /// (contraction, reassociation, no NaN/Inf assumptions, ...).
  bool FastMath = false;
  /// -fno-omit-frame-pointer: every routine keeps its frame pointer, so that
  /// profilers can walk the stack.
  bool FramePointers = false;
  /// Local arrays, records and strings start zeroed: -fzero-init /
  /// -fno-zero-init; without either, at -O0 only.
  std::optional<bool> ZeroInit;

  /// -fno-check-elision (hidden): see CodeGenOptions::NoCheckElision.
  bool NoCheckElision = false;
  /// --audit-proofs=FILE (a test tool): FILE is what `p3 verify
  /// --write-proofs=FILE` proved. A check that was proved and fails at run
  /// time stops the program with "proof violated". Implies --fcontracts and
  /// -fno-check-elision.
  std::string AuditProofs;

  /// -felide-proved-checks=FILE: leave out the checks of the routines that FILE,
  /// written by `p3 verify --write-elision=FILE`, says are proved as they are.
  std::string ElideProved;

  /// --report-checks: list the checks the optimized code still has.
  bool ReportChecks = false;

  /// --report-kept-locals: list the locals that a try keeps in memory.
  bool ReportKeptLocals = false;

  /// -fkeep-unused: keep the routines, constants and variables that
  /// nothing reachable from the program refers to (by default they are not
  /// compiled to machine code, at any optimization level).
  bool KeepUnused = false;
  /// --coverage-file=<file>: the program records which source lines ran and
  /// appends them to the file (p3 test --coverage).
  std::string CoverageFile;
  /// --profile-build=<file> (p3 profile): build <program>.profile with -g,
  /// frame pointers and, unless a level is given, -O2; its path goes to the
  /// file.
  std::string ProfileBuild;

  /// From -O1, the runtime's small functions are inlined (the runtime's
  /// LLVM IR, libpascalrt.ll, is linked into the module before it is
  /// optimized); -fno-inline-runtime disables that.
  bool InlineRuntime = true;

  /// From -O1 the linked runtime functions become the program's own
  /// internal copies (not available_externally), so the optimizer may
  /// specialize them or drop their unused arguments;
  /// -fno-internalize-runtime keeps them available_externally.
  bool InternalizeRuntime = true;

  /// -fprofile-instr-generate[=<file>]: build with the counters and link
  /// the profile runtime; the program writes <file> (or the default
  /// default.profraw, overridable with LLVM_PROFILE_FILE) on exit.
  std::string ProfileInstrGenerate;
  /// -fprofile-instr-use=<file>: optimize with the profile.
  std::string ProfileInstrUse;
  /// The project file (p3.json, see Project.h): --project=<file> (empty:
  /// look for one), --no-project.
  std::string ProjectFile;
  bool NoProject = false;
  /// --task=<name> (or `p3 task <name>`): the project file's task of that
  /// name, whose settings go over the project's own.
  std::string Task;
  /// Options with a value given on the command line, which override the
  /// project file's settings (flags only add to them).
  bool GivenOutput = false, GivenMode = false, GivenSafe = false,
       GivenOptLevel = false, GivenTarget = false, GivenErrorLimit = false;
};

/// Default output path for an action, e.g. "dir/hello.pas" + EmitObj ->
/// "hello.o". Dumps (tokens/AST) go to stdout ("-").
std::string getDefaultOutputFile(const CompilerOptions &Opts);

const char *getActionName(Action A);

} // namespace p3

#endif // P3_DRIVER_COMPILEROPTIONS_H
