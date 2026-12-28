#!/usr/bin/env python3
"""Compiled programs as a check of what `p3 verify` says about strings.

Random routines over strings (+, Copy, Concat, Pos, SetLength, Delete, Insert, comparisons,
`in`, UpCase, characters by index, calls), with `Assert`s. Their inputs are few: strings of
at most 3 characters, 'a' or 'b', and small integers, which a `requires` says. So the same
statements, compiled, are run on all of them, and what `p3 verify` says of each `Assert` is
held against that:

  proved   no run may fail there
  failed   some run must fail there (not of a routine whose SetLength may add characters,
           which are any, or that calls a function whose ensures does not say all)
  all      p3 and p3-self write the same report

A finding is a bug in the encoder, or a rule that docs/verification-semantics.md states
wrongly.

  utils/p3-verify-strings.py --p3 build/bin/p3 [--self build/bin/p3-self] [--count=100]
      [--seed=1] [--jobs=N] [--timeout=2] [--out=DIR]
"""
import argparse
import concurrent.futures
import os
import random
import re
import subprocess
import sys
import tempfile

PER_FILE = 8
HEAD = """program strs;
{$H+}
const Two = 'ab';
function Twice(const s: string): string;
  requires Length(s) < 1000;
  ensures Result = s + s;
begin
  Twice := s + s;
end;
function Some(const s: string): string;
  ensures Length(Result) <= Length(s);
begin
  Some := Copy(s, 2, 1);
end;
function Has(const s: string; c: Char): Boolean;
  ensures Result = (Pos(c, s) > 0);
begin
  Has := Pos(c, s) > 0;
end;
"""


class Gen:
    """The statements of one routine."""

    def __init__(self, rng):
        self.r = rng
        self.any = False  # some characters are any
        self.asserts = 0

    def num(self, depth=1):
        r = self.r
        k = r.randrange(9 if depth else 5)
        if k < 2:
            return r.choice(["i", "n", "j"])
        if k < 4:
            return str(r.randrange(-1, 5)) if r.random() < 0.8 else "Length(%s)" % self.name()
        if k == 4:
            return "Length(%s)" % self.name()
        if k == 5:
            return "Pos(%s, %s)" % (self.text(0), self.text(0))
        if k == 6:
            return "Length(%s)" % self.text(1)
        return "(%s %s %s)" % (self.num(0), r.choice("+-"), self.num(0))

    def name(self):
        return self.r.choice(["a", "b", "t", "u"])

    def text(self, depth=2):
        r = self.r
        k = r.randrange(13 if depth else 6)
        if k < 4:
            return self.name()
        if k == 4:
            return r.choice(["'a'", "'b'", "'ab'", "''", "'ba'", "'bab'", "Two", "'c'"])
        if k == 5:
            return "c"
        if k < 9:
            x, y = self.text(depth - 1), self.text(depth - 1)
            # (two characters or constants alone are not an ansistring)
            return "(%s + %s)" % (x, y) if self.long(x) or self.long(y) else self.name()
        if k < 11:
            x = self.text(depth - 1)
            return "Copy(%s, %s, %s)" % (x if self.long(x) else self.name(),
                                         self.num(0), self.num(0))
        if k == 11:
            return "Concat(%s, %s, %s)" % (self.name(), self.text(0), self.text(0))
        if r.random() < 0.6:
            return "Twice(%s)" % self.name()
        self.any = True
        return "Some(%s)" % self.name()

    @staticmethod
    def long(x):
        return x in ("a", "b", "t", "u") or x[0] in "(CTS" and x != "Two"

    def cond(self, depth=1):
        r = self.r
        k = r.randrange(10 if depth else 7)
        if k < 3:
            x, y = self.text(1), self.text(1)
            if not (self.long(x) or self.long(y)):
                x = self.name()
            return "(%s %s %s)" % (x, r.choice(["=", "=", "<>", "<", "<=", ">", ">="]), y)
        if k == 3:
            return "(%s %s %s)" % (self.num(), r.choice(["=", "<>", "<", "<=", ">", ">="]),
                                   self.num())
        if k == 4:
            s, e = self.name(), self.num(0)
            return "((1 <= %s) and (%s <= Length(%s)) and (%s[%s] = %s))" % (
                e, e, s, s, e, r.choice(["'a'", "'b'", "c", "UpCase(c)"]))
        if k == 5:
            return "(%s in [%s])" % (r.choice(["c", "UpCase(c)"]),
                                     r.choice(["'a'", "'b'..'z'", "'A'..'Z', 'a'", "",
                                               "'0'..'9', 'b', 'z'"]))
        if k == 6:
            return "Has(%s, %s)" % (self.name(), r.choice(["c", "'a'"]))
        if k == 7:
            return "not " + self.cond(0)
        return "(%s %s %s)" % (self.cond(0), r.choice(["and", "or"]), self.cond(0))

    def stmt(self, depth=1):
        r = self.r
        k = r.randrange(13 if depth else 10)
        v = r.choice(["t", "u"])
        if k < 4:
            return "%s := %s;" % (v, self.text())
        if k == 4:
            return "j := %s;" % self.num()
        if k == 5:
            e = r.choice(["0", "1", "2", "n", "Length(%s) - 1" % v, "3"])
            if e not in ("0", "Length(%s) - 1" % v):
                self.any = True
            return "SetLength(%s, %s);" % (v, e)
        if k < 8:
            return "Delete(%s, %s, %s);" % (v, self.num(0), self.num(0))
        if k == 8:
            return "Insert(%s, %s, %s);" % (self.text(1), v, self.num(0))
        if k == 9:
            return "if Length(%s) >= 2 then %s[2] := %s;" % (v, v, r.choice(["c", "'a'", "'b'"]))
        return "if %s then begin %s end else begin %s end;" % (
            self.cond(), self.stmt(0), self.stmt(0))

    def claim(self):
        """Something that has a chance to be true."""
        r = self.r
        k = r.randrange(8)
        s, x = self.name(), self.text(1)
        if k == 0:
            return "Length(%s) <= Length(%s) + %d" % (s, self.name(), r.randrange(0, 7))
        if k == 1:
            return "Pos(%s, %s) <= Length(%s)" % (self.text(0), s, s)
        if k == 2 and self.long(x):
            return "Copy(%s, 1, Length(%s)) = %s" % (x, x, x)
        if k == 3 and self.long(x):
            return "(%s < %s) or (%s >= %s)" % (x, s, x, s)
        if k == 4:
            return "(Pos(c, %s) = 0) or (%s[Pos(c, %s)] = c)" % (s, s, s)
        if k == 5:
            return "not (%s) or (%s)" % (self.cond(0), self.cond(0))
        if k == 6:
            return "Length(%s) %s %d" % (x if self.long(x) else s, r.choice(["<=", ">="]),
                                         r.randrange(0, 9))
        return self.cond()


def routine(rng, n):
    """The lines of the body: a statement, or ("assert", claim)."""
    g = Gen(rng)
    lines = [("s", "j := i;"), ("s", "t := %s;" % g.text()), ("s", "u := %s;" % g.text(1))]
    for _ in range(rng.randrange(1, 4)):
        lines.append(("s", g.stmt()))
        if rng.random() < 0.4:
            lines.append(("a", g.claim()))
    lines.append(("a", g.claim()))
    return lines, g.any


SIG = "(const a, b: string; c: Char; i, n: Integer)"
VARS = "var t, u: string; j: Integer;"


def files(seed):
    rng = random.Random(seed)
    routines = [routine(rng, k) for k in range(PER_FILE)]
    text, at = HEAD, {}
    line = text.count("\n") + 1
    for k, (lines, _) in enumerate(routines):
        head = ["procedure R%d%s;" % (k, SIG)]
        for s in "ab":
            head.append("  requires (Length(%s) <= 3) and (forall k in 1..Length(%s): "
                        "%s[k] in ['a', 'b']);" % (s, s, s))
        head += ["  requires c in ['a', 'b'];",
                 "  requires (-1 <= i) and (i <= 4) and (-1 <= n) and (n <= 4);", VARS, "begin"]
        body = head + ["  " + (s if kind == "s" else "Assert(%s);" % s) for kind, s in lines]
        for m, (kind, _) in enumerate(lines):
            if kind == "a":
                at[line + len(head) + m] = (k, m)
        body += ["end;"]
        text += "\n".join(body) + "\n"
        line += len(body)
    text += "begin\nend.\n"

    # the same, run on all the inputs: the first claim that fails of each run
    run = HEAD + "var Bad: array[0..%d, 0..20] of Boolean;\n" % PER_FILE
    for k, (lines, _) in enumerate(routines):
        run += "procedure R%d%s;\n%s\nbegin\n" % (k, SIG, VARS)
        for m, (kind, s) in enumerate(lines):
            run += "  " + (s if kind == "s" else
                           "if not (%s) then begin Bad[%d, %d] := True; Exit; end;" % (s, k, m))
            run += "\n"
        run += "end;\n"
    run += """var S: array[0..14] of string; x, y, i, n, k, m: Integer; c: Char;
begin
  S[0] := '';
  for x := 1 to 14 do
    if x mod 2 = 1 then S[x] := S[(x - 1) div 2] + 'a' else S[x] := S[(x - 1) div 2] + 'b';
  for x := 0 to 14 do for y := 0 to 14 do for c := 'a' to 'b' do
    for i := -1 to 4 do for n := -1 to 4 do begin
"""
    for k in range(PER_FILE):
        run += "      R%d(S[x], S[y], c, i, n);\n" % k
    run += """    end;
  for k := 0 to %d do for m := 0 to 20 do
    if Bad[k, m] then WriteLn(k, ' ', m);
end.
""" % (PER_FILE - 1)
    return text, run, at, routines


def one(args, i):
    seed = args.seed * 1000003 + i
    text, run, at, routines = files(seed)
    base = os.path.join(args.out, "s%d" % i)
    path = base + ".pas"
    with open(path, "w") as f:
        f.write(text)
    with open(base + "_run.pas", "w") as f:
        f.write(run)
    finds, stats = [], {"proved": 0, "failed": 0, "unknown": 0}

    def tell(what, *more):
        finds.append("%s: %s%s" % (path, what, "".join("\n    " + m for m in more)))

    env = dict(os.environ, P3_VERIFY_JOBS="1")
    built = subprocess.run([args.p3, "--mode=objfpc", "-O1", base + "_run.pas", "-o", base + ".exe"],
                           capture_output=True, text=True)
    if built.returncode:
        tell("does not compile", built.stderr[:600])
        return finds, stats
    ran = subprocess.run([base + ".exe"], capture_output=True, text=True, timeout=120)
    if ran.returncode:
        tell("the program stopped", ran.stderr[:300])
        return finds, stats
    bad = {tuple(map(int, l.split())) for l in ran.stdout.splitlines()}

    outs = {}
    for name, comp in (("p3", args.p3), ("self", args.self)):
        if comp:
            outs[name] = subprocess.run(
                [comp, "verify", "--no-cache", "--timeout=%d" % args.timeout, path],
                capture_output=True, text=True, env=env)
    r = outs["p3"]
    if r.stderr:
        tell("verify said", r.stderr[:600])
        return finds, stats
    said, whole = {}, {}
    for l in r.stdout.splitlines():
        if m := re.match(r".*?\.pas:(\d+):(\d+): (failed|unknown) +R(\d+): (.*)", l):
            said[int(m[1])] = (m[3], m[5])
            if "assertion" not in m[5] and m[3] == "failed":
                tell("another check failed", l)
        elif m := re.match(r".*?\.pas:(\d+): (proved|unknown) +R(\d+)(.*)", l):
            whole[int(m[3])] = (m[2], l)
    heard = set(whole) | {at[line][0] for line in said if line in at}
    for k in set(range(PER_FILE)) - heard:
        tell("nothing is said of R%d" % k)
    for line, (k, m) in at.items():
        if k not in heard:
            continue
        if whole.get(k, ("",))[0] == "unknown":
            stats["unknown"] += 1
            stats.setdefault("why", []).append(whole[k][1].split(": ", 2)[-1])
            continue
        answer = said.get(line, ("proved",))[0]
        stats[answer] += 1
        claim = routines[k][0][m][1]
        if answer == "proved" and (k, m) in bad:
            tell("PROVED, but it fails when run", "line %d: %s" % (line, claim))
        # (what follows an earlier claim that fails is asked where that one holds, as run)
        if answer == "failed" and (k, m) not in bad and not routines[k][1]:
            tell("failed, but no run fails", "line %d: %s" % (line, claim))
    if "self" in outs:
        a, b = ([l for l in outs[t].stdout.splitlines() if "gave up" not in l
                 and "p3 verify:" not in l and ": proved " not in l
                 and "    when " not in l] for t in ("p3", "self"))
        if a != b and not any("gave up" in outs[t].stdout for t in outs):
            tell("the compilers differ", *[x for x in a + b if x not in a or x not in b][:6])
        smt = [subprocess.run([c, "--mode=objfpc", "--emit-smt", path, "-o", "-"],
                              capture_output=True, text=True).stdout
               for c in (args.p3, args.self)]
        if smt[0] != smt[1] or not smt[0]:
            tell("the compilers write different scripts")
    if not finds and not args.keep:
        for end in (".pas", "_run.pas", ".exe"):
            os.unlink(base + end)
    return finds, stats


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--p3", required=True)
    p.add_argument("--self")
    p.add_argument("--count", type=int, default=100, help="files, of %d routines" % PER_FILE)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--jobs", type=int, default=os.cpu_count())
    p.add_argument("--timeout", type=int, default=2)
    p.add_argument("--out")
    p.add_argument("--keep", action="store_true")
    args = p.parse_args()
    args.out = args.out or tempfile.mkdtemp(prefix="p3-verify-strings-")
    os.makedirs(args.out, exist_ok=True)
    total, found, why = {"proved": 0, "failed": 0, "unknown": 0}, 0, {}
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for finds, stats in pool.map(lambda i: one(args, i), range(args.count)):
            for w in stats.pop("why", []):
                why[w] = why.get(w, 0) + 1
            for k, v in stats.items():
                total[k] += v
            for f in finds:
                found += 1
                print(f)
    print("%d routines, %d findings; claims: %d proved, %d failed, %d unknown" % (
        args.count * PER_FILE, found, total["proved"], total["failed"], total["unknown"]))
    for w, n in sorted(why.items(), key=lambda x: -x[1])[:8]:
        print("  %4d %s" % (n, w))
    sys.exit(1 if found else 0)


if __name__ == "__main__":
    main()
