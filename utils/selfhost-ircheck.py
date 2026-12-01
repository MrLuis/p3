#!/usr/bin/env python3
"""The parts of the check of selfhost/pcir.pas against LLVM (SH3) that need
more than selfhost/tests/ircheck.pas itself.

  utils/selfhost-ircheck.py coverage
      Fails if pcir's interface has a routine or an operation table that
      ircheck.pas neither uses nor lists as out of its reach, so that new
      kinds of IR cannot be added without the check hearing of them.

  utils/selfhost-ircheck.py reprint --compiler <p3-self> --check <ircheck> \\
      [--modes=tp,objfpc] [--extra="-g"] PATH...
      Compiles every PATH (files, or directories searched for *.pas) with
      the self-hosted compiler at -O0 in each mode and has ircheck read the
      modules back: LLVM must print what pcir wrote. Inputs that do not
      compile are skipped (many are for one mode, or are meant to fail),
      but an internal compiler error fails, and so does a run in which
      fewer than --min modules were written.

The exit status is 1 on any failure.
"""
import argparse, concurrent.futures, os, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PCIR = os.path.join(ROOT, "selfhost", "pcir.pas")
IRCHECK = os.path.join(ROOT, "selfhost", "tests", "ircheck.pas")
EXEMPT_LISTS = ("irCheckOnlyReprint", "irCheckNotPrinted")

# a comment or a string, whichever starts first
TOKENS = re.compile(r"(?P<comment>\{[^}]*\}|//[^\n]*)|(?P<string>'(?:[^'\n]|'')*')")

def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()

def words(text):
    return {w.lower() for w in re.findall(r"[A-Za-z_]\w*", text)}

def split(source):
    """The code without comments and strings, and the comments."""
    comments = []
    def drop(m):
        if m.group("comment"):
            comments.append(m.group("comment"))
        return " "
    return TOKENS.sub(drop, source), comments

def coverage(args):
    interface = split(read(PCIR))[0].split("implementation")[0]
    routines = re.findall(r"^(?:function|procedure)\s+(ir\w+)", interface, re.M)
    tables = re.findall(r"^\s+(ir\w+)\s*:\s*array", interface, re.M)
    # a field of a record is indented too: the tables come before 'type'
    tables = [t for t in tables if re.search(r"\b%s\b[^;]*=" % t, interface)]
    if not routines or not tables:
        print("cannot find pcir's routines and tables in " + PCIR)
        return 1
    code, comments = split(read(IRCHECK))
    used = words(code)
    exempt = {}
    for c in comments:
        for name in EXEMPT_LISTS:
            for m in re.finditer(r"\b%s:((?:\s+ir\w+)+)" % name, c):
                for routine in m.group(1).split():
                    exempt[routine.lower()] = name
    problems = []
    for r in routines:
        if r.lower() not in used and r.lower() not in exempt:
            problems.append("routine %s is not checked" % r)
    for t in tables:
        if t.lower() not in used:
            problems.append("table %s is not checked" % t)
    known = {r.lower() for r in routines}
    for r in sorted(exempt):
        if r not in known:
            problems.append("%s lists %s, which pcir does not have" % (exempt[r], r))
    for p in problems:
        print(p)
    if problems:
        print("Add cases to selfhost/tests/ircheck.pas, or list the routine "
              "there with the reason it cannot be checked.")
        return 1
    print("%d routines and %d tables covered" % (len(routines), len(tables)))
    return 0

def sources(paths):
    for p in paths:
        if os.path.isdir(p):
            for root, dirs, files in os.walk(p):
                dirs.sort()
                for f in sorted(files):
                    if f.endswith(".pas"):
                        yield os.path.join(root, f)
        else:
            yield p

def reprint(args):
    jobs = [(p, m) for p in sources(args.paths) for m in args.modes.split(",")]
    failed = False
    with tempfile.TemporaryDirectory() as work:
        def compile_one(numbered):
            i, (path, mode) = numbered
            out = os.path.join(work, "%d.ll" % i)
            cmd = [args.compiler, "--mode=" + mode, "--emit-llvm", "-O0",
                   "-fdiagnostics-color=never", "-o", out] + args.extra.split()
            try:
                r = subprocess.run(cmd + [path], capture_output=True, timeout=300)
            except subprocess.TimeoutExpired:
                return None, "%s (--mode=%s): timeout" % (path, mode)
            if b"internal compiler error" in r.stderr:
                return None, "%s (--mode=%s):\n%s" % (
                    path, mode, r.stderr.decode(errors="replace")[-2000:])
            return (out, path, mode) if r.returncode == 0 else None, None
        with concurrent.futures.ThreadPoolExecutor(args.jobs) as ex:
            results = list(ex.map(compile_one, enumerate(jobs)))
        modules = [m for m, _ in results if m]
        for _, error in results:
            if error:
                print("FAILED " + error)
                failed = True
        names = {out: "%s (--mode=%s)" % (path, mode) for out, path, mode in modules}
        for start in range(0, len(modules), 100):
            batch = [m[0] for m in modules[start:start + 100]]
            r = subprocess.run([args.check, "--reprint"] + batch, capture_output=True)
            if r.returncode != 0:
                text = (r.stdout + r.stderr).decode(errors="replace")
                for out in batch:
                    text = text.replace("DIFF in %s:" % out, "DIFF in %s:" % names[out])
                    text = text.replace("DIFF in %s\n" % out, "DIFF in %s\n" % names[out])
                print(text[-6000:])
                failed = True
    print("%d runs, %d modules read back%s" %
          (len(jobs), len(modules), ", with failures" if failed else ", none differ"))
    if len(modules) < args.min:
        print("fewer than %d modules: the inputs were not compiled" % args.min)
        failed = True
    return 1 if failed else 0

def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="command", required=True)
    sub.add_parser("coverage").set_defaults(run=coverage)
    p = sub.add_parser("reprint")
    p.add_argument("--compiler", required=True)
    p.add_argument("--check", required=True)
    p.add_argument("--modes", default="tp,objfpc")
    p.add_argument("--extra", default="", help="more options, e.g. '-g'")
    p.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    p.add_argument("--min", type=int, default=1)
    p.add_argument("paths", nargs="+")
    p.set_defaults(run=reprint)
    args = ap.parse_args()
    return args.run(args)

if __name__ == "__main__":
    sys.exit(main())
