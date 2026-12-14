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
#include "p3/Driver/Linker.h"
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
#include <map>
#include <set>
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
  bool List = false, Json = false, Coverage = false, Leaks = false;
  std::string CoverageData; ///< where the runners write what ran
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
  OS << "usage: p3 test [--list] [--filter=TEXT] [--json] [--coverage] [--leaks] [-I dir]... "
        "<file|directory>...\n"
        "  Runs the tests (procedures marked [Test], without parameters, in the\n"
        "  interface of a unit) of the units in the files; a directory: its\n"
        "  .pas, .pp, .p, .lpr and .dpr files.\n"
        "  --list         list the tests, run none\n"
        "  --filter=TEXT  run the tests whose name (Unit.Procedure) has TEXT\n"
        "  --json         write the result as JSON (with each test's file and line)\n"
        "  --coverage     report the lines and routines the tests did not run\n"
        "  --leaks        a test that passes but leaves blocks allocated (new, getmem,\n"
        "                 objects) fails; RegisterExpectedMemoryLeak marks what stays\n"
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
  std::string Source = "program p3test_runner;\n{$H+}\n";
  if (O.Leaks) // (the counters the check reads; a unit under test may ask for more)
    Source += "{$heapstats on}\n";
  Source += "uses testing, " + Unit + ";\nbegin\n";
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
  if (!O.List)
    Opts.CoverageFile = O.CoverageData;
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
  if (O.Leaks)
    Args.push_back("--leaks");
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

//===----------------------------------------------------------------------===//
// --coverage
//===----------------------------------------------------------------------===//

/// What the runners say of one source file.
struct FileCoverage {
  std::map<unsigned, bool> Lines; ///< line -> ran
  /// The routines (by heading line and name): their lines.
  std::map<std::pair<unsigned, std::string>, std::set<unsigned>> Routines;
};

struct FileReport {
  std::string File;
  unsigned Lines = 0, Covered = 0;
  std::vector<std::pair<unsigned, unsigned>> NotRun; ///< ranges
  std::vector<std::pair<unsigned, std::string>> NeverCalled;
};

struct CoverageReport {
  std::vector<FileReport> Files;
  std::vector<std::string> Unused; ///< units no test program has
  unsigned Lines = 0, Covered = 0;
};

std::string absolutePath(llvm::StringRef Path) {
  llvm::SmallString<256> P(Path);
  llvm::sys::fs::make_absolute(P);
  llvm::sys::path::remove_dots(P, /*remove_dot_dot=*/true);
  return llvm::sys::path::convert_to_slash(P);
}

/// Path as it is shown: from the current directory, if it is below it.
std::string shownPath(llvm::StringRef Path) {
  std::string Here = absolutePath(".");
  if (!Here.empty() && Here.back() != '/')
    Here += '/';
  llvm::StringRef P = Path;
  P.consume_front(Here);
  return P.str();
}

/// Does the source start (after comments) with the word 'unit'?
bool isUnitSource(llvm::StringRef Path) {
  auto Buf = llvm::MemoryBuffer::getFile(Path);
  if (!Buf)
    return false;
  llvm::StringRef S = (*Buf)->getBuffer();
  S.consume_front("\xEF\xBB\xBF");
  for (;;) {
    S = S.ltrim();
    llvm::StringRef End = S.starts_with("{")    ? "}"
                          : S.starts_with("(*") ? "*)"
                          : S.starts_with("//") ? "\n"
                                                : "";
    if (End.empty())
      break;
    size_t At = S.find(End);
    if (At == llvm::StringRef::npos)
      return false;
    S = S.drop_front(At + End.size());
  }
  return S.take_front(4).equals_insensitive("unit") && S.size() > 4 &&
         std::isspace(static_cast<unsigned char>(S[4]));
}

CoverageReport coverageReport(const Options &O,
                              const std::vector<std::string> &TestFiles) {
  // (only the files that have tests: a directory given may hold the units
  // under test too)
  std::set<std::string> Tests;
  for (const std::string &F : TestFiles)
    Tests.insert(absolutePath(F));
  std::string Library = absolutePath(findUnitLibrary()) + "/";
  auto Skipped = [&](const std::string &File) {
    return Tests.count(File) || llvm::StringRef(File).starts_with(Library) ||
           llvm::sys::path::filename(File) == "p3test_runner.pas";
  };

  // hit, line, routine's line, routine, file
  std::map<std::string, FileCoverage> Files;
  std::set<std::string> Seen;
  if (auto Buf = llvm::MemoryBuffer::getFile(O.CoverageData)) {
    llvm::SmallVector<llvm::StringRef> Rows;
    (*Buf)->getBuffer().split(Rows, '\n', -1, false);
    for (llvm::StringRef Row : Rows) {
      llvm::SmallVector<llvm::StringRef, 5> F;
      Row.rtrim('\r').split(F, '\t', 4);
      unsigned Line = 0, RoutineLine = 0;
      if (F.size() != 5 || F[1].getAsInteger(10, Line) ||
          F[2].getAsInteger(10, RoutineLine))
        continue;
      std::string File = absolutePath(F[4]);
      Seen.insert(File);
      if (Skipped(File))
        continue;
      FileCoverage &C = Files[shownPath(File)];
      C.Lines[Line] |= F[0] == "1";
      C.Routines[{RoutineLine, F[3].str()}].insert(Line);
    }
  }

  CoverageReport R;
  for (auto &[Name, C] : Files) {
    FileReport F;
    F.File = Name;
    std::set<unsigned> InUncalled;
    for (auto &[Routine, Lines] : C.Routines)
      if (llvm::none_of(Lines, [&](unsigned L) { return C.Lines[L]; })) {
        F.NeverCalled.push_back(Routine);
        InUncalled.insert(Lines.begin(), Lines.end());
      }
    bool Open = false;
    for (auto &[Line, Ran] : C.Lines) {
      ++F.Lines;
      F.Covered += Ran;
      if (Ran || InUncalled.count(Line)) {
        Open = false;
        continue;
      }
      if (Open)
        F.NotRun.back().second = Line;
      else
        F.NotRun.push_back({Line, Line});
      Open = true;
    }
    R.Lines += F.Lines;
    R.Covered += F.Covered;
    R.Files.push_back(std::move(F));
  }

  // The project's units that no test program has: nothing in them ran.
  CompilerOptions Opts = baseOptions(O);
  Opts.IncludeDirs.clear();
  SourceManager SM;
  DiagnosticsEngine Diags(SM, llvm::errs());
  if (!applyProjectFile(Opts, SM, Diags) || Opts.InputFile.empty())
    return R;
  std::vector<std::string> Dirs = Opts.IncludeDirs;
  llvm::StringRef MainDir = llvm::sys::path::parent_path(Opts.InputFile);
  Dirs.push_back(MainDir.empty() ? "." : MainDir.str());
  std::set<std::string> Unused;
  for (const std::string &Dir : Dirs) {
    std::error_code EC;
    for (fs::directory_iterator It(Dir, EC), End; !EC && It != End;
         It.increment(EC)) {
      std::string Path = It->path().string();
      std::string Ext = llvm::StringRef(It->path().extension().string()).lower();
      std::string File = absolutePath(Path);
      if ((Ext == ".pas" || Ext == ".pp") && !Seen.count(File) &&
          !Skipped(File) && isUnitSource(Path))
        Unused.insert(shownPath(File));
    }
  }
  R.Unused.assign(Unused.begin(), Unused.end());
  return R;
}

unsigned percent(unsigned Covered, unsigned Lines) {
  return Lines ? Covered * 100 / Lines : 0;
}

void printCoverage(const CoverageReport &R, llvm::raw_ostream &OS) {
  OS << "\ncoverage: " << R.Covered << " of " << R.Lines << " lines run ("
     << percent(R.Covered, R.Lines) << "%)\n";
  for (const FileReport &F : R.Files) {
    OS << "  " << F.File << "  " << percent(F.Covered, F.Lines) << "% ("
       << F.Covered << " of " << F.Lines << ")\n";
    for (size_t I = 0; I < F.NotRun.size(); ++I) {
      OS << (I ? ", " : "    not run: ") << F.NotRun[I].first;
      if (F.NotRun[I].second != F.NotRun[I].first)
        OS << "-" << F.NotRun[I].second;
    }
    if (!F.NotRun.empty())
      OS << "\n";
    for (const auto &[Line, Name] : F.NeverCalled)
      OS << "    never called: " << Name << " (line " << Line << ")\n";
  }
  for (const std::string &U : R.Unused)
    OS << "  " << U << "  not used by any test\n";
}

llvm::json::Object coverageJson(const CoverageReport &R) {
  llvm::json::Array Files, Unused;
  for (const FileReport &F : R.Files) {
    llvm::json::Array NotRun, NeverCalled;
    for (auto [From, To] : F.NotRun)
      for (unsigned L = From; L <= To; ++L)
        NotRun.push_back(static_cast<int64_t>(L));
    for (const auto &[Line, Name] : F.NeverCalled)
      NeverCalled.push_back(llvm::json::Object{
          {"name", Name}, {"line", static_cast<int64_t>(Line)}});
    Files.push_back(llvm::json::Object{
        {"file", F.File},
        {"lines", static_cast<int64_t>(F.Lines)},
        {"covered", static_cast<int64_t>(F.Covered)},
        {"notRun", std::move(NotRun)},
        {"neverCalled", std::move(NeverCalled)}});
  }
  for (const std::string &U : R.Unused)
    Unused.push_back(U);
  return llvm::json::Object{{"files", std::move(Files)},
                            {"unused", std::move(Unused)},
                            {"lines", static_cast<int64_t>(R.Lines)},
                            {"covered", static_cast<int64_t>(R.Covered)}};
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
    else if (A == "--coverage")
      O.Coverage = true;
    else if (A == "--leaks")
      O.Leaks = true;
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

  // (--list runs nothing)
  O.Coverage = O.Coverage && !O.List;
  struct RemoveData {
    llvm::SmallString<128> Path;
    ~RemoveData() {
      if (!Path.empty())
        llvm::sys::fs::remove(Path);
    }
  } Data;
  if (O.Coverage) {
    if (std::error_code EC = llvm::sys::fs::createTemporaryFile(
            "p3test", "cov", Data.Path)) {
      llvm::errs() << "p3: error: cannot make a temporary file: "
                   << EC.message() << "\n";
      return 1;
    }
    O.CoverageData = std::string(Data.Path);
  }

  std::vector<TestCase> All;
  std::vector<std::string> TestFiles; ///< the files that have tests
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
    TestFiles.push_back(F);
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

  CoverageReport Coverage;
  if (O.Coverage)
    Coverage = coverageReport(O, TestFiles);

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
    if (O.Coverage)
      Root["coverage"] = coverageJson(Coverage);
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
    if (O.Coverage)
      printCoverage(Coverage, llvm::outs());
  }
  return (OK && Failed == 0) ? 0 : 1;
}
