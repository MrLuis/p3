// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// Operating-system access for the self-hosted compiler on Windows
// (selfhost/pcsyshost.inc): running programs and asking about paths, with
// the same LLVM functions the C++ p3 uses, so that both behave alike. On
// Linux and macOS the self-hosted compiler calls the C library itself
// (selfhost/pcsysposix.inc) and does not link this.
//
// Paths are returned with '/' between their parts, which Windows accepts
// and the self-hosted compiler's path code expects.

#include "p3/Driver/LLDLink.h"

#include "llvm/ADT/SmallString.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/Program.h"

#include <cstring>
#include <optional>
#include <string>
#include <vector>

#ifdef _WIN32
#include <io.h>
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <unistd.h>
#endif

namespace {

/// Copies S into Out (Size bytes, with the #0), with '/' separators; the
/// length copied, or -1 if it does not fit.
int give(llvm::StringRef S, char *Out, int Size) {
  std::string R = llvm::sys::path::convert_to_slash(S);
  if (static_cast<int>(R.size()) >= Size)
    return -1;
  std::memcpy(Out, R.c_str(), R.size() + 1);
  return static_cast<int>(R.size());
}

std::string findProgram(llvm::StringRef Name) {
  if (auto P = llvm::sys::findProgramByName(Name))
    return *P;
  return "";
}

} // namespace

extern "C" {

/// Runs Argv[0] (a path, or a name looked up in $PATH) and waits. A
/// redirect that is "" is inherited; "/dev/null" is the null device.
/// The program's exit status; -1 if it cannot be run; -2 if it ran longer
/// than TimeoutSecs (0: no limit) or crashed (TimedOut: the former, as far
/// as LLVM tells them apart: with a limit, either).
int p3_host_exec(const char *const *Argv, const char *In, const char *Out,
                 const char *Err, int TimeoutSecs, int *TimedOut) {
  *TimedOut = 0;
  if (!Argv || !Argv[0])
    return -1;
  llvm::SmallVector<llvm::StringRef, 16> Args;
  for (const char *const *A = Argv; *A; ++A)
    Args.push_back(*A);
  std::string Program(Argv[0]);
  if (!llvm::sys::path::has_parent_path(Program)) {
    Program = findProgram(Program);
    if (Program.empty())
      return -1;
  }
  auto Redirect = [](const char *P) -> std::optional<llvm::StringRef> {
    if (!*P)
      return std::nullopt;
    if (std::strcmp(P, "/dev/null") == 0)
      return llvm::StringRef("");
    return llvm::StringRef(P);
  };
  std::optional<llvm::StringRef> Redirects[] = {Redirect(In), Redirect(Out),
                                                Redirect(Err)};
  // (LLVM writes over a file without truncating it)
  for (const char *P : {Out, Err})
    if (llvm::sys::fs::is_regular_file(P))
      llvm::sys::fs::remove(P);
  std::string Message;
  bool Failed = false;
  int RC = llvm::sys::ExecuteAndWait(Program, Args, std::nullopt, Redirects,
                                     TimeoutSecs, /*MemoryLimit=*/0, &Message,
                                     &Failed);
  if (Failed)
    return -1;
  if (RC == -2 && TimeoutSecs > 0)
    *TimedOut = 1;
  return RC;
}

/// A new empty file named p3-*<Suffix> in the temporary directory.
int p3_host_temp_file(const char *Suffix, char *Out, int Size) {
  llvm::SmallString<256> Path;
  llvm::StringRef S(Suffix);
  S.consume_front(".");
  if (llvm::sys::fs::createTemporaryFile("p3", S, Path))
    return -1;
  return give(Path, Out, Size);
}

int p3_host_real_path(const char *Path, char *Out, int Size) {
  llvm::SmallString<256> Real;
  if (llvm::sys::fs::real_path(Path, Real))
    return -1;
  return give(Real, Out, Size);
}

int p3_host_find_program(const char *Name, char *Out, int Size) {
  std::string P = findProgram(Name);
  return P.empty() ? -1 : give(P, Out, Size);
}

int p3_host_executable_path(char *Out, int Size) {
  // Without argv[0] on Linux and macOS; on Windows it is
  // GetModuleFileNameW's path. (As the C++ p3's selfExecutable.)
  std::string Exe = llvm::sys::fs::getMainExecutable(nullptr, nullptr);
  llvm::SmallString<256> Real;
  if (!Exe.empty() && !llvm::sys::fs::real_path(Exe, Real))
    Exe = std::string(Real);
  return Exe.empty() ? -1 : give(Exe, Out, Size);
}

int p3_host_current_directory(char *Out, int Size) {
  llvm::SmallString<256> Path;
  if (llvm::sys::fs::current_path(Path))
    return -1;
  return give(Path, Out, Size);
}

int p3_host_can_execute(const char *Path) {
  return llvm::sys::fs::can_execute(Path) &&
         !llvm::sys::fs::is_directory(Path);
}

/// mkdir -p; errors are ignored (they show when the directory is used).
void p3_host_make_directories(const char *Path) {
  (void)llvm::sys::fs::create_directories(Path);
}

/// Whether a read of standard input would not block: input is there, or its
/// end (a closed pipe), within Ms milliseconds (negative: no limit).
int p3_host_stdin_wait(int Ms) {
#ifdef _WIN32
  HANDLE H = GetStdHandle(STD_INPUT_HANDLE);
  DWORD Waited = 0;
  for (;;) {
    DWORD Avail = 0;
    if (GetFileType(H) != FILE_TYPE_PIPE)
      return 1; // a file or a console: a read is not held up for long
    if (!PeekNamedPipe(H, nullptr, 0, nullptr, &Avail, nullptr))
      return 1; // the other end is closed: the end of the input
    if (Avail > 0)
      return 1;
    if (Ms >= 0 && Waited >= static_cast<DWORD>(Ms))
      return 0;
    Sleep(5);
    Waited += 5;
  }
#else
  (void)Ms;
  return 1;
#endif
}

/// A read of standard input without the C library's buffer: bytes read, 0 at
/// the end, -1 on an error.
long long p3_host_stdin_read(void *Buf, long long Count) {
#ifdef _WIN32
  int N = _read(0, Buf, static_cast<unsigned>(Count > 65536 ? 65536 : Count));
#else
  long long N = ::read(0, Buf, static_cast<size_t>(Count));
#endif
  return N;
}

int p3_host_is_seekable(int FD) {
#ifdef _WIN32
  return _lseeki64(FD, 0, SEEK_CUR) != -1;
#else
  return lseek(FD, 0, SEEK_CUR) != -1;
#endif
}

/// MinGW-w64's libraries for the lld inside the compiler, or -1: none, or no
/// lld (p3::mingwLibraries).
int p3_host_mingw_libraries(const char *Executable, char *Out, int Size) {
  std::string Libs = p3::mingwLibraries(Executable);
  return Libs.empty() ? -1 : give(Libs, Out, Size);
}

/// p3::linkMinGWWithLLD; UnitObjects and Extra end in a null pointer.
int p3_host_link_mingw(const char *ObjectFile, const char *const *UnitObjects,
                       const char *RuntimeLib, const char *const *Extra,
                       const char *OutputFile, const char *Libs) {
  std::vector<std::string> Units, Options;
  for (const char *const *U = UnitObjects; *U; ++U)
    Units.push_back(*U);
  for (const char *const *E = Extra; *E; ++E)
    Options.push_back(*E);
  return p3::linkMinGWWithLLD(ObjectFile, Units, RuntimeLib, Options,
                              OutputFile, Libs);
}

} // extern "C"
