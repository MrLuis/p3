#!/usr/bin/env python3
"""Builds the self-hosted compiler with AddressSanitizer, to check its own use
of memory.

p3 has no sanitizer option, so this goes through LLVM IR: p3 writes the
compiler's IR, opt marks every function for instrumentation, and clang
instruments and links it with an instrumented runtime. The compiler is built
with -dP3_CHECKED_ARENA (selfhost/pcutil.pas): each arena block is then its
own heap allocation. Without that the arena's blocks lie side by side in large
chunks, and running past one goes unnoticed.

The optimizer (libp3LatePasses.a) and libLLVM are not instrumented.

Usage, after `ninja p3 p3LatePasses rtl`:
  utils/selfhost-asan.py --build build [--llvm-config llvm-config-23]
writes <build>/bin/p3-self-asan, next to p3, so that it finds the same runtime
and unit library for the programs it compiles. Run it with
ASAN_OPTIONS=detect_leaks=0: the compiler does not free its memory.
"""
import argparse, os, shlex, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RUNTIME = ("io", "sys", "ansi", "format", "async")


def run(cmd):
    r = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        sys.exit("selfhost-asan: failed (%d): %s\n%s%s" %
                 (r.returncode, " ".join(cmd), r.stdout, r.stderr))
    return r.stdout


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--build", required=True, help="the CMake build directory")
    ap.add_argument("--llvm-config", default="llvm-config-23")
    args = ap.parse_args()
    build = os.path.abspath(args.build)

    def llvm(*what):
        return run([args.llvm_config, *what]).strip()

    bindir = llvm("--bindir")
    clang = os.path.join(bindir, "clang")
    opt = os.path.join(bindir, "opt")
    p3 = os.path.join(build, "bin", "p3")
    with open(os.path.join(build, "selfhost", "flags.txt")) as f:
        flags = shlex.split(f.read())

    work = os.path.join(build, "selfhost-asan")
    os.makedirs(work, exist_ok=True)
    ir = os.path.join(work, "p3.ll")
    marked = os.path.join(work, "p3-marked.ll")
    # The runtime's IR is left out (-fno-inline-runtime): the instrumented
    # library below provides the functions.
    run([p3, "--no-project", "--mode=tp", "-dP3_CHECKED_ARENA", *flags,
         "-I", "selfhost", "-O1", "-fno-inline-runtime", "--emit-llvm",
         "-o", ir, os.path.join("selfhost", "p3.pas")])
    run([opt, "-passes=forceattrs", "-force-attribute=sanitize_address", "-S",
         ir, "-o", marked])
    objs = [os.path.join(work, "p3.o")]
    # Every local variable is instrumented. To the ones it leaves alone,
    # LLVM's pass assumes a parameter's store is the first one, and moves it
    # above its own setup code. In IR that p3 has optimized, it jumped over an
    # earlier store to the same variable, and the compiler built from it gave
    # wrong answers (pcctime's scanIdentifiers).
    every_local = []
    for option in ("-asan-use-stack-safety=0", "-asan-skip-promotable-allocas=0"):
        every_local += ["-mllvm", option]
    run([clang, "-O1", "-g", "-fsanitize=address", *every_local,
         "-Wno-override-module", "-c", marked, "-o", objs[0]])
    sanitize = ["-fsanitize=address,undefined", "-fno-sanitize-recover=all"]
    extra = ["-D_DARWIN_C_SOURCE"] if sys.platform == "darwin" else []
    for name in RUNTIME:
        objs.append(os.path.join(work, name + ".o"))
        run([clang, "-std=gnu11", "-O1", "-g", "-fPIC", *sanitize, *extra,
             "-I", os.path.join("runtime", "include"),
             "-c", os.path.join("runtime", name + ".c"), "-o", objs[-1]])

    out = os.path.join(build, "bin", "p3-self-asan")
    link = [f for f in flags if f.startswith("-L") or f.startswith("-l")]
    run([clang, *sanitize, *objs, *link, "-lpthread", "-lm", "-o", out])
    print("selfhost-asan: wrote " + out)


if __name__ == "__main__":
    main()
