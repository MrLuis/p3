// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- RunJobs.cpp - run child processes in parallel ----------------------===//
//
// For -fincremental, which compiles the units that do not depend on each
// other at the same time, and writes each one's .p3i whole (so that another
// never reads half of one). It sits in the library with the other code the
// self-hosted compiler links.
//
//===----------------------------------------------------------------------===//

#include "llvm/ADT/StringRef.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Process.h"
#include "llvm/Support/Program.h"

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <optional>
#include <string>
#include <thread>
#include <vector>

/// Runs Count commands, as many at once as there are processors (up to 16).
/// Args holds their argument lists one after another, each ended by a null;
/// the first of each is the program's path. What each wrote is shown when all
/// are done, in the commands' order. After a failure no more are started.
/// Returns the index of the first command that failed, or -1.
extern "C" int p3_run_jobs(const char *const *Args, int Count) {
  std::vector<std::vector<llvm::StringRef>> Commands(Count);
  for (int I = 0; I < Count; ++I) {
    for (; *Args; ++Args)
      Commands[I].push_back(*Args);
    ++Args;
  }
  unsigned Workers = std::min<unsigned>(
      {std::max(1u, std::thread::hardware_concurrency()), 16u,
       static_cast<unsigned>(Count)});
  // (a child writes to a file: it is told to keep the colors)
  bool Colors = llvm::sys::Process::StandardErrHasColors();

  std::vector<std::string> Logs(Count), Errors(Count);
  std::vector<int> Status(Count, 0);
  std::atomic<int> Next{0};
  std::atomic<bool> Failed{false};
  auto Work = [&] {
    for (int I; !Failed && (I = Next++) < Count;) {
      std::vector<llvm::StringRef> Argv = Commands[I];
      std::optional<llvm::StringRef> Redirects[3];
      if (Workers > 1) {
        llvm::SmallString<128> Log;
        if (!llvm::sys::fs::createTemporaryFile("p3-job", "log", Log)) {
          Logs[I] = std::string(Log);
          Redirects[1] = Redirects[2] = llvm::StringRef(Logs[I]);
          if (Colors && std::none_of(Argv.begin(), Argv.end(), [](auto A) {
                return A.starts_with("-fdiagnostics-color");
              }))
            Argv.push_back("-fdiagnostics-color=always");
        }
      }
      Status[I] = llvm::sys::ExecuteAndWait(
          Argv[0], Argv, std::nullopt,
          Logs[I].empty() ? llvm::ArrayRef<std::optional<llvm::StringRef>>()
                          : llvm::ArrayRef(Redirects),
          0, 0, &Errors[I]);
      if (Status[I] != 0)
        Failed = true;
    }
  };
  std::vector<std::thread> Threads;
  for (unsigned I = 1; I < Workers; ++I)
    Threads.emplace_back(Work);
  Work();
  for (std::thread &T : Threads)
    T.join();

  int First = -1;
  std::fflush(stdout);
  for (int I = 0; I < Count; ++I) {
    if (!Logs[I].empty()) {
      if (auto Buf = llvm::MemoryBuffer::getFile(Logs[I]))
        std::fwrite((*Buf)->getBufferStart(), 1, (*Buf)->getBufferSize(), stderr);
      llvm::sys::fs::remove(Logs[I]);
    }
    if (!Errors[I].empty())
      std::fprintf(stderr, "%s\n", Errors[I].c_str());
    if (Status[I] != 0 && First < 0)
      First = I;
  }
  std::fflush(stderr);
  return First;
}

/// This process's number, for the name of a temporary file.
extern "C" int p3_process_id() {
  return static_cast<int>(llvm::sys::Process::getProcessId());
}

/// Renames From to To, replacing it; 0 if it could not.
extern "C" int p3_replace_file(const char *From, const char *To) {
  if (!llvm::sys::fs::rename(From, To))
    return 1;
  llvm::sys::fs::remove(From);
  return 0;
}
