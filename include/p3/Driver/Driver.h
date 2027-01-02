// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Driver.h - Runs the compilation pipeline -------------------*- C++ -*-===//
#ifndef P3_DRIVER_DRIVER_H
#define P3_DRIVER_DRIVER_H

#include "p3/Basic/Diagnostics.h"
#include "p3/Basic/Directives.h"
#include "p3/Basic/LangOptions.h"
#include "p3/Basic/SourceManager.h"
#include "p3/Basic/StringPool.h"
#include "p3/CodeGen/CodeGen.h" // AsmUse
#include "p3/Driver/CompilerOptions.h"

#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/DenseSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/StringMap.h"
#include "llvm/ADT/StringSet.h"

#include <functional>
#include <memory>
#include <set>
#include <string>
#include <tuple>
#include <vector>

namespace llvm {
class raw_ostream;
}

namespace llvm {
class Module;
class TargetMachine;
} // namespace llvm

namespace p3 {
class ProgramDecl;
struct CodeGenOptions;
class UnitDecl;

class Lexer;
class Parser;

class ASTContext;
class CheckDirectives;
struct Identifier;
class UnitDecl;
class Block;
class Decl;

/// What the checked program (or unit) is, for a tool that reads the tree
/// (the language server's symbol index): given after Sema, even if it found
/// errors (the tree is then only partly checked). Units: those the root uses,
/// dependencies first.
/// Text the driver put into a source it read (the code a generator wrote, as
/// {$I file}), where it is in the text as spliced: a tool that shows the
/// source as written maps offsets across these.
struct SpliceRange {
  size_t Offset, Len;
};

struct AnalysisView {
  Decl *Root; ///< a ProgramDecl or a UnitDecl
  llvm::ArrayRef<UnitDecl *> Units;
  SourceManager &SM;
  ASTContext &Ctx;
  DiagnosticsEngine &Diags;
  const LangOptions &LangOpts;
  llvm::ArrayRef<std::string> UnitDirs; ///< where `uses` finds a unit
  /// By absolute path: what was spliced into the files that have it.
  const llvm::StringMap<std::vector<SpliceRange>> &Spliced;
};

namespace verify {
struct Routine;
}

class Driver {
  std::function<void(const AnalysisView &)> OnAnalyzed;
  std::function<void(const std::vector<verify::Routine> &)> OnVerify;
  CompilerOptions Opts;
  LangOptions LangOpts;
  SourceManager SM;
  DiagnosticsEngine Diags;
  StringPool Strings;

  /// Source generators (Generators.cpp): built and run before the
  /// compilation; the code they write is included into the sources that
  /// declare the types they handle, which loadSource reads.
  /// ReadOnly (the language server): runs and writes nothing; splices the
  /// code the last build wrote, where there is some.
  bool runGenerators(bool ReadOnly = false);
  bool emitModel();
  llvm::StringMap<std::string> Splices; ///< absolute path -> its text
  llvm::StringMap<std::vector<SpliceRange>> SplicedIn; ///< and what is spliced where
  llvm::ErrorOr<FileID> loadSource(llvm::StringRef Path);

  /// Compiletime constants (Compiletime.cpp): computed after parsing; the
  /// sources get their values (Splices) and the pipeline starts again
  /// (Restart).
  bool evaluateCompiletime(Decl *Root, llvm::ArrayRef<UnitDecl *> Units,
                           bool &Restart);
  bool CompiletimeRestart = false;

  bool validateOptions();
  bool validateTarget();
  void setDataLayout();
  void resolveTargetCPU();

  /// lex -> parse -> sema -> codegen -> emit/link, stopping at Opts.Act.
  bool runPipeline(FileID FID);

  /// The units that Uses names and those they use, in the order in which they
  /// are initialized (dependencies first), in Ordered. Interfaces may not use
  /// each other in a circle; an implementation may use a unit whose interface
  /// uses this one. Self: the unit being compiled, if any (not in Ordered).
  /// InterfacesOnly: not the units that only implementations use.
  void loadUnits(llvm::ArrayRef<Identifier> Uses, ASTContext &Ctx,
                 CheckDirectives &Directives,
                 llvm::SmallVectorImpl<UnitDecl *> &Ordered,
                 UnitDecl *Self = nullptr, bool InterfacesOnly = false);
  /// Finds and parses unit U and those its interface uses, once each: early
  /// for declared(NAME) in $IF, or for loadUnits.
  void loadUnit(const Identifier &U, ASTContext &Ctx,
                CheckDirectives &Directives, bool InterfacesOnly);
  bool unitsAllowed(llvm::ArrayRef<Identifier> Uses);
  /// Where a unit is looked for: the input's directory, -I, the unit library.
  std::vector<std::string> unitSearchDirs() const;
  llvm::StringMap<UnitDecl *> UnitsDone; ///< null: being parsed
  llvm::DenseSet<const char *> FailedUses; ///< by the location of the name
  std::vector<std::unique_ptr<Lexer>> UnitLexers;

  /// declared(NAME): the predeclared names, and the lexer and parser of a
  /// file set up for it (the used units' names come from loading them).
  llvm::StringSet<> PredeclaredNames;
  void prepareLexer(Lexer &L, CheckDirectives &Directives);
  void prepareParser(Parser &P, ASTContext &Ctx, CheckDirectives &Directives);

  /// The libraries named by the external routines of the program and its
  /// units (`external 'z'`), linked after the -l ones: -lz, or -l:name for
  /// a file name ('libz.so.1').
  std::vector<std::string> ExternalLibraries;
  void collectExternalLibraries(Block *B);

  /// -fwhole-program: each unit object's IR file, if all are present
  /// (else a warning and false).
  bool wholeProgramIRs(llvm::ArrayRef<std::string> UnitObjects,
                       std::vector<std::string> &IRs);
  /// Verifies, optimizes and writes M (or links it with UnitObjects).
  bool finishModule(llvm::Module &M, llvm::TargetMachine &TM,
                    llvm::ArrayRef<std::string> UnitObjects);
  /// --emit-smt: what a verifier must prove of each routine.
  bool emitSmt(ProgramDecl *Program, UnitDecl *Unit,
               const CheckDirectives &Directives);
  /// The pipeline for a unit file: its own module (S11).
  bool compileUnit(Parser &P, FileID FID, ASTContext &Ctx,
                   CheckDirectives &Directives);

  /// The pipeline of run() without the report; --verbose.
  int runCompilation();
  std::vector<SafetyMark> SafetyMarks;
  /// The sources in Delphi mode ({$mode delphi}, --mode=delphi).
  std::set<FileID> DelphiFiles;
  /// The asm blocks of the module being compiled.
  std::vector<AsmUse> AsmUses;
  void printVerbose(int Status, double Seconds);
  void printUnsafeReport();
  void writeDeps();
  void loadProvedChecks(CodeGenOptions &CGOpts);
  void loadElision(CodeGenOptions &CGOpts, ProgramDecl *Program, UnitDecl *Unit,
                   llvm::ArrayRef<UnitDecl *> Units,
                   const CheckDirectives &Directives);
  std::set<std::tuple<std::string, unsigned, unsigned, std::string>> Removed;

  /// --emit-tokens
  void dumpTokens(FileID FID, llvm::raw_ostream &OS);

public:
  Driver(CompilerOptions Opts, llvm::raw_ostream &DiagOS);
  ~Driver();
  /// Applies Opts' language mode and diagnostic settings.
  void configure();

  /// Runs the whole pipeline. Returns the process exit code. With
  /// --verbose, reports on the compilation after it.
  int run();

  /// Called once Sema has run on the program or unit (not after syntax
  /// errors, when Sema does not run). Null by default.
  void setAnalysisCallback(std::function<void(const AnalysisView &)> F) {
    OnAnalyzed = std::move(F);
  }

  /// --emit-smt: the routines, given to F instead of printed (p3 verify).
  void setVerifyCallback(
      std::function<void(const std::vector<verify::Routine> &)> F) {
    OnVerify = std::move(F);
  }

  SourceManager &getSourceManager() { return SM; }
  /// What was spliced into the sources read so far, by absolute path.
  const llvm::StringMap<std::vector<SpliceRange>> &getSpliced() const { return SplicedIn; }
  DiagnosticsEngine &getDiagnostics() { return Diags; }
  const CompilerOptions &getOptions() const { return Opts; }
};

} // namespace p3

#endif // P3_DRIVER_DRIVER_H
