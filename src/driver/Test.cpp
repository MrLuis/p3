// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Test.cpp - p3 test, the unit test runner -------------------------===//
//
// See Test.h. The runner's output is the lines `p3test: ...` of the testing
// unit (rtl/testing.pas).
//
//===----------------------------------------------------------------------===//

#include "p3/Driver/Test.h"

#include "p3/AST/AST.h"
#include "p3/Basic/SourceManager.h"
#include "p3/Driver/CompilerOptions.h"
#include "p3/Driver/Driver.h"
#include "p3/Driver/Project.h"
#include "p3/Basic/Diagnostics.h"

#include "llvm/ADT/StringRef.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/JSON.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/Program.h"
#include "llvm/Support/raw_ostream.h"

#include <algorithm>
#include <cctype>
#include <filesystem>
#include <string>
#include <system_error>
#include <vector>

using namespace p3;
namespace fs = std::filesystem;

namespace {

struct TestCase {
  std::string Unit, Name; ///< the unit's and the procedure's, as written
  std::string File;
  unsigned Line = 0;
  std::string Status; ///< "ok", "fail" or "" (listed only)
  std::string Message;
};

struct Options {
  bool List = false, Json = false;
  std::string Filter;
  std::vector<std::string> IncludeDirs, Inputs;
};

bool sourceExtension(std::string E) {
  std::transform(E.begin(), E.end(), E.begin(),
                 [](unsigned char C) { return std::tolower(C); });
  return E == ".pas" || E == ".pp" || E == ".p" || E == ".lpr" || E == ".dpr";
}

/// The source files named by Inputs: a file itself, a directory's below it.
bool expandInputs(const std::vector<std::string> &Inputs,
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

void usage(llvm::raw_ostream &OS) {
  OS << "usage: p3 test [--list] [--filter=TEXT] [--json] [-I dir]... "
        "<file|directory>...\n"
        "  Runs the tests (procedures marked [Test], without parameters, in the\n"
        "  interface of a unit) of the units in the files; a directory: its\n"
        "  .pas, .pp, .p, .lpr and .dpr files.\n"
        "  --list         list the tests, run none\n"
        "  --filter=TEXT  run the tests whose name (Unit.Procedure) has TEXT\n"
        "  --json         write the result as JSON (with each test's file and line)\n"
        "  -I dir         where to look for units, besides the project's\n";
}

CompilerOptions baseOptions(const Options &O) {
  CompilerOptions Opts;
  Opts.Mode = LangMode::ObjFPC; // (the testing unit needs exceptions)
  Opts.Color = ColorMode::Never;
  Opts.IncludeDirs = O.IncludeDirs;
  Opts.Verbose = CompilerOptions::VerboseMode::Off;
  Opts.GivenVerbose = true;
  return Opts;
}

/// The tests of the unit that V is: procedures without parameters marked
/// [Test], in the interface, in the order declared.
void collectTests(const AnalysisView &V, const std::string &File,
                  std::vector<TestCase> &Out) {
  auto *U = llvm::dyn_cast<UnitDecl>(V.Root);
  if (!U)
    return;
  for (Decl *Dc : U->getInterface()->getDecls()) {
    auto *R = llvm::dyn_cast<RoutineDecl>(Dc);
    if (!R || !R->hasAttribute("test") || !R->isProcedure() ||
        !R->getParams().empty() || R->isMethod())
      continue;
    TestCase T;
    T.Unit = U->getName().Spelling.str();
    T.Name = R->getName().Spelling.str();
    T.File = File;
    PresumedLoc P = V.SM.getPresumedLoc(R->getName().Loc);
    T.Line = P.isValid() ? P.Line : 0;
    Out.push_back(std::move(T));
  }
}

/// The tests of the unit in File (see runListTests). False after a compile
/// error (reported). Programs, and units without tests, give none.
bool findTests(const std::string &File, const Options &O,
               std::vector<TestCase> &Out) {
  CompilerOptions Opts = baseOptions(O);
  Opts.InputFile = File;
  Opts.Act = Action::Check;
  Opts.AnalysisOnly = true; // nothing from the workspace runs
  Opts.ErrorLimit = 0;
  Opts.GivenErrorLimit = true;
  Driver D(Opts, llvm::errs());
  D.setAnalysisCallback(
      [&](const AnalysisView &V) { collectTests(V, File, Out); });
  return D.run() == 0;
}

/// Writes the runner for the tests of one unit and runs it; fills in the
/// results. False if it could not be built or did not run.
bool runUnit(const std::string &File, const Options &O,
             std::vector<TestCase> &Tests) {
  std::string Unit = Tests.front().Unit;
  std::string Source = "program p3test_runner;\n{$H+}\nuses testing, " + Unit + ";\nbegin\n";
  for (const TestCase &T : Tests)
    Source += "  RunTest('" + Unit + "." + T.Name + "', @" + T.Name + ");\n";
  Source += "  halt(Finish);\nend.\n";

  // the runner is in memory, next to the unit (its project file and units)
  llvm::SmallString<256> Dir(File);
  llvm::sys::path::remove_filename(Dir);
  llvm::SmallString<256> Virtual(Dir);
  llvm::sys::path::append(Virtual, "p3test_runner.pas");
  llvm::SmallString<128> Tmp;
  if (std::error_code EC =
          llvm::sys::fs::createUniqueDirectory("p3test", Tmp)) {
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

  CompilerOptions Opts = baseOptions(O);
  Opts.InputFile = std::string(Virtual);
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

  llvm::SmallString<256> Out(Tmp);
  llvm::sys::path::append(Out, "output.txt");
  std::vector<std::string> Args{std::string(Exe)};
  if (O.List)
    Args.push_back("--list");
  if (!O.Filter.empty())
    Args.push_back("--filter=" + O.Filter);
  std::vector<llvm::StringRef> Refs(Args.begin(), Args.end());
  std::optional<llvm::StringRef> Redirects[] = {std::nullopt, llvm::StringRef(Out),
                                                llvm::StringRef(Out)};
  int Status = llvm::sys::ExecuteAndWait(Exe, Refs, std::nullopt, Redirects);
  auto Buf = llvm::MemoryBuffer::getFile(Out);
  std::string Text = Buf ? (*Buf)->getBuffer().str() : "";

  // the lines the testing unit writes (anything else a test printed is
  // ignored)
  size_t Pos = 0;
  while (Pos < Text.size()) {
    size_t E = Text.find('\n', Pos);
    if (E == std::string::npos)
      E = Text.size();
    llvm::StringRef Line = llvm::StringRef(Text.data() + Pos, E - Pos).rtrim('\r');
    Pos = E + 1;
    if (!Line.consume_front("p3test: "))
      continue;
    llvm::StringRef Rest;
    bool IsOk = Line.consume_front("ok "), IsFail = !IsOk && Line.consume_front("fail ");
    if (!IsOk && !IsFail)
      continue;
    Rest = Line;
    std::string Name = Rest.str(), Message;
    if (IsFail) {
      auto [N, M] = Rest.split(": ");
      Name = N.str();
      Message = M.str();
    }
    for (TestCase &T : Tests)
      if (Unit + "." + T.Name == Name) {
        T.Status = IsOk ? "ok" : "fail";
        T.Message = Message;
      }
  }
  if (!O.List) {
    // a test crashed or halted the runner: the ones (that the filter lets
    // through) that did not report
    for (TestCase &T : Tests)
      if (T.Status.empty() &&
          (O.Filter.empty() ||
           (T.Unit + "." + T.Name).find(O.Filter) != std::string::npos)) {
        T.Status = "fail";
        T.Message = "the test program stopped (exit status " +
                    std::to_string(Status) + ")";
      }
  }
  return true;
}

} // namespace

int p3::runListTests(CompilerOptions Opts) {
  Opts.Act = Action::Check;
  Opts.AnalysisOnly = true;
  std::vector<TestCase> Tests;
  std::string File = Opts.InputFile;
  Driver D(std::move(Opts), llvm::errs());
  D.setAnalysisCallback(
      [&](const AnalysisView &V) { collectTests(V, File, Tests); });
  int Status = D.run();
  for (const TestCase &T : Tests)
    llvm::outs() << T.Unit << '\t' << T.Name << '\t' << T.Line << '\n';
  return Status == 0 ? 0 : 1;
}

int p3::runTest(llvm::ArrayRef<const char *> Args) {
  Options O;
  for (size_t I = 0; I < Args.size(); ++I) {
    llvm::StringRef A = Args[I];
    if (A == "--list")
      O.List = true;
    else if (A == "--json")
      O.Json = true;
    else if (A.consume_front("--filter="))
      O.Filter = A.str();
    else if (A == "-I" && I + 1 < Args.size())
      O.IncludeDirs.push_back(Args[++I]);
    else if (A.starts_with("-I") && A.size() > 2)
      O.IncludeDirs.push_back(A.drop_front(2).str());
    else if (A == "-h" || A == "--help") {
      usage(llvm::outs());
      return 0;
    } else if (A.starts_with("-") && A != "-") {
      llvm::errs() << "p3: error: unknown option '" << A << "' of 'p3 test'\n";
      usage(llvm::errs());
      return 1;
    } else
      O.Inputs.push_back(A.str());
  }
  if (O.Inputs.empty()) { // the project's "tests"
    CompilerOptions Opts = baseOptions(O);
    Opts.InputFile = "p3test_runner.pas"; // (in the current directory: its project; and not the main program)
    SourceManager SM;
    DiagnosticsEngine Diags(SM, llvm::errs());
    if (!applyProjectFile(Opts, SM, Diags))
      return 1;
    O.Inputs = Opts.TestPaths;
    if (O.Inputs.empty()) {
      llvm::errs() << "p3: error: 'p3 test' needs a file or directory with "
                      "tests (or \"tests\" in the project file)\n";
      usage(llvm::errs());
      return 1;
    }
  }
  std::vector<std::string> Files;
  bool OK = expandInputs(O.Inputs, Files);

  std::vector<TestCase> All;
  unsigned Failed = 0;
  for (const std::string &F : Files) {
    std::vector<TestCase> Tests;
    if (!findTests(F, O, Tests)) {
      OK = false;
      continue;
    }
    if (Tests.empty())
      continue;
    if (!runUnit(F, O, Tests)) {
      OK = false;
      continue;
    }
    for (TestCase &T : Tests)
      All.push_back(std::move(T));
  }

  unsigned Passed = 0;
  for (const TestCase &T : All) {
    if (T.Status == "ok")
      ++Passed;
    else if (T.Status == "fail")
      ++Failed;
  }

  if (O.Json) {
    llvm::json::Array Arr;
    for (const TestCase &T : All) {
      if (!O.List && T.Status.empty())
        continue; // (filtered out)
      llvm::json::Object Obj{{"name", T.Unit + "." + T.Name},
                             {"file", T.File},
                             {"line", static_cast<int64_t>(T.Line)}};
      if (!T.Status.empty())
        Obj["status"] = T.Status;
      if (!T.Message.empty())
        Obj["message"] = T.Message;
      Arr.push_back(std::move(Obj));
    }
    llvm::json::Object Root{{"p3Test", 1},
                            {"tests", std::move(Arr)},
                            {"passed", static_cast<int64_t>(Passed)},
                            {"failed", static_cast<int64_t>(Failed)}};
    llvm::outs() << llvm::json::Value(std::move(Root)) << "\n";
  } else if (O.List) {
    for (const TestCase &T : All)
      llvm::outs() << T.Unit << "." << T.Name << " (" << T.File << ":"
                   << T.Line << ")\n";
  } else {
    for (const TestCase &T : All) {
      if (T.Status == "ok")
        llvm::outs() << "ok    " << T.Unit << "." << T.Name << "\n";
      else if (T.Status == "fail")
        llvm::outs() << "FAIL  " << T.Unit << "." << T.Name << ": " << T.Message
                     << "\n";
    }
    llvm::outs() << "p3 test: " << Passed << " passed, " << Failed
                 << " failed\n";
  }
  return (OK && Failed == 0) ? 0 : 1;
}
