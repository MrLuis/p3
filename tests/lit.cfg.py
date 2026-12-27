# -*- Python -*-
# lit configuration for the p3 test suite.
#
# Substitutions available in RUN lines:
#   %p3            the compiler under test, ignoring project files (p3.json)
#   %p3-project    the compiler under test, reading project files
#   %p3-unittests  the C++ unit test binary
#   %cmake         the CMake that configured the build
#   %build-dir     the build directory
#   FileCheck, not  from the LLVM tools directory
import glob
import os
import platform
import re
import shutil
import sys

import lit.formats

config.name = "p3"
config.test_format = lit.formats.ShTest(execute_external=False)
config.suffixes = [".pas", ".test", ".smt2"]
config.excludes = ["Inputs", "CMakeLists.txt", "lit.cfg.py", "lit.site.cfg.py", "README.md"]

config.test_source_root = os.path.dirname(__file__)
config.test_exec_root = os.path.join(config.p3_obj_root, "tests")

# Put the LLVM tools (FileCheck, not, ...) and p3 on PATH.
for d in (config.llvm_tools_dir, config.p3_tools_dir):
    config.environment["PATH"] = os.pathsep.join((d, config.environment["PATH"]))

# RUN lines say `FileCheck`; point that at whichever implementation CMake
# found (LLVM's, or the Python port `filecheck`).
config.substitutions.append((r"\bFileCheck\b", config.filecheck))
# The LLVM targets p3 has (P3_LLVM_TARGETS): REQUIRES: llvm-target-riscv,
# llvm-target-webassembly, ... for tests that generate code for another one.
for t in getattr(config, "llvm_targets", "").split(";"):
    if t:
        config.available_features.add("llvm-target-" + t.lower())

if sys.platform == "darwin":
    config.available_features.add("system-darwin")

# Programs with x86-64 asm blocks run here (REQUIRES: host-x86_64).
if platform.machine().lower() in ("x86_64", "amd64"):
    config.available_features.add("host-x86_64")
# The same for ARM64 (REQUIRES: host-arm64); elsewhere they run under qemu.
if platform.machine().lower() in ("arm64", "aarch64"):
    config.available_features.add("host-arm64")

# Windows as the host: programs end their lines with CR LF and the expected
# files with LF, so diff (the command, not names such as selfhost-diff.py) is
# utils/lit-diff-crlf.py; and X.expected is X.windows.expected where a test
# has one (what differs on Windows by design).
if sys.platform == "win32":
    config.available_features.add("system-windows")
    utils_dir = os.path.join(os.path.dirname(__file__), "..", "utils")
    crlf_diff = os.path.abspath(os.path.join(utils_dir, "lit-diff-crlf.py"))
    config.substitutions.append(
        (r"(?<![-\w./])diff ",
         '"%s" "%s" ' % (sys.executable.replace("\\", "/"), crlf_diff.replace("\\", "/"))))
    for root, _, files in os.walk(os.path.dirname(__file__)):
        for f in files:
            if f.endswith(".windows.expected"):
                base = f[: -len(".windows.expected")]
                config.substitutions.append(
                    (r"/%s\.expected\b" % re.escape(base), "/%s.windows.expected" % base))

# %selfhost-flags: the options that build selfhost/p3.pas (its LLVM-C
# backend's include file and libLLVM; before %p3, a prefix of it).
# Tests using it say REQUIRES: selfhost-build.
#
# Every cmake run regenerates lit.site.cfg.py with selfhost_flags, so it is
# missing only when lit runs on a build directory last configured before
# S11 (whose %p3 is then stale too). It is empty when cmake could not set
# up the self-hosted build (no Python 3 or llvm-config; cmake warned why).
# Either way the selfhost tests are skipped, with a warning so a green run
# does not hide that they did not run. A test that uses %selfhost-flags
# without the REQUIRES line gets an option p3 rejects by name, not an
# empty string and puzzling link errors.
selfhost_flags = getattr(config, "selfhost_flags", None)
if selfhost_flags is None:
    lit_config.warning("build directory predates the self-hosted compiler's "
                       "build flags: the selfhost tests are skipped; re-run "
                       "cmake to run them")
elif not selfhost_flags:
    lit_config.warning("cmake could not set up the self-hosted compiler's "
                       "build (see its warning): the selfhost tests are "
                       "skipped")
else:
    config.available_features.add("selfhost-build")
if not selfhost_flags:
    selfhost_flags = "--missing-selfhost-flags-rerun-cmake"
config.substitutions.append(("%selfhost-flags", selfhost_flags))
# %cmake: unset in a build directory configured before it was added.
config.substitutions.append(("%cmake", getattr(config, "cmake", "cmake")))
config.substitutions.append(("%build-dir", config.p3_obj_root))
config.substitutions.append(("%version", config.p3_version))
# The host CPU's x86 vector features: REQUIRES: avx2 (x86-64-v3's AVX2, BMI2,
# FMA, ...) and REQUIRES: avx512 (x86-64-v4's AVX-512 F, BW, CD, DQ, VL), for
# the tests that build with -mcpu=x86-64-v3 or -v4 and run the program. Read
# from /proc/cpuinfo (Linux) or sysctl (an Intel Mac); other hosts have none.
def _x86_cpu_flags():
    import platform
    if platform.machine().lower() not in ("x86_64", "amd64"):
        return set()
    try:
        if sys.platform.startswith("linux"):
            with open("/proc/cpuinfo", encoding="utf-8", errors="replace") as f:
                for line in f:
                    if line.startswith("flags"):
                        return set(line.split(":", 1)[1].split())
        elif sys.platform == "darwin":
            import subprocess
            out = ""
            for key in ("machdep.cpu.features", "machdep.cpu.leaf7_features"):
                out += " " + subprocess.run(["sysctl", "-n", key], capture_output=True,
                                            text=True).stdout
            return {w.lower().replace(".", "_") for w in out.split()}
    except OSError:
        pass
    return set()


_cpu = _x86_cpu_flags()
if {"avx2", "bmi2", "fma", "movbe"} <= _cpu:
    config.available_features.add("avx2")
if {"avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl"} <= _cpu:
    config.available_features.add("avx512")

# Programs for AArch64 with SVE run under qemu-user where it is installed with
# the AArch64 dynamic loader (REQUIRES: qemu-sve, llvm-target-aarch64); %qemu-sve
# is the command, at a vector length given by the test.
import shutil as _shutil
if _shutil.which("qemu-aarch64") and (
        os.path.exists("/lib/ld-linux-aarch64.so.1") or
        os.path.exists("/usr/aarch64-linux-gnu/lib/ld-linux-aarch64.so.1") or
        os.environ.get("QEMU_LD_PREFIX")):
    config.available_features.add("qemu-sve")
    # SME (the matrix extension) is in qemu 7.1 and later
    import re as _re, subprocess as _sp
    try:
        _v = _re.search(r"version (\d+)\.(\d+)", _sp.run(
            ["qemu-aarch64", "-version"], capture_output=True, text=True).stdout)
        if _v and (int(_v.group(1)), int(_v.group(2))) >= (7, 1):
            config.available_features.add("qemu-sme")
    except OSError:
        pass

# ODBC (the odbc unit): REQUIRES: odbc where the driver manager can be linked
# (Windows always; elsewhere unixODBC's libodbc, found in P3_ODBC_LIBDIR or the
# usual library directories), with %odbc-L the -L flag that finds it.
# REQUIRES: odbc-sqlite where the SQLite ODBC driver is installed too:
# %odbc-sqlite-driver is its file. (iODBC is not supported.)
def _find_odbc():
    if sys.platform == "win32":
        return "", True
    dirs = []
    if os.environ.get("P3_ODBC_LIBDIR"):
        dirs.append(os.environ["P3_ODBC_LIBDIR"])
    dirs += ["/usr/lib", "/usr/lib64", "/usr/local/lib", "/opt/homebrew/lib",
             "/usr/lib/x86_64-linux-gnu", "/usr/lib/aarch64-linux-gnu"]
    ext = "dylib" if sys.platform == "darwin" else "so"
    for d in dirs:
        if os.path.exists(os.path.join(d, "libodbc." + ext)):
            return d, True
    return "", False

_odbc_dir, _have_odbc = _find_odbc()
config.substitutions.append(("%odbc-L", ("-L" + _odbc_dir) if _odbc_dir else ""))
if _have_odbc:
    config.available_features.add("odbc")
    import glob
    _drivers = []
    for _d in ("/usr/lib/*/odbc", "/usr/lib/odbc", "/usr/lib64/odbc", "/usr/local/lib",
               "/opt/homebrew/lib", "/opt/homebrew/opt/sqliteodbc/lib"):
        _drivers += glob.glob(os.path.join(_d, "libsqlite3odbc*.so")) + \
                    glob.glob(os.path.join(_d, "libsqlite3odbc*.dylib"))
    if sys.platform != "win32" and _drivers:
        config.available_features.add("odbc-sqlite")
        config.substitutions.append(("%odbc-sqlite-driver", sorted(_drivers)[0]))

# %p3-runtime-lib: this build's runtime, for compilers not installed next
# to it (before %p3, which is a prefix of it).
config.substitutions.append(
    ("%p3-runtime-lib", os.path.join(config.p3_obj_root, "lib", "libpascalrt.a")))
# %p3-runtime-ir: this build's runtime as LLVM IR, which p3 inlines from
# at -O1 and up (before %p3-runtime-lib and %p3, prefixes of it). CMake
# builds it when this LLVM has clang and llvm-link; tests that need it say
# REQUIRES: runtime-ir.
runtime_ir = os.path.join(config.p3_obj_root, "lib", "pascal", "libpascalrt.ll")
if os.path.exists(runtime_ir):
    config.available_features.add("runtime-ir")
config.substitutions.insert(0, ("%p3-runtime-ir", runtime_ir))
# profile-runtime: LLVM's libraries have the profile runtime, which
# -fprofile-instr-generate links (not tried on Windows).
if sys.platform != "win32" and glob.glob(os.path.join(
        os.path.dirname(config.llvm_tools_dir), "lib", "clang", "*", "lib",
        "*", "libclang_rt.profile*.a")):
    config.available_features.add("profile-runtime")
config.substitutions.append(("%p3-unittests",
                             os.path.join(config.p3_tools_dir, "p3-unittests")))
# Always disable colors so output is stable when run from a terminal.
# P3_UNDER_TEST=<path> runs the suite with another compiler as %p3, e.g.
# the self-hosted one (SELFHOST.md): lit -sv build/tests/sema
p3_under_test = os.environ.get("P3_UNDER_TEST") or \
    os.path.join(config.p3_tools_dir, "p3")
# %p3 ignores project files, so a p3.json in a directory above the tree
# cannot change the tests; the project tests use %p3-project.
# What only the C++ p3 has (the profile options) says REQUIRES: cxx-p3.
if not os.environ.get("P3_UNDER_TEST"):
    config.available_features.add("cxx-p3")
config.p3_under_test = p3_under_test + " -fdiagnostics-color=never --no-project"
# The language server (tests/lsp): P3_LSP_UNDER_TEST=<path> runs the
# transcripts against another server, as P3_UNDER_TEST does for the compiler.
p3_lsp_under_test = os.environ.get("P3_LSP_UNDER_TEST") or \
    os.path.join(config.p3_tools_dir, "p3-lsp")
config.substitutions.append(("%lsp-session", '"%s" "%s" "%s"' % (
    sys.executable.replace("\\", "/"),
    os.path.join(os.path.dirname(__file__), "lsp", "lsp-session.py").replace("\\", "/"),
    p3_lsp_under_test.replace("\\", "/"))))
config.substitutions.append(("%lsp-coverage", '"%s" "%s" "%s"' % (
    sys.executable.replace("\\", "/"),
    os.path.join(os.path.dirname(__file__), "lsp", "coverage.py").replace("\\", "/"),
    p3_lsp_under_test.replace("\\", "/"))))
config.substitutions.append(("%lsp-apply", '"%s" "%s"' % (
    sys.executable.replace("\\", "/"),
    os.path.join(os.path.dirname(__file__), "lsp", "apply-edits.py").replace("\\", "/"))))
config.substitutions.append(("%lsp-server", p3_lsp_under_test.replace("\\", "/")))
if os.path.exists(p3_lsp_under_test) or os.path.exists(p3_lsp_under_test + ".exe"):
    config.available_features.add("lsp")
# %p3-exe: the compiler's own path (before %p3, a prefix of it), for a test that copies it.
config.substitutions.insert(0, ("%p3-exe", p3_under_test))
config.substitutions.append(("%p3-project", p3_under_test + " -fdiagnostics-color=never"))
config.substitutions.append(("%p3", p3_under_test + " -fdiagnostics-color=never --no-project"))
# The tools and runtime p3 uses, if set.
for var in ("P3_RUNTIME_LIB", "P3_RUNTIME_IR", "P3_CC", "P3_UNIT_DIR", "P3_LSP_COMPILER"):
    if os.environ.get(var):
        config.environment[var] = os.environ[var]
# p3 verify keeps its answers: the tests' own, none from an earlier run.
config.environment["P3_CACHE_DIR"] = os.path.join(config.test_exec_root, "p3-cache")
shutil.rmtree(config.environment["P3_CACHE_DIR"], ignore_errors=True)
# lit runs as many tests at once as there are processors: p3 verify's solvers
# one after another in each, or they run out of time (tests/verify/jobs.test
# asks for more).
config.environment["P3_VERIFY_JOBS"] = "1"
# This build's unit library, whichever compiler is under test (a self-hosted
# one built by a test does not sit next to it).
config.environment.setdefault("P3_UNIT_DIR", os.path.join(config.p3_obj_root, "lib", "pascal"))

import shutil
# A C compiler and `ar`, for the tests that build a C library to call
# (REQUIRES: cc; %cc is the compiler): P3_CC, as the driver uses, or cc.
_cc = os.environ.get("P3_CC") or shutil.which("cc")
if _cc and shutil.which("ar"):
    config.available_features.add("cc")
    config.substitutions.append(("%cc", '"%s"' % _cc))

# Windows: the runtime built for MinGW-w64 x86-64 (P3_CROSS_TARGETS), so
# that p3 links Windows programs (REQUIRES: windows-runtime).
if os.path.exists(os.path.join(config.p3_obj_root, "lib", "x86_64-w64-mingw32",
                               "msvcrt", "libpascalrt.a")):
    config.available_features.add("windows-runtime")
# The same for 32-bit x86 (REQUIRES: windows-runtime-i386), and programs that
# run where Windows is the host or P3_WINE names Wine (REQUIRES: run-i386;
# %run-i386). In CI utils/windows-bundle.py takes them to the windows job.
if os.path.exists(os.path.join(config.p3_obj_root, "lib", "i686-w64-mingw32",
                               "msvcrt", "libpascalrt.a")):
    config.available_features.add("windows-runtime-i386")
    if sys.platform == "win32":
        config.available_features.add("run-i386")
        config.substitutions.append(("%run-i386", ""))
    elif os.environ.get("P3_WINE"):
        config.available_features.add("run-i386")
        for name in ("WINEPREFIX", "HOME"):
            if name in os.environ:
                config.environment[name] = os.environ[name]
        config.substitutions.append(
            ("%run-i386", 'env WINEDEBUG=-all "%s"' % os.environ["P3_WINE"]))
import shutil
# A clang driver, with which p3 has lld write a .pdb when it links a Windows
# program from another host (--debug-format=codeview).
if shutil.which("clang-23") or shutil.which("clang"):
    config.available_features.add("clang")
# lld, which that clang needs for it (a separate formula in Homebrew).
if shutil.which("ld.lld", path=os.pathsep.join(
        [config.llvm_tools_dir, os.environ.get("PATH", "")])):
    config.available_features.add("lld")
# llvm-pdbutil, which reads the .pdb files (--debug-format=codeview).
if shutil.which("llvm-pdbutil", path=os.pathsep.join(
        [config.llvm_tools_dir, os.environ.get("PATH", "")])):
    config.available_features.add("llvm-pdbutil")

# On macOS the LLVM tools directory put on PATH above usually holds a
# Homebrew clang, which p3's driver may pick for linking. Its config
# file pins an SDK (-isysroot) that need not match the installed Command
# Line Tools, and it ignores SDKROOT, so links fail (`library not found for
# -lm`). Link with the system C compiler instead, unless P3_CC is set.
if sys.platform == "darwin" and not os.environ.get("P3_CC"):
    if os.access("/usr/bin/cc", os.X_OK):
        config.environment["P3_CC"] = "/usr/bin/cc"
    else:
        lit_config.warning("no /usr/bin/cc to link with; set P3_CC")

# The SMT solvers of the verification tests (tests/verify): each is a feature,
# so those tests are skipped where it is not installed.
for solver in ("z3", "cvc5"):
    if shutil.which(solver):
        config.available_features.add(solver)
