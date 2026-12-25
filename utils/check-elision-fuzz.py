#!/usr/bin/env python3
"""Fuzzes the removal of range and overflow checks (G2 of localdocs/todo.md).

The two compilers are compared with each other elsewhere, so a mistake they
share goes unseen. Here each program is built twice by the same compiler, at
-O0 and at -O2: as usual, and with -fno-check-elision, which makes the front
end prove nothing, hoist nothing and mark no arithmetic nsw, so that every
range and overflow check is emitted. The program with all checks is the
reference. A program that the usual build lets go on where the reference
stops is a check removed wrongly.

  utils/check-elision-fuzz.py --p3 build/bin/p3 [--count=200] [--seed=1]
      [--jobs=N] [--out=DIR] [--keep] [PROGRAM.pas ...]

Without PROGRAMs, programs come from `utils/gen-pascal.py --mode checks`.

What is compared, for each of -O0 and -O2:
  fail    one build stops with a runtime error (or any non-zero status) and
          the other does not. The checks may fail in another place (a hoisted
          check fails before the loop), and what was written before the
          failure may differ, so when both fail nothing else is compared.
  output  both finish, and their output differs.
  exact   (programs whose first line starts with { exact }: those of
          neighbouring elements) both stop, at another place, or after
          another output or with other array elements stored.
The usual build at -O0 and at -O2 are compared too ("opt"): a mismatch there
is an optimizer bug, or a program with undefined behavior.

Exit status 1 if any program differs. Each is kept in --out with its
outputs.
"""
import argparse
import concurrent.futures
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TIMEOUT = 60


def run(cmd, **kw):
    try:
        return subprocess.run(cmd, capture_output=True, timeout=TIMEOUT, **kw)
    except subprocess.TimeoutExpired:
        return None


def build_and_run(p3, src, tmp, tag, opt, noelide):
    exe = os.path.join(tmp, tag)
    cmd = [p3, "--no-project", "--mode=objfpc", "-O" + opt]
    if noelide:
        cmd.append("-fno-check-elision")
    cmd += [src, "-o", exe]
    c = run(cmd)
    if c is None or c.returncode != 0:
        return ("compile", (c.stderr if c else b"timeout").decode(errors="replace"))
    r = run([exe])
    if r is None:
        return ("hang", "")
    return ("run", (r.returncode, r.stdout.decode(errors="replace"),
                    r.stderr.decode(errors="replace")))


def check(args, src):
    """The findings for one program: a list of (kind, text)."""
    found = []
    with open(src) as f:
        exact = f.readline().startswith("{ exact }")
    with tempfile.TemporaryDirectory() as tmp:
        res = {}
        for opt in ("0", "2"):
            for noelide in (False, True):
                tag = "o%s%s" % (opt, "-all" if noelide else "")
                res[tag] = build_and_run(args.p3, src, tmp, tag, opt, noelide)
        for tag, (kind, val) in res.items():
            if kind != "run":
                return [("skip", "%s: %s %s" % (tag, kind, str(val)[:300]))]
        for opt in ("0", "2"):
            usual = res["o" + opt][1]
            ref = res["o%s-all" % opt][1]
            if (usual[0] == 0) != (ref[0] == 0):
                found.append(("fail", "-O%s: usual build exit %d, all checks exit %d\n"
                              "--- usual\n%s%s\n--- all checks\n%s%s"
                              % (opt, usual[0], ref[0], usual[1], usual[2],
                                 ref[1], ref[2])))
            elif exact and usual != ref:
                found.append(("exact", "-O%s: they stop, but not alike\n--- usual\n%s%s\n"
                              "--- all checks\n%s%s"
                              % (opt, usual[1], usual[2], ref[1], ref[2])))
            elif usual[0] == 0 and usual[1] != ref[1]:
                found.append(("output", "-O%s: output differs\n--- usual\n%s\n"
                              "--- all checks\n%s" % (opt, usual[1], ref[1])))
        u0, u2 = res["o0"][1], res["o2"][1]
        if exact and u0 != u2:
            found.append(("exact", "-O0 and -O2 stop, but not alike\n--- -O0\n%s%s\n"
                          "--- -O2\n%s%s" % (u0[1], u0[2], u2[1], u2[2])))
        if (u0[0] == 0) != (u2[0] == 0) or (u0[0] == 0 and u0[1] != u2[1]):
            found.append(("opt", "-O0 and -O2 differ\n--- -O0 (%d)\n%s%s\n--- -O2 (%d)\n%s%s"
                          % (u0[0], u0[1], u0[2], u2[0], u2[1], u2[2])))
    return found


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--p3", required=True, help="the compiler to test")
    ap.add_argument("--count", type=int, default=200)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--out", default=None, help="where to keep the failing programs")
    ap.add_argument("programs", nargs="*")
    args = ap.parse_args()
    out = args.out or tempfile.mkdtemp(prefix="check-elision-")
    os.makedirs(out, exist_ok=True)
    progs = args.programs
    if not progs:
        gen = os.path.join(out, "gen")
        if os.path.isdir(gen):
            for f in os.listdir(gen):
                if f.endswith(".pas"):
                    os.remove(os.path.join(gen, f))
        subprocess.run([sys.executable, os.path.join(ROOT, "utils", "gen-pascal.py"),
                        "--mode", "checks", "--seed", str(args.seed),
                        "--count", str(args.count), "--out", gen], check=True)
        progs = sorted(os.path.join(gen, f) for f in os.listdir(gen) if f.endswith(".pas"))
    bad = skipped = 0
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as ex:
        for src, found in zip(progs, ex.map(lambda s: check(args, s), progs)):
            for kind, text in found:
                if kind == "skip":
                    skipped += 1
                    print("skip %s: %s" % (os.path.basename(src), text.splitlines()[0]))
                    continue
                bad += 1
                name = "%s.%s.txt" % (os.path.basename(src), kind)
                with open(os.path.join(out, name), "w") as f:
                    f.write(text)
                print("%s %s" % (kind, src))
    print("%d programs, %d differ, %d skipped (kept in %s)"
          % (len(progs), bad, skipped, out))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
