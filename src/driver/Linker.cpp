// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/Driver/Linker.h"
#include "p3/Driver/LLDLink.h"
#include "p3/Basic/Diagnostics.h"

#include "llvm/Config/llvm-config.h"
#include "llvm/ADT/SmallString.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Support/Endian.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/Process.h"
#include "llvm/Support/Program.h"
#include "llvm/TargetParser/Triple.h"
#include "llvm/TargetParser/Host.h"
#include "llvm/Support/raw_ostream.h"

using namespace p3;

bool p3::isHostTriple(llvm::StringRef Triple) {
  return Triple.empty() ||
         llvm::Triple(Triple) == llvm::Triple(llvm::sys::getDefaultTargetTriple());
}

std::string p3::runtimeTargetName(llvm::StringRef Triple) {
  llvm::Triple T(Triple);
  if (T.isWindowsGNUEnvironment())
    return (T.getArchName() + "-w64-mingw32").str();
  return Triple.str();
}

std::string p3::selfExecutable() {
  // getMainExecutable works without argv[0] on Linux and macOS, where it
  // resolves links too; on Windows it is GetModuleFileNameW's path.
  std::string Exe = llvm::sys::fs::getMainExecutable(nullptr, nullptr);
  llvm::SmallString<256> Real;
  if (!Exe.empty() && !llvm::sys::fs::real_path(Exe, Real))
    return std::string(Real);
  return Exe;
}

std::string p3::compilerHash() {
  static const std::string H = [] {
    // (a name for the build, to give two compilers the same one on purpose)
    std::string Id;
    if (auto Env = llvm::sys::Process::GetEnv("P3_COMPILER_ID"); Env && !Env->empty())
      Id = *Env;
    auto B = Id.empty() ? llvm::MemoryBuffer::getFile(selfExecutable())
                        : llvm::MemoryBuffer::getMemBufferCopy(Id);
    if (!B)
      return std::string("unreadable");
    uint64_t V = 14695981039346656037ull; // FNV-1a, as the interface files' hash
    for (unsigned char C : (*B)->getBuffer()) {
      V ^= C;
      V *= 1099511628211ull;
    }
    static const char Digits[] = "0123456789abcdef";
    std::string S(16, '0');
    for (int I = 15; I >= 0; --I, V >>= 4)
      S[I] = Digits[V & 15];
    return S;
  }();
  return H;
}

std::string p3::findRuntimeLibrary(llvm::StringRef Triple) {
  bool Host = isHostTriple(Triple);
  if (Host)
    if (auto Env = llvm::sys::Process::GetEnv("P3_RUNTIME_LIB"))
      return *Env;
  std::string Exe = selfExecutable();
  llvm::SmallString<256> Path(llvm::sys::path::parent_path(Exe));
  if (Host)
    llvm::sys::path::append(Path, "..", "lib", "libpascalrt.a");
  else
    llvm::sys::path::append(Path, "..", "lib", runtimeTargetName(Triple),
                            "libpascalrt.a");
  llvm::sys::path::remove_dots(Path, /*remove_dot_dot=*/true);
  return std::string(Path);
}

std::string p3::hostExecutable(llvm::StringRef Path) {
#ifdef _WIN32
  if (!Path.ends_with_insensitive(".exe"))
    return (Path + ".exe").str();
#endif
  return Path.str();
}

bool p3::haveRuntimeLibrary(llvm::StringRef Triple) {
  std::string Flat = findRuntimeLibrary(Triple);
  if (llvm::sys::fs::exists(Flat))
    return true;
  if (isHostTriple(Triple) || !llvm::Triple(Triple).isWindowsGNUEnvironment())
    return false;
  for (const char *CRT : {"msvcrt", "ucrt"}) {
    llvm::SmallString<256> P(llvm::sys::path::parent_path(Flat));
    llvm::sys::path::append(P, CRT, "libpascalrt.a");
    if (llvm::sys::fs::exists(P))
      return true;
  }
  return false;
}

std::string p3::findProfileRuntimeLibrary() {
  if (auto Env = llvm::sys::Process::GetEnv("P3_PROFILE_RUNTIME"))
    return *Env;
  // Next to LLVM's libraries: <libdir>/clang/<version>/lib/<triple>/
  // libclang_rt.profile<suffix>.a. The libdir is not asked of LLVM at
  // runtime; the known install shapes are searched.
  llvm::Triple T(llvm::sys::getDefaultTargetTriple());
  std::string Arch =
      T.isMacOSX() ? "osx" : T.getArchName().str();
  llvm::SmallVector<std::string, 6> LibDirs;
  if (auto P = llvm::sys::Process::GetEnv("P3_LLVM_LIBDIR"))
    LibDirs.push_back(*P);
  for (const char *Name : {"clang-23", "llvm@23", "llvm"})
    if (auto P = llvm::sys::findProgramByName(Name)) {
      llvm::StringRef Dir = llvm::sys::path::parent_path(*P);
      LibDirs.push_back((llvm::Twine(Dir) + "/../lib").str());
      break;
    }
  LibDirs.push_back(P3_LLVM_LIBDIR);
  LibDirs.push_back("/usr/lib/llvm-23/lib");
  for (const std::string &D : LibDirs) {
    std::error_code EC;
    llvm::SmallString<256> Clang(D);
    llvm::sys::path::append(Clang, "clang");
    for (llvm::sys::fs::directory_iterator Ver(Clang, EC), VerEnd;
         !EC && Ver != VerEnd; Ver.increment(EC)) {
      // The runtime of this LLVM's major version: another's writes a profile
      // format that does not match the counters.
      if (llvm::sys::path::filename(Ver->path()).split('.').first !=
          std::to_string(LLVM_VERSION_MAJOR))
        continue;
      llvm::SmallString<256> Lib(D);
      llvm::sys::path::append(Lib, "clang", llvm::sys::path::filename(Ver->path()),
                              "lib");
      llvm::SmallString<256> OsDir(Lib);
      llvm::sys::path::append(OsDir, T.isMacOSX() ? "darwin" : T.getArchName().str() + "-unknown-" +
                                        (T.isOSLinux() ? (T.isMusl() ? "musl" : "gnu") : T.getOSName().str()));
      // A folder per target, or one per system with the architecture in the
      // name (Debian's and apt.llvm.org's packages).
      llvm::SmallString<256> SystemDir(Lib);
      llvm::sys::path::append(SystemDir, "linux");
      std::pair<llvm::StringRef, std::string> Places[] = {
          {OsDir.str(), T.isMacOSX() ? "libclang_rt.profile_osx.a"
                                     : "libclang_rt.profile.a"},
          {SystemDir.str(),
           "libclang_rt.profile-" + T.getArchName().str() + ".a"}};
      for (const auto &[Dir, Name] : Places) {
        llvm::SmallString<256> Path(Dir);
        llvm::sys::path::append(Path, Name);
        if (llvm::sys::fs::exists(Path))
          return std::string(Path);
      }
    }
  }
  return "";
}

std::string p3::findRuntimeIR() {
  if (auto Env = llvm::sys::Process::GetEnv("P3_RUNTIME_IR"))
    return *Env;
  llvm::SmallString<256> Path(llvm::sys::path::parent_path(findRuntimeLibrary()));
  llvm::sys::path::append(Path, "pascal", "libpascalrt.ll");
  return std::string(Path);
}

std::string p3::findUnitLibrary() {
  if (auto Env = llvm::sys::Process::GetEnv("P3_UNIT_DIR"))
    return *Env;
  std::string Exe = selfExecutable();
  llvm::SmallString<256> Path(llvm::sys::path::parent_path(Exe));
  llvm::sys::path::append(Path, "..", "lib", "pascal");
  llvm::sys::path::remove_dots(Path, /*remove_dot_dot=*/true);
  return std::string(Path);
}

/// The linker driver an environment variable names: a path as it is, a bare
/// name looked up in $PATH.
static std::string linkerDriverFromEnv(llvm::StringRef Value,
                                       llvm::StringRef Variable,
                                       DiagnosticsEngine &Diags) {
  if (llvm::sys::path::has_parent_path(Value))
    return Value.str();
  if (auto P = llvm::sys::findProgramByName(Value))
    return *P;
  Diags.error("cannot find linker driver '" + llvm::Twine(Value) +
              "' (from " + Variable + ")");
  return "";
}

static std::string findLinkerDriver(llvm::StringRef Triple,
                                    DiagnosticsEngine &Diags) {
  // Another target: its own C toolchain (MinGW-w64's for Windows), which
  // knows where the target's C library and system libraries are.
  if (!isHostTriple(Triple)) {
    std::string Name = runtimeTargetName(Triple);
    if (auto Env = llvm::sys::Process::GetEnv("P3_CROSS_CC"))
      return linkerDriverFromEnv(*Env, "P3_CROSS_CC", Diags);
    for (const char *Suffix : {"-gcc", "-clang"})
      if (auto P = llvm::sys::findProgramByName(Name + Suffix))
        return *P;
    Diags.error("cannot find a C compiler to link for '" + llvm::Twine(Triple) +
                "' (tried " + Name + "-gcc, " + Name + "-clang); set P3_CROSS_CC");
    return "";
  }
  if (auto Env = llvm::sys::Process::GetEnv("P3_CC"))
    return linkerDriverFromEnv(*Env, "P3_CC", Diags);
  for (const char *Name : {"clang-23", "clang", "cc", "gcc"})
    if (auto P = llvm::sys::findProgramByName(Name))
      return *P;
  Diags.error("cannot find a C compiler to link with (tried clang-23, clang, "
              "cc, gcc); set P3_CC");
  return "";
}

/// The C library MinGW-w64's compiler CC links by default, as its headers
/// say (_UCRT): "ucrt" or "msvcrt"; "" if CC cannot tell.
static std::string mingwCRT(llvm::StringRef CC) {
  llvm::SmallString<128> In, Out;
  if (llvm::sys::fs::createTemporaryFile("p3-crt", "c", In))
    return "";
  if (llvm::sys::fs::createTemporaryFile("p3-crt", "i", Out)) {
    llvm::sys::fs::remove(In);
    return "";
  }
  std::string Result;
  {
    std::error_code EC;
    llvm::raw_fd_ostream F(In, EC);
    F << "#include <_mingw.h>\n#ifdef _UCRT\nP3_CRT_UCRT\n#else\n"
         "P3_CRT_MSVCRT\n#endif\n";
  }
  llvm::StringRef Args[] = {CC, "-E", "-P", In};
  std::optional<llvm::StringRef> Redirects[] = {std::nullopt, llvm::StringRef(Out),
                                                llvm::StringRef("")};
  if (llvm::sys::ExecuteAndWait(CC, Args, std::nullopt, Redirects) == 0)
    if (auto Buf = llvm::MemoryBuffer::getFile(Out)) {
      llvm::StringRef Text = (*Buf)->getBuffer();
      if (Text.contains("P3_CRT_UCRT"))
        Result = "ucrt";
      else if (Text.contains("P3_CRT_MSVCRT"))
        Result = "msvcrt";
    }
  llvm::sys::fs::remove(In);
  llvm::sys::fs::remove(Out);
  return Result;
}

/// The runtime for a MinGW program: of the two in <Flat's dir>/msvcrt and
/// /ucrt, the one for the C library CC links ($P3_WINDOWS_CRT names it);
/// Flat itself when there are no such variants. "" (with an error) when the
/// C library cannot be told.
static std::string mingwRuntimeLibrary(llvm::StringRef Flat, llvm::StringRef CC,
                                       DiagnosticsEngine &Diags) {
  llvm::SmallString<256> Dir(llvm::sys::path::parent_path(Flat));
  auto Variant = [&](llvm::StringRef CRT) {
    llvm::SmallString<256> P(Dir);
    llvm::sys::path::append(P, CRT, "libpascalrt.a");
    return std::string(P);
  };
  if (!llvm::sys::fs::exists(Variant("msvcrt")) &&
      !llvm::sys::fs::exists(Variant("ucrt")))
    return Flat.str();
  std::string CRT;
  if (auto Env = llvm::sys::Process::GetEnv("P3_WINDOWS_CRT")) {
    CRT = *Env;
    if (CRT != "msvcrt" && CRT != "ucrt") {
      Diags.error("P3_WINDOWS_CRT is '" + llvm::Twine(CRT) +
                  "': it must be msvcrt or ucrt");
      return "";
    }
  } else
    CRT = mingwCRT(CC);
  if (CRT.empty()) {
    Diags.error("cannot tell whether '" + llvm::Twine(CC) +
                "' links msvcrt or UCRT; set P3_WINDOWS_CRT to msvcrt or ucrt");
    return "";
  }
  return Variant(CRT);
}

/// Binutils' ld before 2.43 or so lists each use of a thread variable among
/// the places that Windows must correct when it loads the program somewhere
/// else than its preferred address (always, with ASLR), though it is an
/// offset in the thread's own block: the program then uses other memory.
/// In a 64-bit program these are the 32-bit entries, which nothing there can
/// need. In a 32-bit one all are; there it is those of a value that is inside
/// the block (.tls) as an offset, which as an address is far below the program.
/// They become the kind that Windows skips.
static bool dropWrongRelocations(llvm::StringRef Path) {
  auto File = llvm::MemoryBuffer::getFile(Path, /*IsText=*/false,
                                          /*RequiresNullTerminator=*/false,
                                          /*IsVolatile=*/true);
  if (!File)
    return true; // (/dev/null, or a linker that wrote nothing)
  std::string Data = (*File)->getBuffer().str();
  File->reset();
  using namespace llvm::support;
  auto Read16 = [&](uint64_t At) -> uint32_t {
    return At + 2 <= Data.size() ? endian::read16le(Data.data() + At) : 0;
  };
  auto Read32 = [&](uint64_t At) -> uint64_t {
    return At + 4 <= Data.size() ? endian::read32le(Data.data() + At) : 0;
  };
  uint64_t PE = Read32(0x3c), Opt = PE + 24;
  bool Is32 = Read16(Opt) == 0x10b; // PE32, or PE32+
  uint64_t Tables = Opt + (Is32 ? 96 : 112);
  if (Read16(0) != 0x5a4d || Read32(PE) != 0x4550 ||
      (!Is32 && Read16(Opt) != 0x20b) || Read32(Tables - 4) < 6)
    return true; // (no table of relocations)
  uint64_t Sections = Opt + Read16(PE + 20), Count = Read16(PE + 6);
  // where the file has what is at Address in memory (from the base), or 0
  auto FileOffset = [&](uint64_t Address) -> uint64_t {
    for (uint64_t S = Sections; S < Sections + 40 * Count; S += 40)
      if (Address >= Read32(S + 12) && Address < Read32(S + 12) + Read32(S + 16))
        return Address - Read32(S + 12) + Read32(S + 20);
    return 0;
  };
  uint64_t Left = Read32(Tables + 44), At = FileOffset(Read32(Tables + 40));
  uint64_t Block = 0; // the size of .tls
  for (uint64_t S = Sections; S < Sections + 40 * Count; S += 40)
    if (Read32(S) == 0x736c742e && Read32(S + 4) == 0)
      Block = Read32(S + 8);
  if (!At || At + Left > Data.size())
    return true;
  bool Changed = false;
  while (Left >= 8) { // blocks: a page, the block's size, its entries
    uint64_t Size = Read32(At + 4);
    if (Size < 8 || Size > Left)
      break;
    for (uint64_t E = At + 8; E + 2 <= At + Size; E += 2)
      if (Read16(E) >> 12 == 3) { // IMAGE_REL_BASED_HIGHLOW: _ABSOLUTE
        if (Is32) {
          uint64_t Use = FileOffset(Read32(At) + (Read16(E) & 0xfff));
          if (!Use || Read32(Use) >= Block)
            continue; // an address
        }
        endian::write16le(Data.data() + E, 0);
        Changed = true;
      }
    At += Size;
    Left -= Size;
  }
  if (!Changed)
    return true;
  endian::write32le(Data.data() + Opt + 64, 0); // no checksum
  std::error_code EC;
  llvm::raw_fd_ostream Out(Path, EC, llvm::sys::fs::OF_None);
  if (EC)
    return false;
  Out << Data;
  Out.close();
  bool Written = !Out.has_error();
  Out.clear_error();
  return Written;
}

bool p3::linkExecutable(llvm::StringRef ObjectFile,
                         llvm::ArrayRef<std::string> UnitObjects,
                         llvm::StringRef OutputFile,
                         llvm::ArrayRef<std::string> LibraryDirs,
                         llvm::ArrayRef<std::string> Libraries,
                         llvm::StringRef Triple, DiagnosticsEngine &Diags,
                         bool DebugInfo, bool CodeView) {
  // A Windows host with lld inside p3 and MinGW-w64's libraries next to it
  // needs no C toolchain (P3_CC still names one).
  std::string LLDLibs;
  if (isHostTriple(Triple) && llvm::Triple(Triple).isWindowsGNUEnvironment() &&
      !llvm::sys::Process::GetEnv("P3_CC"))
    LLDLibs = mingwLibraries(selfExecutable());
  std::string CC;
  if (LLDLibs.empty()) {
    CC = findLinkerDriver(Triple, Diags);
    if (CC.empty())
      return false;
  }

  std::string RuntimeLib = findRuntimeLibrary(Triple);
  if (!isHostTriple(Triple) && llvm::Triple(Triple).isWindowsGNUEnvironment()) {
    RuntimeLib = mingwRuntimeLibrary(RuntimeLib, CC, Diags);
    if (RuntimeLib.empty())
      return false;
  }
  if (!llvm::sys::fs::exists(RuntimeLib)) {
    Diags.error("cannot find the Pascal runtime library '" +
                llvm::Twine(RuntimeLib) + "'; set P3_RUNTIME_LIB");
    return false;
  }

  // CodeView: lld writes the program's .pdb next to it (<name>.pdb).
  std::string Pdb;
  if (CodeView && llvm::Triple(Triple).isOSWindows() && OutputFile != "/dev/null") {
    llvm::SmallString<256> P(OutputFile);
    if (llvm::sys::path::extension(P).equals_insensitive(".exe"))
      llvm::sys::path::replace_extension(P, ".pdb");
    else
      P += ".pdb";
    Pdb = std::string(P);
  }

  // -L directories, then -l libraries (each in command-line order). A
  // library named as a file (":name") is -l:name, a GNU ld extension; on
  // Mach-O resolve the file in the -L directories and pass its path.
  llvm::Triple T(Triple);
  std::vector<std::string> Extra;
  for (const std::string &D : LibraryDirs)
    Extra.push_back("-L" + D);
  for (const std::string &Named : Libraries) {
    // `external 'c'`: on Windows the C library (msvcrt or UCRT) is always
    // linked, and there is no libc to name.
    if (T.isOSWindows() && Named == "c")
      continue;
    // `external 'odbc'` (the odbc unit): the ODBC driver manager is odbc32
    // on Windows.
    const std::string L = T.isOSWindows() && Named == "odbc" ? "odbc32" : Named;
    if (L.find('/') != std::string::npos) {
      // A path (the profile runtime, or ':<file>' spellings): it is
      // passed as it is, without a -L search - a bare file name without
      // a slash is searched in the -L directories first.
      llvm::StringRef File = L[0] == ':' ? llvm::StringRef(L.c_str() + 1) : llvm::StringRef(L);
      std::string Found;
      if (!File.contains('/'))
        for (const std::string &D : LibraryDirs) {
          llvm::SmallString<256> Path(D);
          llvm::sys::path::append(Path, File);
          if (llvm::sys::fs::exists(Path)) {
            Found = std::string(Path);
            break;
          }
        }
      Extra.push_back(Found.empty() ? File.str() : Found);
    } else if (T.isOSBinFormatMachO() && !L.empty() && L[0] == ':') {
      llvm::StringRef File(L.c_str() + 1);
      std::string Found;
      for (const std::string &D : LibraryDirs) {
        llvm::SmallString<256> Path(D);
        llvm::sys::path::append(Path, File);
        if (llvm::sys::fs::exists(Path)) {
          Found = std::string(Path);
          break;
        }
      }
      Extra.push_back(Found.empty() ? File.str() : Found);
    } else {
      Extra.push_back("-l" + L);
    }
  }
  if (!LLDLibs.empty()) {
    if (!Pdb.empty())
      Extra.push_back("--pdb=" + Pdb);
    int RC = linkMinGWWithLLD(ObjectFile, UnitObjects, RuntimeLib, Extra,
                              OutputFile, LLDLibs);
    if (RC != 0)
      Diags.error("linker command failed with exit code " + llvm::Twine(RC));
    return RC == 0;
  }
  // On macOS the object records the deployment target from the target
  // triple; clang's default can be older, which makes ld warn that the
  // object was built for a newer macOS. Use the object's target.
  if (T.isMacOSX()) {
    llvm::VersionTuple V;
    if (T.getMacOSXVersion(V))
      Extra.push_back("-mmacosx-version-min=" + V.getAsString());
  }
  if (!Pdb.empty()) {
    // GNU ld cannot write a .pdb (binutils' is incomplete): lld, through a
    // clang driver.
    if (!llvm::sys::path::filename(CC).contains("clang")) {
      std::string Clang;
      for (const char *Name : {"clang-23", "clang"})
        if (auto P = llvm::sys::findProgramByName(Name)) {
          Clang = *P;
          break;
        }
      if (Clang.empty()) {
        Diags.error("--debug-format=codeview needs lld (through clang) to write "
                    "the .pdb, and '" + llvm::Twine(CC) +
                    "' does not; install clang, or set P3_CROSS_CC / P3_CC to it");
        return false;
      }
      CC = Clang;
    }
  }
  llvm::SmallVector<llvm::StringRef, 8> Args = {CC, ObjectFile};
  Args.append(UnitObjects.begin(), UnitObjects.end());
  Args.push_back(RuntimeLib);
  Args.append(Extra.begin(), Extra.end());
  // Dead-code stripping of the unused sections (item 18).
  if (T.isOSBinFormatELF() || T.isWindowsGNUEnvironment())
    Args.push_back("-Wl,--gc-sections"); // GNU ld, MinGW's too
  else if (T.isOSBinFormatMachO())
    Args.push_back("-Wl,-dead_strip");
  else if (T.isOSBinFormatCOFF())
    Args.push_back("-Wl,/OPT:REF");
  // MinGW: a self-contained executable, without MinGW's own DLLs. The
  // runtime's tasks use winpthreads, which a toolchain of the posix thread
  // model links by itself and one of the win32 model (Debian's and Ubuntu's
  // default) does not.
  if (T.isWindowsGNUEnvironment())
    Args.append({"-static", "-lpthread"});
  // Windows: the runtime's socket waits (and unit netasync) use Winsock.
  if (T.isOSWindows())
    Args.push_back("-lws2_32");
  Args.append({"-lm", "-o", OutputFile});
  std::string PdbArg, TargetArg;
  if (!Pdb.empty()) {
    TargetArg = "--target=" + Triple.str();
    PdbArg = "-Wl,--pdb=" + Pdb;
    Args.append({TargetArg, "-fuse-ld=lld", PdbArg});
  }

  std::string ErrMsg;
  int RC = llvm::sys::ExecuteAndWait(CC, Args, /*Env=*/std::nullopt,
                                     /*Redirects=*/{}, /*SecondsToWait=*/0,
                                     /*MemoryLimit=*/0, &ErrMsg);
  if (RC < 0) {
    Diags.error("failed to run linker '" + llvm::Twine(CC) + "': " + ErrMsg);
    return false;
  }
  if (RC != 0) {
    Diags.error("linker command failed with exit code " + llvm::Twine(RC));
    return false;
  }
  if (T.isWindowsGNUEnvironment() &&
      !dropWrongRelocations(OutputFile)) {
    Diags.error("cannot write '" + llvm::Twine(OutputFile) + "'");
    return false;
  }
  // Mach-O leaves DWARF in the .o files (which EmitExe deletes right after
  // linking); dsymutil collects it into <OutputFile>.dSYM so debuggers find
  // source lines and variables.
  if (DebugInfo && T.isOSBinFormatMachO() && OutputFile != "/dev/null") {
    std::string Dsymutil;
    if (auto Env = llvm::sys::Process::GetEnv("P3_DSYMUTIL")) {
      Dsymutil = linkerDriverFromEnv(*Env, "P3_DSYMUTIL", Diags);
      if (Dsymutil.empty())
        return false;
    } else {
      for (const char *Name : {"dsymutil", "llvm-dsymutil"})
        if (auto P = llvm::sys::findProgramByName(Name)) {
          Dsymutil = *P;
          break;
        }
    }
    if (!Dsymutil.empty()) {
      llvm::StringRef DsymArgs[] = {Dsymutil, OutputFile};
      std::string DsymErr;
      int DRC = llvm::sys::ExecuteAndWait(Dsymutil, DsymArgs,
                                          /*Env=*/std::nullopt,
                                          /*Redirects=*/{},
                                          /*SecondsToWait=*/0,
                                          /*MemoryLimit=*/0, &DsymErr);
      if (DRC < 0) {
        Diags.error("failed to run dsymutil '" + llvm::Twine(Dsymutil) +
                    "': " + DsymErr);
        return false;
      }
      if (DRC != 0) {
        Diags.error("dsymutil command failed with exit code " +
                    llvm::Twine(DRC));
        return false;
      }
    }
  }
  return true;
}
