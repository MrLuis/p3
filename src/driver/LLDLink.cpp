// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/Driver/LLDLink.h"

#include "llvm/ADT/SmallString.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/Process.h"
#include "llvm/Support/raw_ostream.h"

#include <vector>

#ifdef P3_EMBED_LLD
#include "lld/Common/Driver.h"
LLD_HAS_DRIVER(mingw)
#endif

#ifdef P3_EMBED_LLD
std::string p3::mingwLibraries(llvm::StringRef Executable) {
  llvm::SmallString<256> Dir;
  if (auto Env = llvm::sys::Process::GetEnv("P3_MINGW_SYSROOT")) {
    Dir = *Env;
  } else {
    Dir = llvm::sys::path::parent_path(Executable);
    llvm::sys::path::append(Dir, "..", "lib", "mingw-w64");
    llvm::sys::path::remove_dots(Dir, /*remove_dot_dot=*/true);
  }
  llvm::SmallString<256> Crt(Dir);
  llvm::sys::path::append(Crt, "crt2.o");
  return llvm::sys::fs::exists(Crt) ? std::string(Dir) : "";
}

// The way clang's MinGW driver links with compiler-rt (no GCC runtime):
// MinGW-w64's start files and libraries, statically.
int p3::linkMinGWWithLLD(llvm::StringRef ObjectFile,
                         llvm::ArrayRef<std::string> UnitObjects,
                         llvm::StringRef RuntimeLib,
                         llvm::ArrayRef<std::string> Extra,
                         llvm::StringRef OutputFile, llvm::StringRef Libs) {
  auto In = [&](const char *File) {
    llvm::SmallString<256> P(Libs);
    llvm::sys::path::append(P, File);
    return std::string(P);
  };
  std::vector<std::string> A = {"ld.lld", "-m", "i386pep", "-Bstatic",
                                "--gc-sections", "-o", OutputFile.str(),
                                In("crt2.o"), In("crtbegin.o"),
                                "-L" + Libs.str(), ObjectFile.str()};
  A.insert(A.end(), UnitObjects.begin(), UnitObjects.end());
  A.push_back(RuntimeLib.str());
  A.insert(A.end(), Extra.begin(), Extra.end());
  // Winsock (the runtime's socket waits), winpthreads (its tasks), then
  // what every MinGW program links (lld finds symbols in any order).
  for (const char *L : {"-lws2_32", "-lpthread", "-lmingw32"})
    A.push_back(L);
  A.push_back(In("libclang_rt.builtins-x86_64.a"));
  for (const char *L : {"-lmoldname", "-lmingwex", "-lmsvcrt", "-ladvapi32",
                        "-lshell32", "-luser32", "-lkernel32"})
    A.push_back(L);
  A.push_back(In("crtend.o"));
  std::vector<const char *> Argv;
  for (const std::string &S : A)
    Argv.push_back(S.c_str());
  lld::Result R = lld::lldMain(Argv, llvm::outs(), llvm::errs(),
                               {{lld::MinGW, &lld::mingw::link}});
  llvm::outs().flush();
  return R.retCode;
}
#else
std::string p3::mingwLibraries(llvm::StringRef) { return ""; }

int p3::linkMinGWWithLLD(llvm::StringRef, llvm::ArrayRef<std::string>,
                         llvm::StringRef, llvm::ArrayRef<std::string>,
                         llvm::StringRef, llvm::StringRef) {
  return 1; // mingwLibraries found nothing: not reached
}
#endif
