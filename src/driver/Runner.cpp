// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Runner.cpp - what p3 test and p3 bench share ----------------------===//
//
// See Runner.h.
//
//===----------------------------------------------------------------------===//

#include "Runner.h"

#include "p3/AST/AST.h"
#include "p3/Basic/SourceManager.h"

#include "llvm/Support/FileSystem.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/Program.h"
#include "llvm/Support/raw_ostream.h"

#include <algorithm>
#include <cctype>
#include <filesystem>
#include <system_error>

using namespace p3;
using namespace p3::runner;
namespace fs = std::filesystem;

namespace {

bool sourceExtension(std::string E) {
  std::transform(E.begin(), E.end(), E.begin(),
                 [](unsigned char C) { return std::tolower(C); });
  return E == ".pas" || E == ".pp" || E == ".p" || E == ".lpr" || E == ".dpr";
}

} // namespace

/// The source files named by Inputs: a file itself, a directory's below it.
bool runner::expandInputs(const std::vector<std::string> &Inputs,
                  std::vector<std::string> &Files) {
  bool OK = true;
  for (const std::string &In : Inputs) {
    std::error_code EC;
    if (fs::is_directory(In, EC)) {
      std::vector<std::string> Found;
      fs::recursive_directory_iterator It(In, EC), End;
      for (; !EC && It != End; It.increment(EC)) {
        std::string Name = It->path().filename().string();
        if (It->is_directory(EC)) {
          if (!Name.empty() && Name[0] == '.')
            It.disable_recursion_pending();
          continue;
        }
        if (sourceExtension(It->path().extension().string()))
          Found.push_back(It->path().string());
      }
      std::sort(Found.begin(), Found.end());
      Files.insert(Files.end(), Found.begin(), Found.end());
    } else if (fs::is_regular_file(In, EC)) {
      Files.push_back(In);
    } else {
      llvm::errs() << "p3: error: cannot read '" << In << "'\n";
      OK = false;
    }
  }
  return OK;
}

CompilerOptions
runner::baseOptions(const std::vector<std::string> &IncludeDirs) {
  CompilerOptions Opts;
  Opts.Mode = LangMode::ObjFPC; // (the testing units need exceptions)
  Opts.Color = ColorMode::Never;
  Opts.IncludeDirs = IncludeDirs;
  Opts.Verbose = CompilerOptions::VerboseMode::Off;
  Opts.GivenVerbose = true;
  return Opts;
}

void runner::collectMarked(const AnalysisView &V, const std::string &File,
                           llvm::StringRef Attr, std::vector<Marked> &Out) {
  auto *U = llvm::dyn_cast<UnitDecl>(V.Root);
  if (!U)
    return;
  for (Decl *Dc : U->getInterface()->getDecls()) {
    auto *R = llvm::dyn_cast<RoutineDecl>(Dc);
    if (!R || !R->hasAttribute(Attr) || !R->isProcedure() || R->isMethod())
      continue;
    std::vector<std::string> Sizes;
    if (!R->getParams().empty()) {
      if (Attr != "bench" || R->getParams().size() != 1)
        continue;
      for (const Attribute &A : R->getAttributes())
        if (A.Name.Name == Attr)
          for (const Expr *E : A.Args) {
            auto *Lit = llvm::dyn_cast<IntegerLiteralExpr>(E);
            Sizes.push_back(Lit ? std::to_string(Lit->getValue()) : "?");
          }
      if (Sizes.empty())
        continue;
    } else
      Sizes.push_back("");
    Marked T;
    T.Unit = U->getName().Spelling.str();
    T.Name = R->getName().Spelling.str();
    T.File = File;
    PresumedLoc P = V.SM.getPresumedLoc(R->getName().Loc);
    T.Line = P.isValid() ? P.Line : 0;
    for (std::string &Size : Sizes) {
      T.Arg = std::move(Size);
      Out.push_back(T);
    }
  }
}

bool runner::findMarked(const std::string &File,
                        const std::vector<std::string> &IncludeDirs,
                        llvm::StringRef Attr, std::vector<Marked> &Out) {
  CompilerOptions Opts = baseOptions(IncludeDirs);
  Opts.InputFile = File;
  Opts.Act = Action::Check;
  Opts.AnalysisOnly = true; // nothing from the workspace runs
  Opts.ErrorLimit = 0;
  Opts.GivenErrorLimit = true;
  Driver D(Opts, llvm::errs());
  D.setAnalysisCallback(
      [&](const AnalysisView &V) { collectMarked(V, File, Attr, Out); });
  return D.run() == 0;
}

bool runner::buildAndRun(const std::string &File, llvm::StringRef Name,
                         const std::string &Source, CompilerOptions Opts,
                         const std::vector<std::vector<std::string>> &Launches,
                         std::string &Output, int &Status) {
  // the runner is in memory, next to the unit (its project file and units)
  llvm::SmallString<256> Dir(File);
  llvm::sys::path::remove_filename(Dir);
  llvm::SmallString<256> Virtual(Dir);
  llvm::sys::path::append(Virtual, Name + ".pas");
  llvm::SmallString<128> Tmp;
  if (std::error_code EC =
          llvm::sys::fs::createUniqueDirectory("p3run", Tmp)) {
    llvm::errs() << "p3: error: cannot make a temporary directory: "
                 << EC.message() << "\n";
    return false;
  }
  struct Cleanup {
    llvm::SmallString<128> &D;
    ~Cleanup() { llvm::sys::fs::remove_directories(D); }
  } Clean{Tmp};
  llvm::SmallString<256> Exe(Tmp);
  llvm::sys::path::append(Exe, "runner");

  // p3 profile --bench: the program is built where Opts says, and not run.
  bool BuildOnly = !Opts.ProfileBuild.empty();
  Opts.InputFile = std::string(Virtual);
  if (!BuildOnly)
    Opts.OutputFile = std::string(Exe);
  Opts.GivenOutput = true;
  Opts.Act = Action::EmitExe;
  {
    Driver D(Opts, llvm::errs());
    std::string VirtualKey(Virtual);
    D.getSourceManager().setOverlay(
        [&](llvm::StringRef Path) -> std::optional<std::string> {
          if (Path == VirtualKey)
            return Source;
          return std::nullopt;
        });
    if (D.run() != 0)
      return false;
  }
  if (BuildOnly)
    return true;

  llvm::SmallString<256> Out(Tmp);
  llvm::sys::path::append(Out, "output.txt");
  Output.clear();
  Status = 0;
  for (const std::vector<std::string> &Args : Launches) {
    std::vector<llvm::StringRef> Refs{Exe};
    Refs.insert(Refs.end(), Args.begin(), Args.end());
    std::optional<llvm::StringRef> Redirects[] = {
        std::nullopt, llvm::StringRef(Out), llvm::StringRef(Out)};
    if (int S = llvm::sys::ExecuteAndWait(Exe, Refs, std::nullopt, Redirects))
      Status = S;
    if (auto Buf = llvm::MemoryBuffer::getFile(Out))
      Output += (*Buf)->getBuffer();
    Output += '\n';
  }
  return true;
}
