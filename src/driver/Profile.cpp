// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Profile.cpp - p3 profile -------------------------------------------===//
//
// See Profile.h. selfhost/pcprofile.pas is its port, with the same output.
//
//===----------------------------------------------------------------------===//

#include "p3/Driver/Profile.h"

#include "llvm/ADT/StringRef.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Program.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/TargetParser/Host.h"
#include "llvm/TargetParser/Triple.h"

#include <csignal>
#include <cstdlib>
#include <vector>

using namespace p3;

namespace {

void usage(llvm::raw_ostream &OS) {
  OS << "usage: p3 profile [--profiler=samply|perf] [--save=FILE] [options] "
        "[file] [-- args]\n"
        "       p3 profile --bench=NAME [--time=SECONDS] [options] [file|dir]...\n"
        "  Builds the program (the project's \"main\" without a file) as "
        "<program>.profile,\n"
        "  with -g, --fno-omit-frame-pointer and -O2 unless a level is given, "
        "and runs it\n"
        "  under a profiler: samply, or on Linux perf when samply is not "
        "installed.\n"
        "  --profiler=samply|perf  the profiler to use\n"
        "  --save=FILE             record to FILE and open nothing\n"
        "  --bench=NAME            profile one benchmark of p3 bench, run for\n"
        "  --time=SECONDS          that long (5)\n"
        "  options                 the compiler's (--task=<name>, -O3, -d "
        "NAME, ...)\n"
        "  -- args                 the program's arguments\n";
}

int error(const llvm::Twine &Message) {
  llvm::errs() << "p3: error: " << Message << '\n';
  return 1;
}

/// The profiler's program: what EnvName names, else Name on the PATH. False
/// (with the error) when the variable names something that cannot run; Path
/// stays empty when there is none.
bool findProfiler(const char *EnvName, llvm::StringRef Name,
                  std::string &Path) {
  Path.clear();
  if (const char *Env = std::getenv(EnvName); Env && *Env) {
    if (!llvm::sys::fs::can_execute(Env)) {
      error(llvm::Twine(EnvName) + " names '" + Env +
            "', which is not an executable file");
      return false;
    }
    Path = Env;
  } else if (auto Found = llvm::sys::findProgramByName(Name)) {
    Path = *Found;
  }
  return true;
}

int run(const std::vector<std::string> &Args) {
  std::vector<llvm::StringRef> Refs(Args.begin(), Args.end());
  llvm::outs().flush();
  int Status = llvm::sys::ExecuteAndWait(Args.front(), Refs);
  return Status < 0 ? 1 : Status;
}

bool hasData(const std::string &Path) {
  uint64_t Size = 0;
  return !llvm::sys::fs::file_size(Path, Size) && Size > 0;
}

} // namespace

int p3::runProfile(const std::string &Self,
                   llvm::ArrayRef<const char *> Leading,
                   llvm::ArrayRef<const char *> Args) {
  std::string Profiler, Save, Bench, Time;
  std::vector<std::string> Build, ProgramArgs;
  for (size_t I = 0; I < Args.size(); ++I) {
    llvm::StringRef A = Args[I];
    if (A == "--") {
      ProgramArgs.assign(Args.begin() + I + 1, Args.end());
      break;
    }
    if (A == "-h" || A == "--help") {
      usage(llvm::outs());
      return 0;
    }
    if (A.consume_front("--profiler=")) {
      Profiler = A.str();
    } else if (A.consume_front("--save=")) {
      Save = A.str();
    } else if (A == "--profiler" || A == "--save") {
      if (I + 1 == Args.size())
        return error("'" + A + "' requires a value");
      (A == "--save" ? Save : Profiler) = Args[++I];
    } else if (A.consume_front("--bench=")) {
      Bench = A.str();
    } else if (A.consume_front("--time=")) {
      Time = A.str();
    } else {
      Build.push_back(A.str());
    }
  }
  if (!Profiler.empty() && Profiler != "samply" && Profiler != "perf")
    return error("--profiler takes 'samply' or 'perf', not '" + Profiler + "'");

  if (Bench.empty()) {
    if (!Time.empty())
      return error("--time needs --bench=NAME");
  } else {
    if (!ProgramArgs.empty())
      return error("p3 profile --bench takes no program arguments");
    for (const char *A : Leading)
      if (llvm::StringRef(A).starts_with("--task="))
        return error("p3 profile --bench takes no task");
    if (Time.empty())
      Time = "5";
    else if (Time.find_first_not_of("0123456789.") != std::string::npos ||
             Time.find_first_of("123456789") == std::string::npos)
      return error("--time needs a number of seconds, up to 3600");
    ProgramArgs = {"--time=" + Time, "--count=1"};
  }

  // The profiler first: no build for nothing.
  bool Linux = llvm::Triple(llvm::sys::getProcessTriple()).isOSLinux();
  std::string Samply, Perf;
  if (Profiler != "perf") {
    if (!findProfiler("P3_SAMPLY", "samply", Samply))
      return 1;
    if (Samply.empty() && Profiler == "samply")
      return error("samply is not installed, or not on the PATH "
                   "(https://github.com/mstange/samply)");
  }
  if (Samply.empty()) {
    const char *Env = std::getenv("P3_PERF");
    if (Linux || (Env && *Env)) {
      if (!findProfiler("P3_PERF", "perf", Perf))
        return 1;
    } else if (Profiler == "perf") {
      return error("perf is for Linux only");
    }
    if (Perf.empty() && Profiler == "perf")
      return error("perf is not installed, or not on the PATH");
    if (Perf.empty())
      return error(llvm::Twine("no profiler found: install samply "
                               "(https://github.com/mstange/samply)") +
                   (Linux ? " or perf" : ""));
  }

  llvm::SmallString<128> Result;
  if (std::error_code EC =
          llvm::sys::fs::createTemporaryFile("p3profile", "txt", Result))
    return error("cannot create a temporary file: " + EC.message());
  std::vector<std::string> Command = {Self};
  if (Bench.empty())
    Command.push_back("--profile-build=" + std::string(Result));
  Command.insert(Command.end(), Leading.begin(), Leading.end());
  if (!Bench.empty()) // p3 bench builds the benchmark's program
    Command.insert(Command.end(),
                   {"bench", "--profile-build=" + std::string(Result),
                    "--filter=" + Bench});
  Command.insert(Command.end(), Build.begin(), Build.end());
  int Status = run(Command);
  std::string Program;
  if (auto Buffer = llvm::MemoryBuffer::getFile(Result))
    Program = (*Buffer)->getBuffer().str();
  llvm::sys::fs::remove(Result);
  if (Status != 0)
    return Status;
  if (Program.empty()) // (--help, --version)
    return 0;
  if (Program.find_first_of("/\\") == std::string::npos)
    Program = "./" + Program;

  llvm::errs() << "p3: profiling " << Program << " with "
               << (Samply.empty() ? "perf" : "samply") << '\n';
  // Ctrl-C goes to the program and the profiler, which then writes what it
  // has: p3 waits for it. (A handler, not SIG_IGN, which they would inherit.)
  std::signal(SIGINT, [](int) {});

  if (!Samply.empty()) {
    Command = {Samply, "record"};
    if (!Save.empty())
      Command.insert(Command.end(), {"--save-only", "--unstable-presymbolicate",
                                     "-o", Save});
    Command.insert(Command.end(), {"--", Program});
    Command.insert(Command.end(), ProgramArgs.begin(), ProgramArgs.end());
    Status = run(Command);
    if (!Save.empty() && hasData(Save))
      llvm::errs() << "p3: profile saved to " << Save
                   << "; view it with: samply load " << Save << '\n';
    return Status;
  }

  std::string Data = Save.empty() ? Program + ".perf.data" : Save;
  if (Save.empty())
    llvm::sys::fs::remove(Data);
  Command = {Perf, "record", "-g", "-o", Data, "--", Program};
  Command.insert(Command.end(), ProgramArgs.begin(), ProgramArgs.end());
  Status = run(Command);
  if (!hasData(Data)) {
    error("perf did not record; it may need: sudo sysctl "
          "kernel.perf_event_paranoid=1");
    return Status != 0 ? Status : 1;
  }
  if (Save.empty()) {
    int Report = run({Perf, "report", "-i", Data, "--stdio", "--no-children",
                      "-g", "none", "--percent-limit", "1"});
    if (Report != 0)
      return Report;
  }
  llvm::errs() << "p3: recording saved to " << Data
               << "; browse it with: perf report -i " << Data << '\n';
  return Status;
}
