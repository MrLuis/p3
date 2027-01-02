// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- main.cpp - p3 command line entry point ----------------------------===//

#include "p3/Basic/ConditionalSymbol.h"
#include "p3/Basic/Version.h"
#include "p3/Driver/Project.h"
#include "p3/Driver/Driver.h"
#include "p3/Driver/Format.h"
#include "p3/Driver/Profile.h"
#include "p3/Driver/Bench.h"
#include "p3/Driver/Verify.h"
#include "p3/Driver/Test.h"
#include "p3/Driver/Init.h"
#include "p3/Support/LargeStack.h"

#include "llvm/ADT/StringRef.h"
#include "llvm/Config/llvm-config.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/InitLLVM.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/TargetParser/Host.h"
#include "llvm/TargetParser/Triple.h"

#include <algorithm>
#include <cstring>
#include <string>
#include <vector>
#ifdef P3_EMBED_LLD
#include "llvm/ADT/StringExtras.h"
#include "llvm/CodeGen/CommandFlags.h"
#endif

using namespace p3;
namespace cl = llvm::cl;

static cl::OptionCategory P3Category("p3 options");

static cl::opt<std::string> InputFile(cl::Positional,
                                      cl::desc("<input.pas>"),
                                      cl::cat(P3Category));

static cl::opt<std::string> OutputFile("o", cl::desc("Write output to <file>"),
                                       cl::value_desc("file"),
                                       cl::cat(P3Category));

static cl::opt<Action> Act(
    cl::desc("Output kind (default: linked executable):"),
    cl::values(
        clEnumValN(Action::EmitTokens, "emit-tokens", "Dump lexer tokens"),
        clEnumValN(Action::EmitAST, "emit-ast", "Dump the parsed AST"),
        clEnumValN(Action::EmitParseTree, "emit-parse-tree",
                   "Dump the parse tree (no semantic analysis; for testing)"),
        clEnumValN(Action::Check, "check",
                   "Check syntax and types only (no code generation)"),
        clEnumValN(Action::EmitLLVM, "emit-llvm", "Emit LLVM IR (.ll)"),
        clEnumValN(Action::EmitSMT, "emit-smt",
                   "Emit what a verifier must prove, as SMT-LIB"),
        clEnumValN(Action::EmitAsm, "S", "Emit target assembly (.s)"),
        clEnumValN(Action::EmitObj, "c", "Emit an object file (.o)")),
    cl::init(Action::EmitExe), cl::cat(P3Category));

static cl::opt<bool> SyntaxOnly("fsyntax-only", cl::Hidden,
                                cl::cat(P3Category));

static cl::opt<unsigned> OptLevel("O", cl::Prefix, cl::init(0),
                                  cl::desc("Optimization level (0-3)"),
                                  cl::value_desc("level"),
                                  cl::cat(P3Category));

static cl::list<std::string>
    IncludeDirs("I", cl::Prefix, cl::desc("Add a directory to search for units"),
                cl::value_desc("dir"), cl::cat(P3Category));

static cl::list<std::string>
    GeneratorFiles("generator",
                   cl::desc("Build and run a source generator (a program that "
                            "starts `generator Name for Attr;`) first"),
                   cl::value_desc("file"), cl::cat(P3Category));

static cl::opt<std::string>
    GeneratedDir("generated-dir",
                 cl::desc("Where the generators' code is written (default: "
                          "gen next to the input)"),
                 cl::value_desc("dir"), cl::cat(P3Category));

static cl::opt<unsigned>
    GeneratorTimeout("generator-timeout", cl::init(30),
                     cl::desc("Seconds a generator may run (default 30)"),
                     cl::value_desc("seconds"), cl::cat(P3Category));

static cl::opt<std::string>
    EmitModelAttr("emit-model",
                  cl::desc("Print the generator model of the types marked "
                           "[attr] (for testing)"),
                  cl::value_desc("attr"), cl::cat(P3Category));

static cl::list<std::string>
    Defines("d", cl::Prefix,
            cl::desc("Define a symbol for conditional compilation ({$IFDEF}), "
                     "with a value for {$IF}: NAME=value"),
            cl::value_desc("name"), cl::cat(P3Category));

static cl::list<std::string>
    LibraryDirs("L", cl::Prefix,
                cl::desc("Add a directory to search for libraries (linking)"),
                cl::value_desc("dir"), cl::cat(P3Category));

static cl::list<std::string>
    Libraries("l", cl::Prefix, cl::desc("Link with library <name>"),
              cl::value_desc("name"), cl::cat(P3Category));

static cl::opt<bool> SeparateUnits(
    "fseparate-units",
    cl::desc("Link separately compiled units (each compiled with -c to "
             "<unit>.o next to its source)"),
    cl::cat(P3Category));

static cl::opt<bool> Incremental(
    "fincremental",
    cl::desc("With -fseparate-units: compile the units whose object is "
             "missing or out of date (the others are left alone), then link"),
    cl::cat(P3Category));

static cl::opt<bool> WholeProgram(
    "fwhole-program",
    cl::desc("With -fseparate-units, from -O1: optimize the units' code as "
             "part of the program instead of linking their objects"),
    cl::cat(P3Category));

static cl::opt<std::string>
    Verbose("verbose",
            cl::desc("Report on the compilation: files, lines, warnings, and the "
                     "unsafe/unchecked regions (--verbose=json: as JSON)"),
            cl::value_desc("text|json"), cl::ValueOptional, cl::init(""),
            cl::cat(P3Category));

static cl::opt<bool> DebugInfo("g", cl::desc("Generate debug information"),
                               cl::cat(P3Category));

static cl::opt<std::string>
    DebugFormat("debug-format",
                cl::desc("With -g: the debug information's format; codeview "
                         "(Windows targets) also writes <program>.pdb, for "
                         "WinDbg, Visual Studio and the Windows profilers"),
                cl::value_desc("dwarf|codeview"), cl::init("dwarf"),
                cl::cat(P3Category));

static cl::opt<std::string>
    TargetTriple("target", cl::desc("Target triple (default: host)"),
                 cl::value_desc("triple"), cl::cat(P3Category));

static cl::opt<LangMode>
    Mode("mode", cl::desc("Language dialect:"), cl::init(LangMode::ISO),
         cl::values(clEnumValN(LangMode::ISO, "iso", "ISO 7185 Pascal"),
                    clEnumValN(LangMode::TP, "tp",
                               "Turbo/Free Pascal extensions"),
                    clEnumValN(LangMode::ObjFPC, "objfpc",
                               "Turbo/Free Pascal extensions and classes"),
                    clEnumValN(LangMode::Delphi, "delphi",
                               "objfpc, with a part of Delphi mode (as "
                               "{$mode delphi})")),
         cl::cat(P3Category));

static cl::opt<SafeLevel>
    Safe("safe", cl::desc("Memory safety level:"),
         cl::init(SafeLevel::Standard),
         cl::values(clEnumValN(SafeLevel::Standard, "standard",
                               "Standard language rules (default)"),
                    clEnumValN(SafeLevel::Checked, "checked",
                               "Standard rules, plus the unsafe warning "
                               "(--Wunsafe); no run-time checks"),
                    clEnumValN(SafeLevel::Verified, "verified",
                               "Checked plus compile-time pointer checks "
                               "(forces {$T+})")),
         cl::cat(P3Category));

static cl::opt<ColorMode>
    Color("fdiagnostics-color", cl::desc("Colorize diagnostics:"), cl::init(ColorMode::Auto),
          cl::values(clEnumValN(ColorMode::Auto, "auto", "If stderr is a tty"),
                     clEnumValN(ColorMode::Always, "always", "Always"),
                     clEnumValN(ColorMode::Never, "never", "Never")),
          cl::cat(P3Category));

static cl::opt<unsigned>
    ErrorLimit("ferror-limit", cl::init(20),
               cl::desc("Stop after N errors (0 = no limit)"),
               cl::value_desc("N"), cl::cat(P3Category));

static cl::opt<bool> Werror("Werror", cl::desc("Treat warnings as errors"),
                            cl::cat(P3Category));

static cl::opt<bool> NoDeprecated(
    "Wno-deprecated",
    cl::desc("Do not warn about uses of deprecated (experimental, platform, "
             "library, unimplemented) declarations"),
    cl::cat(P3Category));

static cl::opt<bool> NoOwnedBackref(
    "Wno-owned-backref",
    cl::desc("Do not warn about an owned field named like a back pointer "
             "(Parent, Owner, Prev ...)"),
    cl::cat(P3Category));

static cl::opt<bool>
    NoUnusedVariable("Wno-unused-variable",
                     cl::desc("Do not warn about unused variables"),
                     cl::cat(P3Category));

static cl::opt<bool>
    WUnsafe("Wunsafe",
            cl::desc("Warn about unsafe constructs outside 'unsafe' regions"),
            cl::cat(P3Category));

static cl::opt<bool> NoWUnsafe(
    "Wno-unsafe",
    cl::desc("Do not warn about unsafe constructs outside 'unsafe' regions"),
    cl::cat(P3Category));

static cl::opt<bool> NoRangeChecks(
    "fno-range-checks",
    cl::desc("Disable runtime range checks (subranges, array indices, ...)"),
    cl::cat(P3Category));

static cl::opt<bool> OptimizeSize(
    "Os", cl::desc("Optimize for size (like -O2, SLP vectorization on)"),
    cl::cat(P3Category));

static cl::opt<bool> OptimizeSizeAggressive(
    "Oz", cl::desc("Optimize aggressively for size (like -Os)"),
    cl::cat(P3Category));

static const char *const MCPUDesc =
    "Target CPU (default: generic; 'native': the host CPU)";
static const char *const MAttrDesc = "Target features, e.g. +avx2,-sse4.2";
#ifdef P3_EMBED_LLD
// lld inside p3 registers LLVM's code generation options, -mcpu and -mattr
// among them (two options of one name stop LLVM at startup): p3 uses those.
static llvm::codegen::RegisterCodeGenFlags CodeGenFlags;
#else
static cl::opt<std::string> MCPU("mcpu", cl::desc(MCPUDesc),
                                 cl::value_desc("cpu"), cl::cat(P3Category));

static cl::opt<std::string> MAttr("mattr", cl::desc(MAttrDesc),
                                  cl::value_desc("features"),
                                  cl::cat(P3Category));
#endif

static cl::opt<bool> NoInlineRuntime(
    "fno-inline-runtime",
    cl::desc("Do not inline the runtime's functions (from -O1 they are, "
             "when compiling for the host)"),
    cl::cat(P3Category));

static cl::opt<bool> NoInternalizeRuntime(
    "fno-internalize-runtime",
    cl::desc("Keep the inlined runtime's functions in the library (from -O1 "
             "the program gets its own copies, which the optimizer may "
             "specialize)"),
    cl::cat(P3Category));

  // (for p3 test --coverage)
  static cl::opt<std::string> CoverageFile("coverage-file", cl::Hidden,
                                           cl::cat(P3Category));
  static cl::opt<bool> KeepUnused(
    "fkeep-unused",
    cl::desc("Keep the routines and data that nothing reachable from the "
             "program refers to"),
    cl::cat(P3Category));

static cl::opt<std::string> ReportUnsafe(
    "report-unsafe",
    cl::desc("Report what the build relied on: unsafe and unchecked regions, "
             "escape-hatch constructs outside unsafe, external declarations, "
             "{$R-} and {$Q-} (--report-unsafe=json: as JSON)"),
    cl::value_desc("text|json"), cl::ValueOptional, cl::init(""),
    cl::cat(P3Category));

static cl::list<std::string> ReportUnsafeExclude(
    "report-unsafe-exclude",
    cl::desc("Leave out of --report-unsafe the files whose path starts with "
             "<path>, or has it after a '/' (repeatable)"),
    cl::value_desc("path"), cl::cat(P3Category));

static cl::opt<bool> ReportChecks(
    "report-checks",
    cl::desc("After optimization, list each range, overflow and division "
             "check the code still has, by file, line and column"),
    cl::cat(P3Category));

static cl::opt<bool> ReportKeptLocals(
    "report-kept-locals",
    cl::desc("List the local variables that a try statement keeps in memory, "
             "not in registers, and what reads them after an exception"),
    cl::cat(P3Category));

static cl::opt<std::string> WriteDeps(
    "write-deps", cl::Hidden,
    cl::desc("After a successful compilation, write the files it read to <file>"),
    cl::value_desc("file"), cl::cat(P3Category));

static cl::opt<std::string> AuditProofs(
    "audit-proofs",
    cl::desc("Keep every check, and stop with \"proof violated\" when one that "
             "'p3 verify --write-proofs=<file>' proved fails at run time "
             "(implies --fcontracts and -fno-check-elision; for testing the "
             "verifier)"),
    cl::value_desc("file"), cl::cat(P3Category));

static cl::opt<std::string> ElideProved(
    "felide-proved-checks",
    cl::desc("Leave out the checks of the routines that <file>, written by "
             "'p3 verify --write-elision=<file>', says are proved and that "
             "have not changed since; what the proofs take for granted is "
             "checked where other code calls them"),
    cl::value_desc("file"), cl::cat(P3Category));

static cl::opt<bool> NoCheckElision(
    "fno-check-elision", cl::Hidden,
    cl::desc("Emit every range and overflow check: no front-end proof, "
             "hoisting or nsw (to fuzz their removal)"),
    cl::cat(P3Category));

static cl::opt<bool> ZeroInitOn(
    "fzero-init",
    cl::desc("Local arrays, records and strings start zeroed (the default "
             "at -O0)"),
    cl::cat(P3Category));

static cl::opt<bool> ZeroInitOff(
    "fno-zero-init",
    cl::desc("Do not zero local arrays, records and strings (the default "
             "from -O1)"),
    cl::cat(P3Category));

static cl::opt<bool>
    NoOverflowChecks("fno-overflow-checks",
                     cl::desc("Disable runtime integer overflow checks"),
                     cl::cat(P3Category));

static cl::opt<bool> Assertions(
    "fassertions",
    cl::desc("Check Assert statements, where no {$C-} says otherwise"),
    cl::cat(P3Category));

static cl::opt<bool> Contracts(
    "fcontracts",
    cl::desc("Check requires and ensures, where no {$contracts off} says "
             "otherwise"),
    cl::cat(P3Category));

static cl::opt<bool> VerifyChecksOnly(
    "fverify-checks-only",
    cl::desc("With --emit-smt: what can fail, without the ensures"),
    cl::Hidden, cl::cat(P3Category));

static cl::opt<bool> VerifyStrict(
    "fverify-strict",
    cl::desc("With --emit-smt: what must be proved to remove checks"),
    cl::Hidden, cl::cat(P3Category));

static cl::opt<CompilerOptions::MemTrackingMode> MemTrackingFlag(
    "memtracking",
    cl::desc("Record allocations for checked pointer arithmetic, where no "
             "{$memtracking} says"),
    cl::values(
        clEnumValN(CompilerOptions::MemTrackingMode::Auto, "auto",
                   "when the program has checked pointer arithmetic (default)"),
        clEnumValN(CompilerOptions::MemTrackingMode::On, "on", "always"),
        clEnumValN(CompilerOptions::MemTrackingMode::Off, "off", "never")),
    cl::cat(P3Category));

static cl::opt<std::string> ProjectFile(
    "project",
    cl::desc("Read project settings from <file> (default: the first p3.json "
             "in the input file's directory or its parents)"),
    cl::value_desc("file"), cl::cat(P3Category));

static cl::opt<std::string> Task(
    "task",
    cl::desc("Use the settings of the project file's task <name> (also: "
             "p3 task <name>)"),
    cl::value_desc("name"), cl::cat(P3Category));

// --list-tests: for p3 test (and tools): the tests of the unit given, as
// "unit<TAB>procedure<TAB>line" lines on the standard output (with --check).
static cl::opt<bool> ListTests("list-tests", cl::Hidden,
                               cl::desc("List the [Test] procedures of a unit"),
                               cl::cat(P3Category));

// --list-benches: the same for p3 bench.
static cl::opt<bool> ListBenches("list-benches", cl::Hidden,
                                 cl::desc("List the [Bench] procedures of a unit"),
                                 cl::cat(P3Category));

// --profile-build: the build of p3 profile (Profile.cpp).
static cl::opt<std::string>
    ProfileBuild("profile-build", cl::Hidden,
                 cl::desc("Build for p3 profile; the program's path goes to "
                          "<file>"),
                 cl::value_desc("file"), cl::cat(P3Category));

static cl::opt<bool> NoProject("no-project",
                               cl::desc("Do not read a project file (p3.json)"),
                               cl::cat(P3Category));

static void printVersion(llvm::raw_ostream &OS) {
  OS << "p3 version " P3_VERSION_STRING " (LLVM " LLVM_VERSION_STRING ")\n"
     << "  Default target: " << llvm::sys::getDefaultTargetTriple() << '\n'
     << "  Host CPU: " << llvm::sys::getHostCPUName() << '\n';
}

int main(int argc, char **argv) {
  llvm::InitLLVM X(argc, argv);

  // (LLVM 19 registered its own -ffast-math option; 23 does not, so it
  // is one of p3's.)
  llvm::cl::opt<bool> FastMathFlag(
      "ffast-math", llvm::cl::cat(P3Category),
      llvm::cl::desc("Use fast-math flags on floating-point instructions"));
  llvm::cl::opt<bool> FramePointersFlag(
      "fno-omit-frame-pointer", llvm::cl::cat(P3Category),
      llvm::cl::desc("Keep the frame pointer in every routine, for profilers"));
  // -fprofile-instr-generate: build with the counters; =<path> gives the
  // .profraw, otherwise the environment's (or default.profraw) on exit.
  llvm::cl::opt<std::string> ProfileInstrGenerate(
      "fprofile-instr-generate", llvm::cl::cat(P3Category),
      llvm::cl::desc("Build with the profile counters (=<profraw path>)"),
      llvm::cl::ValueOptional);
  // -fprofile-instr-use=<file>: optimize with the profile.
  llvm::cl::opt<std::string> ProfileInstrUse(
      "fprofile-instr-use", llvm::cl::cat(P3Category),
      llvm::cl::desc("Optimize with the profile at <file>"));

#ifdef P3_EMBED_LLD
  // LLVM's -mcpu and -mattr, shown as p3's
  for (auto [Name, Desc] : {std::pair{"mcpu", MCPUDesc}, std::pair{"mattr", MAttrDesc}})
    if (cl::Option *O = cl::getRegisteredOptions().lookup(Name)) {
      O->addCategory(P3Category);
      O->setDescription(Desc);
    }
#endif
  cl::HideUnrelatedOptions(P3Category);
  cl::SetVersionPrinter(printVersion);
  // p3 task <name> [options]: --task=<name> [options]; p3 init [<name>]:
  // the scaffolder. The word comes first, or after options of the
  // --name=value form only (a wrapper's -fdiagnostics-color=never): any
  // other option may take it as its value.
  std::vector<std::string> TaskArgs;
  std::vector<const char *> TaskArgv;
  {
    int T = 1;
    while (T < argc && argv[T][0] == '-' && std::strchr(argv[T], '='))
      ++T;
    if (T < argc && std::string(argv[T]) == "init")
      return runInit(llvm::ArrayRef<const char *>(argv + T + 1, argv + argc));
    if (T < argc && std::string(argv[T]) == "fmt")
      return runFormat(llvm::ArrayRef<const char *>(argv + T + 1, argv + argc));
    if (T < argc && std::string(argv[T]) == "test")
      return runTest(llvm::ArrayRef<const char *>(argv + T + 1, argv + argc));
    if (T < argc && std::string(argv[T]) == "verify")
      return runVerify(llvm::ArrayRef<const char *>(argv + T + 1, argv + argc));
    if (T < argc && std::string(argv[T]) == "bench")
      return runBench(llvm::ArrayRef<const char *>(argv + T + 1, argv + argc));
    if (T < argc && std::string(argv[T]) == "profile") {
      static int Anchor;
      return runProfile(
          llvm::sys::fs::getMainExecutable(argv[0], &Anchor),
          llvm::ArrayRef<const char *>(argv + 1, argv + T),
          llvm::ArrayRef<const char *>(argv + T + 1, argv + argc));
    }
    if (T < argc && std::string(argv[T]) == "task") {
      if (T + 1 >= argc || argv[T + 1][0] == '-') {
        llvm::errs() << "p3: error: 'task' needs the name of a task of the "
                        "project file: p3 task <name>\n";
        return 1;
      }
      TaskArgs.push_back(std::string("--task=") + argv[T + 1]);
      for (int I = 0; I < T; ++I)
        TaskArgv.push_back(argv[I]);
      TaskArgv.push_back(TaskArgs[0].c_str());
      for (int I = T + 2; I < argc; ++I)
        TaskArgv.push_back(argv[I]);
      TaskArgv.push_back(nullptr);
      argc = static_cast<int>(TaskArgv.size()) - 1;
      argv = const_cast<char **>(TaskArgv.data());
    }
  }
  const char *Overview = "p3 - Pascal compiler targeting LLVM\n";
  cl::ParseCommandLineOptions(argc, argv, Overview);

  // The project's "params" are arguments after the command line's (before a
  // "--"): parse again with them.
  CompilerOptions Found;
  Found.InputFile = InputFile;
  Found.ProjectFile = ProjectFile;
  Found.NoProject = NoProject;
  Found.Task = Task;
  std::vector<std::string> Params = projectParams(Found);
  if (!Params.empty()) {
    std::vector<const char *> All(argv, argv + argc);
    auto At = std::find_if(All.begin() + 1, All.end(), [](const char *A) {
      return llvm::StringRef(A) == "--";
    });
    std::vector<const char *> Added;
    for (const std::string &P : Params)
      Added.push_back(P.c_str());
    All.insert(At, Added.begin(), Added.end());
    cl::ResetAllOptionOccurrences();
    cl::ParseCommandLineOptions(static_cast<int>(All.size()), All.data(),
                                Overview);
  }

  CompilerOptions Opts;
  Opts.InputFile = InputFile;
  Opts.OutputFile = OutputFile;
  Opts.Act = SyntaxOnly ? Action::Check : Act;
  Opts.Mode = Mode;
  Opts.Safe = Safe;
  Opts.OptLevel = OptLevel;
  Opts.FastMath = FastMathFlag;
  if (OptimizeSize || OptimizeSizeAggressive) {
    Opts.OptLevel = 2;
    Opts.SizeLevel = OptimizeSizeAggressive ? 2 : 1;
    Opts.GivenOptLevel = true;
  }
  Opts.DebugInfo = DebugInfo;
  if (DebugFormat != "dwarf" && DebugFormat != "codeview") {
    llvm::errs() << "p3: error: --debug-format takes 'dwarf' or 'codeview', not '"
                 << DebugFormat << "'\n";
    return 1;
  }
  Opts.GivenDebugFormat = DebugFormat.getNumOccurrences() > 0;
  Opts.CodeView = DebugFormat == "codeview"; // (the target is checked later)
  Opts.DebugInfo = Opts.DebugInfo || Opts.CodeView; // (as -g)
  if (Verbose.getNumOccurrences() > 0) {
    if (Verbose.empty() || Verbose == "text") {
      Opts.Verbose = CompilerOptions::VerboseMode::Text;
    } else if (Verbose == "json") {
      Opts.Verbose = CompilerOptions::VerboseMode::Json;
    } else {
      llvm::errs() << "p3: error: --verbose takes 'text' or 'json', not '"
                   << Verbose << "'\n";
      return 1;
    }
    Opts.GivenVerbose = true;
  }
  if (ReportUnsafe.getNumOccurrences() > 0) {
    if (ReportUnsafe.empty() || ReportUnsafe == "text") {
      Opts.ReportUnsafe = CompilerOptions::VerboseMode::Text;
    } else if (ReportUnsafe == "json") {
      Opts.ReportUnsafe = CompilerOptions::VerboseMode::Json;
    } else {
      llvm::errs() << "p3: error: --report-unsafe takes 'text' or 'json', not '"
                   << ReportUnsafe << "'\n";
      return 1;
    }
    Opts.GivenReportUnsafe = true;
  }
  Opts.ReportUnsafeExclude.assign(ReportUnsafeExclude.begin(),
                                  ReportUnsafeExclude.end());
  Opts.IncludeDirs.assign(IncludeDirs.begin(), IncludeDirs.end());
  Opts.LibraryDirs.assign(LibraryDirs.begin(), LibraryDirs.end());
  Opts.Libraries.assign(Libraries.begin(), Libraries.end());
  for (const std::string &D : Defines)
    if (!parseConditionalSymbol(D)) {
      llvm::errs() << "p3: error: -d takes NAME or NAME=value, not '" << D
                   << "'\n";
      return 1;
    }
  Opts.Defines.assign(Defines.begin(), Defines.end());
  Opts.Generators.assign(GeneratorFiles.begin(), GeneratorFiles.end());
  Opts.GeneratedDir = GeneratedDir;
  Opts.GeneratorTimeout = GeneratorTimeout;
  Opts.GivenGeneratorTimeout = GeneratorTimeout.getNumOccurrences() > 0;
  if (EmitModelAttr.getNumOccurrences()) {
    Opts.Act = Action::EmitModel;
    Opts.ModelAttr = llvm::StringRef(EmitModelAttr).lower();
  }
  Opts.SeparateUnits = SeparateUnits;
  Opts.WholeProgram = WholeProgram;
  Opts.Incremental = Incremental;
  Opts.TargetTriple = TargetTriple;
#ifdef P3_EMBED_LLD
  if (cl::getRegisteredOptions().lookup("mcpu")->getNumOccurrences()) {
    Opts.TargetCPU = llvm::codegen::getMCPU();
    Opts.GivenCPU = true;
  }
  Opts.TargetFeatures = llvm::join(llvm::codegen::getMAttrs(), ",");
#else
  if (MCPU.getNumOccurrences()) {
    Opts.TargetCPU = MCPU;
    Opts.GivenCPU = true;
  }
  Opts.TargetFeatures = MAttr;
#endif
  Opts.Color = Color;
  Opts.ErrorLimit = ErrorLimit;
  Opts.WarningsAsErrors = Werror;
  Opts.RangeChecks = !NoRangeChecks;
  Opts.InlineRuntime = !NoInlineRuntime;
  Opts.InternalizeRuntime = !NoInternalizeRuntime;
  Opts.KeepUnused = KeepUnused;
  Opts.NoCheckElision = NoCheckElision;
  Opts.WriteDeps = WriteDeps;
  Opts.AuditProofs = AuditProofs;
  Opts.ElideProved = ElideProved;
  Opts.ReportChecks = ReportChecks;
  Opts.ReportKeptLocals = ReportKeptLocals;
  Opts.CoverageFile = CoverageFile;
  Opts.ProfileBuild = ProfileBuild;
  if (ZeroInitOn || ZeroInitOff) // the last one given wins
    Opts.ZeroInit = !ZeroInitOff || (ZeroInitOn && ZeroInitOn.getPosition() >
                                                       ZeroInitOff.getPosition());
  Opts.WarnUnusedVariables = !NoUnusedVariable;
  Opts.WarnDeprecated = !NoDeprecated;
  Opts.WarnOwnedBackref = !NoOwnedBackref;
  if (WUnsafe || NoWUnsafe)
    Opts.WarnUnsafe = !NoWUnsafe || (WUnsafe && WUnsafe.getPosition() >
                                                    NoWUnsafe.getPosition());
  Opts.OverflowChecks = !NoOverflowChecks;
  Opts.Assertions = Assertions;
  Opts.Contracts = Contracts || !AuditProofs.empty();
  if (!AuditProofs.empty())
    Opts.NoCheckElision = true;
  Opts.VerifyChecksOnly = VerifyChecksOnly;
  Opts.VerifyStrict = VerifyStrict;
  if (MemTrackingFlag.getNumOccurrences())
    Opts.MemTracking = MemTrackingFlag.getValue();
  Opts.FastMath = FastMathFlag;
  Opts.FramePointers = FramePointersFlag;
  // A bare -fprofile-instr-generate takes the runtime's default profile
  // name (ValueOptional parses it as the empty string): the sentinel
  // 'true' keeps the two flags apart.
  Opts.ProfileInstrGenerate =
      ProfileInstrGenerate.getNumOccurrences() > 0 && ProfileInstrGenerate.empty()
          ? std::string("true")
          : ProfileInstrGenerate;
  Opts.ProfileInstrUse = ProfileInstrUse;
  Opts.ProjectFile = ProjectFile;
  Opts.NoProject = NoProject;
  Opts.Task = Task;
  Opts.GivenOutput = OutputFile.getNumOccurrences() > 0;
  Opts.GivenMode = Mode.getNumOccurrences() > 0;
  Opts.GivenSafe = Safe.getNumOccurrences() > 0;
  Opts.GivenOptLevel = OptLevel.getNumOccurrences() > 0;
  Opts.GivenTarget = TargetTriple.getNumOccurrences() > 0;
  Opts.GivenErrorLimit = ErrorLimit.getNumOccurrences() > 0;

  if (ListTests || ListBenches)
    return runListTests(std::move(Opts), ListTests ? "test" : "bench");
  Driver D(std::move(Opts), llvm::errs());
  struct Compilation {
    Driver &D;
    int Status;
  } C = {D, 1};
  p3_run_on_large_stack(
      [](void *P) {
        Compilation &C = *static_cast<Compilation *>(P);
        C.Status = C.D.run();
      },
      &C);
  return C.Status;
}
