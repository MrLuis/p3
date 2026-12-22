#!/usr/bin/env python3
"""Random programs with pruning (R3 of localdocs/todo.md), after Rattle's
generator: it knows nothing of scopes or types. Each statement is a line made
from small pools of names and operators, so most programs are wrong. The
compiler's errors say which lines it refuses; those lines are blanked, the
rest is checked again, and so on until the program compiles. Then it is run
by several builds that must agree.

  utils/random-programs.py --p3 build/bin/p3 [--self build/bin/p3-self]
      [--fpc fpc] [--count=100] [--seed=1] [--jobs=N] [--out=DIR] [--keep]
      [--show-stats] [--audit]

What is built, for each program that survives pruning:
  p3 -O0 (the reference), p3 -O2, p3 -O2 -fno-check-elision, the self-hosted
  compiler at -O0 (--self), and Free Pascal with range and overflow checks
  (--fpc). The self-hosted compiler must also accept the pruned program.

--audit (needs z3 or cvc5): each program is also given to `p3 verify
--write-proofs`, built with `--audit-proofs` and run (with --self, by both
compilers). The proofs are what the verifier believes about the program, the
run is what happens: a check that was proved and fails is a bug in the
verifier, its encoder or docs/verification-semantics.md. More findings:
  proof   a proved check failed at run time ("proof violated")
  proofs  the two compilers wrote different lists of proofs
  (and `fail`/`output`/`accept` as above, for the audit builds)
The programs have no contracts, so the verifier proves only what holds for
every value: guarded indices, `mod`, `sqr`, products of small values. In this
mode the main block is a procedure (the verifier does not follow the
statements of a program), routines hand their result to a global instead of
writing it, the statements `p3 verify` does not follow are blanked, and the
globals start at the edges of longint and int64, where a wrong proof shows.
(Checked once by planting a bug in the encoder: a check widened to twice the
type's range was found in 45 of 600 programs.)

Every routine writes a number (its result, or a sum of its variables) so a
wrong path shows in the output. What is compared with the reference:
  fail    one build stops (non-zero status or a hang) and the other does not
  output  both finish and write different text
  accept  the self-hosted compiler or Free Pascal does not accept the program
          that p3 accepted
When both stop, nothing else is compared: the checks may fail in another
place. Free Pascal is compared only when the reference finishes, since its
integer arithmetic is wider than p3's (verification-semantics.md, T4).

A line may end in `// twin: TEXT`: Free Pascal then gets TEXT in place of the
line (for what it spells differently). p3 and the self-hosted compiler ignore
the comment.

Programs are objfpc programs with fixed declarations; routines call only
routines with a lower number, loops are bounded by constants and their control
variables are never assigned, so every program stops. A program that does not
stop, or that fails at run time, is part of the behaviour. Free Pascal refuses
at compile time a constant out of range or a division by a constant zero, which
p3 accepts and fails on at run time; those programs are not compared with it. Mutant number I of
seed S is always the same.

With --fpc the summary also says how many programs Free Pascal compared, how many it
refused at compile time and how many were not compared (p3 -O0 stopped).

Exit status 1 if any program differs. Each is kept in --out: NAME.pas (pruned),
NAME.KIND.txt (what each build did).
"""
import argparse
import concurrent.futures
import os
import random
import re
import subprocess
import sys
import tempfile
import threading

TIMEOUT = 20
VERIFY_TIMEOUT = 300  # (the solver is asked for each check)
AUDIT = {"programs": 0, "with_proofs": 0, "proofs": 0, "unverified": 0}
AUDIT_LOCK = threading.Lock()
# --fpc: what became of each program that p3 -O0 ran to the end
FPC = {"compared": 0, "refused": 0}
MAX_PASSES = 40

GLOBAL_INTS = ["i0", "i1", "j0", "j1", "b0"]
GLOBAL_OTHER = ["c0", "s0", "g0", "g1", "t0", "d0"]
INT_LITS = [0, 1, 2, 3, 4, 5, 7, 10, 20, 100, 255, 1000, 65535, 2147483647]
SMALL_LITS = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
BINOPS = ["+", "-", "*", "and", "or", "xor"]
RELOPS = ["=", "<>", "<", "<=", ">", ">="]
# --audit: where a wrong proof shows (the edges of longint and int64)
EDGE32 = ["0", "1", "-1", "2147483647", "(-2147483647 - 1)", "65535", "46341",
          "-46341", "100000", "2147483646", "-2147483647"]
EDGE64 = ["0", "1", "-1", "4294967296", "-4294967296", "9223372036854775807",
          "(-9223372036854775807 - 1)", "3037000500", "2147483648"]
PROTECTED = "{p}"  # marker of lines whose refusal discards the program

HEADER = """program rp;
type
  TR = record a, b: longint; end;
  TE = (e0, e1, e2, e3);
  TD = 0..9;
var
  i0, i1, k0, w0: longint;
  j0, j1: int64;
  b0: byte;
  c0: char;
  s0: ansistring;
  g0, g1: boolean;
  a0: array[0..7] of longint;
  r0: TR;
  t0: TD;
  d0: TE;
"""


class Gen:
    def __init__(self, rng, audit=False):
        self.r = rng
        # --audit: a routine hands its result to a global instead of writing
        # it, and `writeln` statements become assignments: p3 verify does not
        # follow a call of writeln, and a routine that has one proves nothing
        self.audit = audit
        self.lines = []  # (text, protected)
        self.routines = []  # (name, is_function, nparams, [param names])
        self.names = []  # names of every routine's locals, for out-of-scope uses
        self.locals = []
        # Most programs are guarded so that they finish; the rest may fail.
        self.safe = rng.random() < 0.8
        self.k = "k"  # the loop variables of the routine (or of the main block)
        self.w = "w"

    def emit(self, s, protected=False):
        self.lines.append((s, protected))

    # --- names: from the globals, the routine's own, rarely from elsewhere ---
    def name(self, ints_only=False):
        r = self.r
        k = r.random()
        if k < 0.04 and self.names:
            return r.choice(self.names)  # out of scope: refused, pruned
        pool = list(GLOBAL_INTS) + self.locals
        if not ints_only:
            pool += GLOBAL_OTHER
        return r.choice(pool)

    def lvalue(self):
        r = self.r
        k = r.random()
        if k < 0.12:
            return "a0[%s]" % self.index()
        if k < 0.2:
            return r.choice(["r0.a", "r0.b"])
        v = self.name(ints_only=self.safe)
        while self.safe and v in ("b0", "t0"):  # (a narrow variable: set by a guarded line)
            v = self.name(ints_only=True)
        return v

    def index(self):
        r = self.r
        e = self.expr(2)
        if self.safe or r.random() < 0.85:
            return "abs(%s) mod 8" % e
        return e

    # --- expressions: no types are tracked ---
    def literal(self):
        r = self.r
        if self.safe:
            return str(r.choice(SMALL_LITS if r.random() < 0.8 else INT_LITS[:11]))
        return str(r.choice(SMALL_LITS if r.random() < 0.7 else INT_LITS))

    def args(self, n, var_first):
        args = [self.expr(2) for _ in range(n)]
        if var_first and n:
            args[0] = self.name(ints_only=True)
        return args

    def call(self, depth):
        funcs = [x for x in self.routines if x[1]]
        if not funcs:
            return None
        name, _, n, _, var_first = self.r.choice(funcs)
        args = self.args(n, var_first)
        return "%s(%s)" % (name, ", ".join(args)) if n else name

    def expr(self, depth=0):
        r = self.r
        if depth > 2 or r.random() < 0.3:
            k = r.random()
            if k < 0.45:
                n = self.name()
                # (a narrow unsigned variable: Free Pascal does arithmetic on it in
                # its own width, where p3 widens to 32 bits signed, T2)
                return "longint(%s)" % n if n in ("b0", "t0") else n
            if k < 0.55:
                return "a0[%s]" % self.index()
            if k < 0.62:
                return r.choice(["r0.a", "r0.b", "length(s0)"])
            return self.literal()
        k = r.randrange(14)
        a = self.expr(depth + 1)
        b = self.expr(depth + 1)
        if k < 5:
            op = r.choice(BINOPS)
            if self.safe and op == "*":
                return "((%s mod 100) * (%s mod 100))" % (a, b)
            return "(%s %s %s)" % (a, op, b)
        if k == 5:
            return "(%s div (abs(%s) mod 5 + 1))" % (a, b)
        if k == 6:
            return "(%s mod (abs(%s) mod 5 + 1))" % (a, b)
        if k == 7 and not self.safe:
            return "(%s %s %s)" % (a, r.choice(["div", "mod"]), b)  # may be zero
        if k == 8:
            return "abs(%s)" % a
        if k == 9:
            return "sqr(%s mod 1000)" % a if self.safe else "sqr(%s)" % a
        if k == 10:
            return "ord(%s)" % self.cond(depth + 1)
        if k == 11:
            return "(%s + 1)" % a  # (succ and pred check the narrow type in Free Pascal)
        if k == 12:
            return "(%s - 1)" % a
        if self.audit:
            # (only here: Free Pascal differs from p3 on a shift count past the
            # width, and on narrow `not`; the proofs are checked against p3)
            kind = r.randrange(7)
            if kind == 0:
                return "(%s shl %d)" % (a, r.choice([0, 1, 7, 31, 32, 33, 63, 64]))
            if kind == 1:
                return "(%s shr %d)" % (a, r.choice([0, 1, 7, 31, 32, 33, 63, 64]))
            if kind == 2:
                return "(%s shl (abs(%s) mod 70))" % (a, b)
            if kind == 3:
                return "(%s shr (abs(%s) mod 70))" % (a, b)
            if kind == 4:
                return "(not %s)" % a
            if kind == 5:
                return "%s(%s)" % (r.choice(["longint", "int64", "byte", "word", "shortint", "cardinal"]), a)
        return a  # (no calls inside expressions: the order of their output is not defined)

    def cond(self, depth=0):
        r = self.r
        k = r.randrange(6)
        if k < 3 or depth > 2:
            return "(%s %s %s)" % (self.expr(depth + 1), r.choice(RELOPS),
                                   self.expr(depth + 1))
        if k == 3:
            return "(not %s)" % self.cond(depth + 1)
        if k == 4:
            return "(%s %s %s)" % (self.cond(depth + 1), r.choice(["and", "or"]),
                                   self.cond(depth + 1))
        return r.choice(["g0", "g1"])

    # --- statements: one line each ---
    def assign(self):
        r = self.r
        v = self.lvalue()
        k = r.randrange(5)
        if k == 0:
            return "%s := %s + %s;" % (v, v, self.expr(1))
        if k == 1:
            return "inc(%s, %s);" % (v, self.expr(2))
        if k == 2:
            return "dec(%s);" % v
        return "%s := %s;" % (v, self.expr())

    def statement(self):
        r = self.r
        k = r.randrange(24)
        if k >= 22:
            c = self.call(1)
            return "%s := %s;" % (self.lvalue(), c) if c else self.assign()
        if k < 5:
            return self.assign()
        if k == 5:
            return "if %s then %s else %s" % (self.cond(), self.assign().rstrip(";"),
                                                  self.assign())
        if k == 6:
            return "if %s then begin %s %s end;" % (self.cond(), self.assign(),
                                                      self.assign())
        if k == 7:
            return "for %s := 0 to %d do %s" % (self.k, r.randrange(5), self.assign())
        if k == 8:
            return "for %s := %d downto 0 do begin %s %s end;" % (
                self.k, r.randrange(5), self.assign(), self.assign())
        if k == 9:
            w = self.w
            return "%s := 0; while %s < %d do begin inc(%s); %s end;" % (
                w, w, r.randrange(5), w, self.assign())
        if k == 10:
            w = self.w
            return "%s := 0; repeat inc(%s); %s until %s >= %d;" % (
                w, w, self.assign(), w, r.randrange(1, 5))
        if k == 11:
            return "case %s of 0: %s 1, 2: %s else %s end;" % (
                self.expr(1), self.assign(), self.assign(), self.assign())
        if k == 12:
            if self.audit:
                return "j0 := %s;" % self.expr()
            return "writeln('s ', %s);" % self.expr()
        if k == 13:
            return "s0 := s0 + chr(65 + abs(%s) mod 26);" % self.expr(1)
        if k == 14:
            return "if length(s0) > 0 then c0 := s0[1 + abs(%s) mod length(s0)];" % self.expr(1)
        if k == 15:
            v = self.name()
            c = self.cond()
            a, b = self.expr(1), self.expr(1)
            return ("%s := if %s then %s else %s; // twin: if %s then %s := %s else %s := %s;"
                    % (v, c, a, b, c, v, a, v, b))
        if k == 16:
            procs = [x for x in self.routines if not x[1]]
            if procs:
                name, _, n, _, var_first = r.choice(procs)
                args = self.args(n, var_first)
                return "%s(%s);" % (name, ", ".join(args))
            return self.assign()
        if k == 17:
            return "%s := %s;" % (r.choice(["g0", "g1"]), self.cond())
        if k == 18:
            if self.safe:
                return "d0 := TE(abs(%s) mod 4);" % self.expr(1)
            return "d0 := %s(d0);" % r.choice(["succ", "pred"])
        if k == 19:
            e = self.expr(1)
            return "t0 := abs(%s) mod 10;" % e if self.safe else "t0 := %s;" % e
        if k == 20:
            e = self.expr(1)
            return "b0 := abs(%s) mod 256;" % e if self.safe else "b0 := %s;" % e
        e = self.expr(2)
        return "j0 := (j0 * (%s mod 100)) mod 100000;" % e if self.safe else "j0 := j0 * %s;" % e

    # --- routines ---
    def routine(self, num):
        r = self.r
        is_func = r.random() < 0.6
        nparams = r.randrange(0, 3)
        name = ("f%d" if is_func else "p%d") % num
        params = ["q%d_%d" % (num, i) for i in range(nparams)]
        var_param = r.random() < 0.3 and nparams > 0
        decl = "; ".join(("var " if (var_param and i == 0) else "") + p + ": longint"
                         for i, p in enumerate(params))
        head = ("function %s(%s): longint;" if is_func else "procedure %s(%s);") % (
            name, decl)
        if nparams == 0:
            head = head.replace("()", "")
        self.emit(head, True)
        locs = ["l%d_%d" % (num, i) for i in range(3)]
        self.emit("var %s, k, w: longint;" % ", ".join(locs), True)
        self.emit("begin", True)
        self.emit("%s; k := 0; w := 0;" % "; ".join("%s := %d" % (l, i)
                                                      for i, l in enumerate(locs)), True)
        if nparams:
            self.emit("%s := %s;" % (locs[0], params[0]) if not var_param else
                      "%s := %s;" % (locs[0], params[0]), True)
        self.locals = locs + params
        # the reads of k and w are fine; they are never assigned by a statement
        self.names = [x for x in self.names if x not in self.locals]
        for _ in range(r.randrange(4, 12)):
            self.emit(self.statement())
        total = " + ".join(locs + params)
        if is_func:
            self.emit("Result := %s;" % total, True)
            self.emit("j1 := Result;" if self.audit else
                      "writeln('%s ', Result);" % name, True)
        else:
            self.emit("j1 := %s;" % total if self.audit else
                      "writeln('%s ', %s);" % (name, total), True)
        self.emit("end;", True)
        self.routines.append((name, is_func, nparams, params, var_param))
        self.names += locs

    def program(self, nroutines):
        for text in HEADER.rstrip("\n").split("\n"):
            self.emit(text, True)
        for n in range(1, nroutines + 1):
            self.routine(n)
        self.locals = []
        self.names = []
        self.k, self.w = "k0", "w0"  # (globals, in the main block)
        if self.audit:
            # the statements of the main block go in a procedure: p3 verify
            # does not follow the statements of a program, and that is where
            # the values get large
            self.emit("procedure m0;", True)
            self.emit("begin", True)
            for _ in range(self.r.randrange(8, 24)):
                self.emit(self.statement())
            self.emit("end;", True)
        self.emit("begin", True)
        if self.audit:
            # what a proof must hold for: the values where arithmetic breaks
            r = self.r
            self.emit("i0 := %s; i1 := %s; k0 := 0; w0 := 0; j0 := %s; j1 := %s; b0 := 0;"
                      % (r.choice(EDGE32), r.choice(EDGE32), r.choice(EDGE64),
                         r.choice(EDGE64)), True)
        else:
            self.emit("i0 := 3; i1 := 5; k0 := 0; w0 := 0; j0 := 0; j1 := 1; b0 := 0;", True)
        self.emit("c0 := 'a'; s0 := 'x'; g0 := false; g1 := true; t0 := 0; d0 := e0;", True)
        self.emit("for k0 := 0 to 7 do a0[k0] := k0; r0.a := 1; r0.b := 2; k0 := 0;", True)
        if self.audit:
            self.emit("m0;", True)
        else:
            for _ in range(self.r.randrange(8, 24)):
                self.emit(self.statement())
        self.emit("writeln('end ', i0, ' ', i1, ' ', j0, ' ', j1, ' ', b0, ' ', "
                  "ord(c0), ' ', length(s0), ' ', a0[0], ' ', a0[7], ' ', r0.a, ' ', r0.b);",
                  True)
        self.emit("end.", True)
        return self.lines


# --- running the compilers ---------------------------------------------------

def run(cmd, **kw):
    try:
        return subprocess.run(cmd, capture_output=True, timeout=TIMEOUT, **kw)
    except subprocess.TimeoutExpired:
        return None


ERR = re.compile(r"^.+?:(\d+):\d+: error:", re.M)  # (a Windows path has a colon)


def check_lines(p3, src):
    """The lines that p3 refuses (None: an error that no line explains)."""
    c = run([p3, "--no-project", "--mode=objfpc", "-fdiagnostics-color=never",
             "-ferror-limit=0", "--check", src])
    if c is None:
        return None
    text = c.stderr.decode(errors="replace")
    lines = {int(m.group(1)) for m in ERR.finditer(text)}
    if c.returncode != 0 and not lines:
        return None
    return lines


def prune(p3, lines, path):
    """Blanks the refused lines until the program compiles. Returns the text,
    or (None, why)."""
    texts = [t for t, _ in lines]
    prot = [p for _, p in lines]
    for _ in range(MAX_PASSES):
        with open(path, "w") as f:
            f.write("\n".join(texts) + "\n")
        bad = check_lines(p3, path)
        if bad is None:
            return None, "unexplained error"
        if not bad:
            return "\n".join(texts) + "\n", ""
        progress = False
        for n in bad:
            if n < 1 or n > len(texts) or prot[n - 1]:
                return None, "refused line %d (%s)" % (n, texts[n - 1] if 0 < n <= len(texts) else "?")
            if texts[n - 1] != "":
                texts[n - 1] = ""
                progress = True
        if not progress:
            return None, "no progress"
    return None, "too many passes"


UNKNOWN = re.compile(r"^.+?:\d+: unknown\s+(\S+): .*\(line (\d+)\)\s*$", re.M)


def verify_env(args):
    """The verifier's answers are kept apart from the user's."""
    env = dict(os.environ)
    env["P3_CACHE_DIR"] = os.path.join(args.cache_dir, "verify")
    return env


def prune_unverified(args, lines, text, path):
    """--audit: blanks the statements that p3 verify names as what it does not
    follow, until it follows every routine it can (or only protected lines
    are left). The text of the program."""
    texts = text.split("\n")
    prot = [p for _, p in lines]
    for _ in range(12):
        with open(path, "w") as f:
            f.write("\n".join(texts))
        try:
            v = subprocess.run([args.p3, "--mode=objfpc", "verify", "--timeout=3", path],
                               capture_output=True, timeout=VERIFY_TIMEOUT,
                               env=verify_env(args))
        except subprocess.TimeoutExpired:
            break
        bad = {int(m.group(2)) for m in UNKNOWN.finditer(v.stdout.decode(errors="replace"))}
        todo = [n for n in bad if 0 < n <= len(texts) and texts[n - 1] != ""
                and not prot[n - 1]]
        if not todo:
            break
        for n in todo:
            texts[n - 1] = ""
    return "\n".join(texts)


FPC_FOLDS = re.compile(r"while evaluating constants|Division by zero|Range check error|overloaded function|Internal error")
TWIN = re.compile(r"^(\s*).*//\s*twin:\s*(.*)$")


def fpc_source(text):
    out = []
    for line in text.split("\n"):
        m = TWIN.match(line)
        out.append(m.group(2) if m else line)
    return "\n".join(out)


def build_run(cmd, exe):
    c = run(cmd)
    if c is None or c.returncode != 0:
        why = "timeout" if c is None else (c.stdout + c.stderr).decode(errors="replace")
        return ("compile", why[:600])
    r = run([exe])
    if r is None:
        return ("hang", "")
    return ("run", (r.returncode, r.stdout.decode(errors="replace"),
                    r.stderr.decode(errors="replace")))


def stopped(res):
    return res[0] == "hang" or (res[0] == "run" and res[1][0] != 0)


def check(args, src):
    """The findings for the pruned program in src: [(kind, text)]. A
    ("stopped", "") is no finding: the reference stopped with an error."""
    found = []
    with tempfile.TemporaryDirectory() as tmp:
        builds = {}
        flags = ["--no-project", "--mode=objfpc"]
        for tag, comp, extra in (("p3-O0", args.p3, ["-O0"]),
                                 ("p3-O2", args.p3, ["-O2"]),
                                 ("p3-O2-all", args.p3, ["-O2", "-fno-check-elision"]),
                                 ("self-O0", args.self_, ["-O0"])):
            if not comp:
                continue
            exe = os.path.join(tmp, tag)
            builds[tag] = build_run([comp] + flags + extra + [src, "-o", exe], exe)
        if args.fpc and builds["p3-O0"][0] == "run" and not stopped(builds["p3-O0"]):
            d = os.path.join(tmp, "fpc")
            os.makedirs(d)
            fsrc = os.path.join(d, "rp.pas")
            with open(src) as f, open(fsrc, "w") as g:
                g.write(fpc_source(f.read()))
            exe = os.path.join(d, "rp")
            builds["fpc"] = build_run([args.fpc, "-Mobjfpc", "-Cr", "-Co", "-gl", "-v0",
                                       "-FU" + d, "-o" + exe, fsrc], exe)
        ref = builds["p3-O0"]
        if ref[0] == "compile":
            return [("skip", "p3 -O0: %s" % ref[1].splitlines()[0] if ref[1] else "p3 -O0")]
        if stopped(ref):
            found.append(("stopped", ""))
        if args.audit:
            found += audit(args, src, tmp, ref)
        for tag, res in builds.items():
            if tag == "p3-O0":
                continue
            if res[0] == "compile" and tag == "fpc" and FPC_FOLDS.search(res[1]):
                with AUDIT_LOCK:
                    FPC["refused"] += 1
                continue  # (what Free Pascal refuses and p3 only fails on at run time, or spells otherwise)
            if tag == "fpc" and res[0] != "compile":
                with AUDIT_LOCK:
                    FPC["compared"] += 1
            if res[0] == "compile":
                found.append(("accept", "%s does not build what p3 accepted:\n%s" % (tag, res[1])))
                continue
            if stopped(ref) != stopped(res):
                found.append(("fail", "%s: %s, p3 -O0: %s\n%s" % (
                    tag, show(res), show(ref), both(ref, res))))
            elif not stopped(ref) and ref[1][1] != res[1][1]:
                found.append(("output", "%s differs from p3 -O0\n%s" % (tag, both(ref, res))))
    return found


def audit(args, src, tmp, ref):
    """The findings of --audit for the program in src, built in tmp."""
    found = []
    sets = {}
    for tag, comp in (("p3", args.p3), ("self", args.self_)):
        if not comp:
            continue
        proofs = os.path.join(tmp, tag + ".proofs")
        try:
            v = subprocess.run([comp, "--mode=objfpc", "verify", "--timeout=3",
                                "--write-proofs=" + proofs, src],
                               capture_output=True, timeout=VERIFY_TIMEOUT,
                               env=verify_env(args))
        except subprocess.TimeoutExpired:
            v = None
        if v is None or not os.path.exists(proofs):
            with AUDIT_LOCK:
                AUDIT["unverified"] += 1
            continue
        with open(proofs) as f:
            sets[tag] = sorted(f.read().splitlines())
        exe = os.path.join(tmp, tag + "-audit")
        res = build_run([comp, "--no-project", "--mode=objfpc", "-O0",
                         "--audit-proofs=" + proofs, src, "-o", exe], exe)
        if res[0] == "run" and "proof violated" in res[1][1] + res[1][2]:
            lines = [l for l in (res[1][1] + res[1][2]).splitlines() if "proof violated" in l]
            found.append(("proof", "%s: %s\n%s" % (tag, lines[0], both(ref, res))))
        elif res[0] == "compile":
            found.append(("accept", "%s --audit-proofs does not build it:\n%s" % (tag, res[1])))
        elif stopped(ref) != stopped(res):
            found.append(("fail", "%s audit: %s, p3 -O0: %s\n%s" % (
                tag, show(res), show(ref), both(ref, res))))
        elif not stopped(ref) and ref[1][1] != res[1][1]:
            found.append(("output", "%s audit differs from p3 -O0\n%s" % (tag, both(ref, res))))
    if len(sets) == 2 and sets["p3"] != sets["self"]:
        a, b = set(sets["p3"]), set(sets["self"])
        found.append(("proofs", "only p3: %s\nonly self: %s" % (
            sorted(a - b), sorted(b - a))))
    n = len(sets.get("p3", sets.get("self", [])))
    with AUDIT_LOCK:
        AUDIT["programs"] += 1
        AUDIT["with_proofs"] += n > 0
        AUDIT["proofs"] += n
    return found


def show(res):
    if res[0] == "hang":
        return "hang"
    return "exit %d" % res[1][0]


def both(ref, res):
    def t(r):
        return "(hang)" if r[0] == "hang" else r[1][1] + r[1][2]
    return "--- p3 -O0\n%s\n--- other\n%s" % (t(ref), t(res))


def make(args, i, out):
    """One pruned program: (path, kept lines, total lines) or (None, why)."""
    rng = random.Random(args.seed * 1000003 + i)
    g = Gen(rng, args.audit)
    lines = g.program(rng.randrange(2, 6))
    path = os.path.join(out, "gen", "rp%04d.pas" % i)
    text, why = prune(args.p3, lines, path)
    if text is None:
        return None, why, 0, 0
    if args.audit:
        text = prune_unverified(args, lines, text, path)
    body = [(t, p) for t, p in lines if not p]
    kept = sum(1 for (t, p), s in zip(lines, text.split("\n")) if not p and s)
    return path, "", kept, len(body)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--p3", required=True, help="the compiler to test")
    ap.add_argument("--self", dest="self_", help="the self-hosted compiler")
    ap.add_argument("--fpc", help="Free Pascal, for a third opinion")
    ap.add_argument("--count", type=int, default=100)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--out", default=None, help="where to keep the programs that differ")
    ap.add_argument("--keep", action="store_true", help="keep every program")
    ap.add_argument("--audit", action="store_true",
                    help="also run p3 verify and build with --audit-proofs (needs z3 or cvc5)")
    ap.add_argument("--show-stats", action="store_true",
                    help="say how much of each program survived pruning")
    args = ap.parse_args()
    out = args.out or tempfile.mkdtemp(prefix="random-programs-")
    args.cache_dir = os.path.join(out, "cache")
    os.makedirs(os.path.join(out, "gen"), exist_ok=True)

    def one(i):
        path, why, kept, total = make(args, i, out)
        if path is None:
            return i, None, why, 0, 0, []
        return i, path, why, kept, total, check(args, path)

    bad = discarded = skipped = kept_lines = total_lines = stopped_n = 0
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as ex:
        for i, path, why, kept, total, found in ex.map(one, range(args.count)):
            if path is None:
                discarded += 1
                print("discard %04d: %s" % (i, why))
                continue
            kept_lines += kept
            total_lines += total
            if args.show_stats:
                print("rp%04d: %d of %d statement lines kept" % (i, kept, total))
            real = [f for f in found if f[0] not in ("skip", "stopped")]
            stopped_n += any(f[0] == "stopped" for f in found)
            for kind, text in found:
                if kind == "stopped":
                    continue
                if kind == "skip":
                    skipped += 1
                    print("skip rp%04d: %s" % (i, text.splitlines()[0]))
                    continue
                bad += 1
                with open("%s.%s.txt" % (path, kind), "w") as f:
                    f.write(text)
                print("%s %s" % (kind, path))
            if not real and not args.keep:
                os.remove(path)
    pct = 100 * kept_lines // total_lines if total_lines else 0
    print("%d programs, %d differ, %d discarded, %d skipped; %d stopped with a run-time "
          "error; %d%% of the statement lines survived pruning (kept in %s)"
          % (args.count, bad, discarded, skipped, stopped_n, pct, out))
    if args.fpc:
        print("fpc: %d programs compared with Free Pascal, %d refused by it at compile "
              "time (a constant out of range or a division by zero), %d not compared "
              "(p3 -O0 stopped)" % (FPC["compared"], FPC["refused"],
                                    args.count - skipped - discarded - FPC["compared"]
                                    - FPC["refused"]))
    if args.audit:
        print("audit: %d programs verified, %d with proofs, %d proofs watched, "
              "%d not verified" % (AUDIT["programs"], AUDIT["with_proofs"],
                                   AUDIT["proofs"], AUDIT["unverified"]))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
