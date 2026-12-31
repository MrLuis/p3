#!/usr/bin/env python3
"""Random programs for -felide-proved-checks: routines with a `requires`, called
with values that meet what a proof takes for granted and with values that do
not (outside the requires, bytes that are no value of a subrange, the same
variable for two var parameters, a const string that a var parameter changes).
Some are methods, whose fields are more such values: a call can also give one of
the object's own fields to a parameter.

  utils/random-elide.py --p3 build/bin/p3 [--self build/bin/p3-self]
      [--count=20] [--seed=1] [--jobs=N] [--out=DIR]

Each program is verified (`p3 verify --write-elision`), then built with every
check and the contracts on, and with -felide-proved-checks at -O0 and -O2. Each
call is a run of its own. What is compared:
  missed  the checked build stops and the one without checks goes on, or
          writes something else first: a check was removed that was needed
  extra   only the build without checks stops, and not with what the entry of a
          proved routine checks, or though the call breaks nothing
  output  both finish and write different text
(Bytes that are no value of their type are given only to routines that lost a
check: another routine trusts them in every build.)
  record, code   (--self) the two compilers wrote different records or LLVM IR
"""
import argparse
import concurrent.futures
import os
import random
import re
import subprocess
import sys
import tempfile

HEADER = """program re;
{$H%s}
uses SysUtils;
type
  TX = %s;
  TD = 0..9;
  TE = (e0, e1, e2, e3);
  TA = array[0..9] of LongInt;
  TS = array[TD] of TD;
  TR = record a: LongInt; d: TD end;
  PI = ^LongInt;
  PB = ^Byte;
const
  tc: TS = (3, 1, 4, 1, 5, 9, 2, 6, 5, 3);
  tc1: TX = 'abcdefghijkl';
"""
KINDS = ["int", "int", "int64", "byte", "sub", "sub", "enum", "rec", "arr", "arr",
         "subs", "open", "vint", "vsub", "varr", "vsubs", "vopen", "str", "str", "vstr", "vstr",
         "vchr"]
TYPES = {"int": "LongInt", "int64": "Int64", "byte": "Byte", "sub": "TD",
         "enum": "TE", "rec": "TR", "arr": "TA", "subs": "TS",
         "open": "array of LongInt", "str": "TX", "chr": "Char"}
TEXT = "(100 div (Ord(%s[1]) - 96))"  # (fails when the 'a' that the requires asks for is changed)
FIELDS = {"fint": ("vint", "LongInt"), "fsub": ("vsub", "TD"), "farr": ("varr", "TA"),
          "fstr": ("vstr", "TX"), "fdyn": ("open", "array of LongInt")}
# What a method that needs a parameter to be none of its fields has for p0, the
# field, what its requires says too, and its first statements.
APART = [
    ("var", "vint", "LongInt", "fint", "(fint >= 0) and (fint <= 9)",
     "p0 := 2000000000; l0 := fint + 1000000000"),
    ("var", "vint", "LongInt", "fint", "(fint >= 0) and (fint <= 9)",
     "p0 := 5; fint := 0; l0 := 100 div p0"),
    ("var", "vint", "LongInt", "fdyn", "(Length(fdyn) > 9) and (fdyn[0] = 5)",
     "p0 := 0; l0 := 100 div fdyn[0]"),
    ("const", "arr", "TA", "farr", "(p0[1] = 5)", "farr[1] := 0; l0 := 100 div p0[1]"),
    ("const", "open", "array of LongInt", "farr", "(Length(p0) > 9) and (p0[1] = 5)",
     "farr[1] := 0; l0 := 100 div p0[1]"),
    ("const", "str", "TX", "fstr", "(Length(p0) >= 10) and (p0[1] = 'a')",
     "fstr[1] := Chr(96); l0 := " + TEXT % "p0"),
    ("var", "vchr", "Char", "fstr", "(fstr[1] = 'a')", "p0 := Chr(96); l0 := " + TEXT % "fstr"),
    ("var", "vstr", "TX", "fstr", "(p0[1] = 'a')", "fstr[1] := Chr(96); l0 := " + TEXT % "p0"),
]
ENTRY = re.compile(r"is outside its type|its checks were removed for separate ones|"
                   r"Precondition of [\w.]+ failed")
PROVED = re.compile(r"checks removed: proved \((?:\w+\.)?(\w+)\)")
CALLS = 24


class Gen:
    def __init__(self, rng):
        self.r = rng
        self.routines = []  # (name, [(kind, bounds)], the fields of a method or None)
        self.heads = []     # the methods in their class
        self.fields = None  # of the method being made
        self.wrong = set()  # the calls that may break what a proof assumes
        self.corrupt = {}   # call number: the routine called with bytes that are no value

    def num(self, ps, depth=0):
        """A number: mostly one whose arithmetic and indices can be proved."""
        r = self.r
        p, kind, bound = r.choice(ps)
        k = kind[1:] if kind[0] == "v" else kind
        if r.random() < 0.12:
            return "l%d" % r.randrange(2) if r.random() < 0.8 else str(r.randrange(100))
        if k in ("int", "int64"):
            v = p if bound else "(%s mod 1000)" % p
            if r.random() < 0.04:
                v = p  # (may not be provable)
            return "LongInt(%s)" % v if k == "int64" else v
        if k == "str":
            return r.choice([TEXT % p, "Ord(%s[%s + 1])" % (p, self.index(ps, depth + 1)),
                             "(Length(%s) mod 50)" % p])
        if k == "chr":
            return "Ord(%s)" % p
        if k == "byte" or k == "sub":
            return p
        if k == "enum":
            return "Ord(%s)" % p
        if k == "rec":
            return r.choice(["(%s.a div 4096)" % p, "%s.d" % p])
        if k == "arr":
            return "(%s[%s] div 4096)" % (p, self.index(ps, depth + 1))
        if k == "subs":
            return "%s[%s]" % (p, self.index(ps, depth + 1))
        return "(%s[l2] mod 100)" % p if r.random() < 0.05 else "Length(%s) mod 50" % p

    def index(self, ps, depth):
        """An index of 0..9."""
        r = self.r
        cands = [p for p, k, _ in ps if k in ("sub", "vsub")]
        cands += ["%s.d" % p for p, k, _ in ps if k == "rec"]
        cands += [p for p, k, b in ps if k in ("int", "vint") and b and b[0] >= 0 and b[1] <= 9]
        cands += ["l2", str(r.randrange(10))]
        c = r.choice(cands)
        if depth < 3 and r.random() < 0.4:
            inner = [p for p, k, _ in ps if k in ("subs", "vsubs")] + ["tc"]
            return "%s[%s]" % (r.choice(inner), self.index(ps, depth + 1))
        return c

    def statement(self, ps):
        r = self.r
        k = r.randrange(9)
        if k < 3:
            return "l%d := %s %s %s" % (r.randrange(2), self.num(ps), r.choice("+-*"),
                                       r.choice([str(r.randrange(1, 9)), self.num(ps)]))
        if k == 3:
            return "l0 := %s div %s" % (self.num(ps), r.choice(["3", "(Ord(e0) + 2)", self.num(ps)]))
        if k == 4:
            return "for l2 := 0 to 9 do l1 := (l1 mod 1000) + %s" % self.num(ps)
        if k == 5:
            return "l2 := %s" % self.index(ps, 0)
        outs = []
        for p, kind, bound in ps:
            if kind == "vint":
                outs.append("%s := %s" % (p, self.num(ps)))
            elif kind == "vsub":
                outs.append("%s := %s" % (p, self.index(ps, 0)))
            elif kind == "varr":
                outs.append("%s[%s] := %s" % (p, self.index(ps, 0), self.num(ps)))
            elif kind == "vsubs":
                outs.append("%s[%s] := %s" % (p, self.index(ps, 0), self.index(ps, 0)))
            elif kind == "vstr":
                outs.append(r.choice(["%s[1] := Chr(96)", "%s[1] := Chr(98)", "%s := %s + 'x'",
                                      "SetLength(%s, 10)", "Delete(%s, 11, 1)",
                                      "%s := ''"]).replace("%s", p))
            elif kind == "vchr":
                outs.append("%s := Chr(%d)" % (p, r.choice([96, 98])))
            elif kind == "vopen":
                outs.append("if Length(%s) > 9 then %s[l2] := %s" % (p, p, self.num(ps)))
        if outs and k < 8:
            return r.choice(outs)
        if self.routines and r.random() < 0.6:
            name, qs, fields = r.choice(self.routines)
            if fields and not self.fields:
                return "l1 := l0 mod 7"
            args = [self.pass_on(ps, q) for q in qs]
            refs = [a for a, q in zip(args, qs) if q[0] in ("vstr", "vchr", "str")]
            if None not in args and len(set(refs)) == len(refs):
                return "l0 := %s(%s) mod 1000" % (name, ", ".join(args))
        return "if %s > %s then l1 := %s" % (self.num(ps), self.num(ps), self.num(ps))

    def pass_on(self, ps, q):
        """An argument for the parameter q of another routine, or None."""
        kind, bound = q
        r = self.r
        if kind in ("sub",):
            return self.index(ps, 1)
        if kind in ("int", "int64"):
            return str(r.randrange(bound[0], bound[1] + 1)) if bound and r.random() < 0.7 \
                else self.num(ps)
        same = [p for p, k, _ in ps if k == kind or k == "v" + kind]
        return r.choice(same) if same else None

    def routine(self, n):
        r = self.r
        ps, decl, req = [], [], []
        pair = r.random() < 0.3  # (a proof that needs two var parameters to be separate)
        text = not pair and r.random() < 0.5  # (one that needs a string to be separate)
        for i in range(r.randrange(2 if pair or text else 1, 4)):
            kind = "vint" if pair and i < 2 else r.choice(KINDS)
            if text:
                kind = [r.choice(["str", "str", "str", "vint"]), r.choice(["vstr", "vstr", "vchr"]),
                        r.choice(["vstr", kind])][i]
            var = kind[0] == "v"
            base = kind[1:] if var else kind
            p = "p%d" % i
            how = "var " if var else ""
            if base in ("arr", "subs", "open", "rec") and not var:
                how = r.choice(["const ", "const ", ""])
            elif kind == "str":
                how = r.choice(["const ", "const ", ""])
            if base == "str":
                req.append("(Length(%s) >= 10) and (%s[1] = 'a')" % (p, p))
            decl.append("%s%s: %s" % (how, p, TYPES[base]))
            bound = None
            if base in ("int", "int64") and (pair or r.random() < 0.85):
                lo = r.choice([0, 0, 0, -5, 1])
                bound = (lo, r.choice([9, 9, 9, 100, 3]))
                req.append("(%s >= %d) and (%s <= %d)" % (p, bound[0], p, bound[1]))
            ps.append((p, kind, bound))
        if text:
            read = ps[0][0] if ps[0][1] == "str" else "tc1"
            if read == "tc1":
                req.append("(Length(tc1) >= 10) and (tc1[1] = 'a')")
        name = "F%d" % n
        head = "%s(%s): LongInt;" % (name, "; ".join(decl))
        out = ["function " + head, "  modifies nothing;"]
        self.fields = None
        if not pair and not text and r.random() < 0.6:
            self.fields = set(r.sample(sorted(FIELDS), r.randrange(1, 4)))
            aim = r.choice(APART) if r.random() < 0.6 else None
            if aim:
                self.fields.add(aim[3])
                ps[0] = ("p0", aim[1], None)
                decl[0] = "%s p0: %s" % (aim[0], aim[2])
                head = "%s(%s): LongInt;" % (name, "; ".join(decl))
                req = [x for x in req if "p0" not in x] + [aim[4]]
            for f in sorted(self.fields):
                ps.append((f, FIELDS[f][0], (0, 9) if f == "fint" else None))
                if f == "fint" and "fint" not in " ".join(req):
                    req.append("(fint >= 0) and (fint <= 9)")
                if f == "fstr":
                    req.append("(Length(fstr) >= 10)" + (
                        "" if "fstr[1]" in " ".join(req) else " and (fstr[1] = 'a')"))
            self.heads.append("function " + head)
            changes = sorted(self.fields - {"fdyn"})
            out = ["function TO1." + head, "  modifies %s;" % (", ".join(changes) or "nothing")]
        if req:
            out.append("  requires %s;" % " and ".join(req))
        out += ["var l0, l1: LongInt; l2: TD;", "begin", "  l0 := 1; l1 := 2; l2 := 3;"]
        if pair:
            out.append("  p0 := 2000000000; l0 := p1 + 1000000000;")
        if self.fields and aim:
            out.append("  %s;" % aim[5])
        if text:  # (each var parameter is changed, then the string is read)
            for p, kind, _ in ps[1:]:
                if kind in ("vstr", "vchr"):
                    out.append("  %s := Chr(96);" % (p + "[1]" if kind == "vstr" else p))
            out.append("  l0 := %s;" % (TEXT % read))
        for _ in range(r.randrange(1, 5)):
            out.append("  %s;" % self.statement(ps))
        out += ["  %s := (l0 mod 100000) + (l1 mod 100000) + l2" % name, "end;"]
        own = [x for x in ps if x[0] not in FIELDS]
        self.routines.append((name, [(k, b) for _, k, b in own], self.fields))
        return out

    def call(self, n):
        r = self.r
        name, qs, fields = r.choice(self.routines)
        before, after, args = [], [], []
        wrong = r.random() < 0.45
        if fields:
            before.append("ob.fint := %d; ob.farr := arr1; ob.farr[1] := 5; fresh(ob.fstr, 12)" % (
                77 if wrong and r.random() < 0.1 else r.randrange(10)))
            before.append("PI(@ob.fsub)^ := %d" % (
                r.choice([77, -1, 10]) if wrong and r.random() < 0.15 else r.randrange(10)))
            if wrong and self.short and r.random() < 0.1:
                before.append("PB(@ob.fstr)^ := 200")
                self.corrupt[n] = name
            elif r.random() < 0.3:  # (another string has its characters)
                before.append("str4 := ob.fstr")
        if wrong:
            self.wrong.add(n)
        for j, (kind, bound) in enumerate(qs):
            base = kind[1:] if kind[0] == "v" else kind
            v = "%s%d" % (base, r.randrange(2) if wrong else j)
            if base in ("int", "int64"):
                x = r.randrange(bound[0], bound[1] + 1) if bound and not (wrong and r.random() < 0.6) \
                    else r.choice([-2147483648, 2147483647, -1, 0, 10, 46341, 12])
                v = "int%d" % (j % 3) if base == "int" else "big%d" % (j % 3)
                if wrong and r.random() < 0.3:
                    v = v[:3] + "0"
                before.append("%s := %d" % (v, x))
            elif base == "sub":
                v = "sub%d" % (0 if wrong else j)
                before.append("PI(@%s)^ := %d" % (v, r.choice([77, -1, 10]) if wrong and r.random() < 0.5
                                                 else r.randrange(10)))
            elif base == "str":
                if not any("(%s, " % v in b for b in before):
                    before.append("fresh(%s, %d)" % (v, 3 if wrong and r.random() < 0.15 else 12))
                if wrong and self.short and r.random() < 0.2:  # (a length above 15)
                    after.append("PB(@%s)^ := 200" % v)
                    self.corrupt[n] = name
                elif r.random() < 0.4:  # (another variable has the same characters)
                    after.append("str%d := %s" % (r.choice([3, 4, (int(v[3:]) + 1) % 3]), v))
            elif base == "chr":
                v = "chr%d" % j
                before.append("%s := 'c'" % v)
                if wrong and r.random() < 0.6:
                    v = r.choice(["str0[1]", "str1[1]", "str0[5]", "tc1[1]"])
            elif base == "byte":
                before.append("%s := %d" % (v, r.randrange(256)))
            elif base == "enum":
                before.append("%s := TE(%d)" % (v, r.randrange(4)))
            elif base == "rec":
                before.append("%s.a := %d; PI(@%s.d)^ := %d" % (
                    v, r.choice([-2147483648, 5, 2147483647]), v,
                    99 if wrong and r.random() < 0.4 else r.randrange(10)))
            elif base == "subs" and wrong and r.random() < 0.5:
                before.append("PI(@%s[%d])^ := %d" % (v, r.randrange(10), r.choice([50, -3])))
            elif base == "open":
                v = r.choice(["arr0", "arr1", "one"]) if wrong else "arr%d" % j
            if base == "arr" or base == "open" and v[:3] == "arr":
                before.append("%s[1] := 5" % v)
            if fields and wrong and r.random() < 0.6:
                v = r.choice({"int": ["ob.fint", "ob.fint", "ob.fdyn[0]", "ob.farr[1]"], "sub": ["ob.fsub"],
                              "arr": ["ob.farr"], "open": ["ob.farr", "ob.fdyn"], "str": ["ob.fstr"],
                              "chr": ["ob.fstr[1]"]}.get(base, [v]))
            args.append(v)
        if wrong and r.random() < 0.25:
            before.append("PI(@tc[%d])^ := 88" % r.randrange(10))
        text = "; ".join(before + after[:2]) or "int0 := 0"
        if any(int(x) not in range(10) for x in re.findall(r"PI\([^)]*\)\^ := (-?\d+)", text)):
            self.corrupt[n] = name
        return "%s; WriteLn('r ', %s%s(%s)); show" % (
            text, "ob." if fields else "", name, ", ".join(args))

    def program(self):
        kind = self.r.choice([("+", "string"), ("+", "string"), ("-", "string"), ("-", "string[15]")])
        self.short = kind[1] != "string"
        out = (HEADER % kind).rstrip("\n").split("\n")
        code = []
        for n in range(self.r.randrange(4, 9)):
            code += self.routine(n)
        out += ["type TO1 = class", "    %s;" % "; ".join("%s: %s" % (f, t) for f, (_, t) in FIELDS.items())]
        out += ["    " + h for h in self.heads] + ["  end;"] + code
        out += ["var int0, int1, int2, i: LongInt; big0, big1, big2: Int64; byte0, byte1, byte2: Byte;",
                "  sub0, sub1, sub2: TD; enum0, enum1, enum2: TE; rec0, rec1, rec2: TR; arr0, arr1, arr2: TA;",
                "  subs0, subs1, subs2: TS; one: array[0..0] of LongInt;",
                "  str0, str1, str2, str3, str4: TX; chr0, chr1, chr2: Char; ob: TO1;",
                "procedure fresh(var s: TX; n: LongInt);", "var i: LongInt;", "begin",
                "  s := ''; SetLength(s, n); for i := 1 to n do s[i] := Chr(96 + i)", "end;",
                # (one whose length is not one of its type: not what is in memory after it)
                "procedure text(const s: TX);", "begin", "  Write(' ', Length(s), ' ', Copy(s, 1, 15))", "end;",
                "procedure show;", "var i: LongInt;", "begin",
                "  Write(int0, ' ', int1, ' ', int2);",
                "  text(str0); text(str1); text(str2); text(str3); text(str4); text(tc1); text(ob.fstr);",
                "  Write(' ', chr0, chr1, chr2);",
                "  for i := 0 to 9 do Write(' ', arr0[i], ' ', arr1[i], ' ', arr2[i], ' ', ob.farr[i], ' ', ob.fdyn[i]);",
                "  WriteLn(' ', ob.fint)", "end;",
                "begin",
                "  for i := 0 to 9 do begin arr0[i] := (i - 5) * 400000000; arr1[i] := i; arr2[i] := -i; "
                "subs0[i] := 9 - i; subs1[i] := i; subs2[i] := i div 2 end;", "  one[0] := 7;",
                "  ob := TO1.Create; SetLength(ob.fdyn, 12); for i := 0 to 11 do ob.fdyn[i] := 5 + i; fresh(ob.fstr, 12);",
                "  fresh(str0, 12); fresh(str1, 12); fresh(str2, 12); chr0 := 'c'; chr1 := 'c'; chr2 := 'c';",
                "  WriteLn('start');", "{$R-}", "  case StrToInt(ParamStr(1)) of"]
        for n in range(CALLS):
            out.append("    %d: begin %s end;" % (n, self.call(n)))
        return out + ["  end;", "end.", ""]


def run(cmd, env=None):
    try:
        c = subprocess.run(cmd, capture_output=True, timeout=120, env=env)
        return c.returncode, c.stdout.decode(errors="replace"), c.stderr.decode(errors="replace")
    except subprocess.TimeoutExpired:
        return "timeout", "", ""


def compare(ref, res, wrong):
    """What is wrong with the run res of a build without checks, or None.
    wrong: the call may break what the proof takes for granted."""
    if ref == res:
        return None
    crashed = isinstance(ref[0], int) and ref[0] < 0  # (its output is lost)
    if wrong and res[0] != 0 and ENTRY.search(res[2]) and (crashed or ref[1].startswith(res[1])):
        return None  # (what the proof takes for granted does not hold: it stops at the call)
    if ref[0] != 0:
        return "missed" if res[0] == 0 or ref[1] != res[1] else None
    return "extra" if res[0] != 0 else "output"


def one(args, i, out):
    path = os.path.join(out, "re%04d.pas" % i)
    g = Gen(random.Random(args.seed * 1000003 + i))
    with open(path, "w") as f:
        f.write("\n".join(g.program()))
    base = path[:-4]
    env = dict(os.environ, P3_CACHE_DIR=os.path.join(out, "cache"))
    flags = ["--no-project", "--mode=objfpc"]
    found, records, codes = [], [], []
    c = run([args.p3] + flags + ["-O0", "--fcontracts", path, "-o", base + ".ref"])
    if c[0] != 0:
        return [("refused", path + "\n" + c[2])], 0, 0, 0
    for comp in (args.p3, args.self_):
        if comp:
            rec = "%s.%d.txt" % (base, len(records))
            run([comp, "--mode=objfpc", "verify", "--timeout=3", "--write-elision=" + rec, path], env)
            with open(rec) as f:
                records.append(f.read())
            code = run([comp] + flags + ["-felide-proved-checks=" + base + ".0.txt",
                                          "--emit-llvm", path, "-o", "-"])
            codes.append(code)
    if len(records) > 1 and records[0] != records[1]:
        found.append(("record", path))
    if len(codes) > 1 and codes[0] != codes[1]:
        found.append(("code", path))
    refs = [run([base + ".ref", str(n)]) for n in range(CALLS)]
    removed = entries = 0
    for opt in ("-O0", "-O2"):
        exe = base + opt
        c = run([args.p3] + flags + [opt, "--fcontracts", "--report-checks", "--report-unsafe",
                                     "-felide-proved-checks=" + base + ".0.txt", path, "-o", exe])
        m = re.search(r"p3: (\d+) checks? removed: proved", c[2])
        if c[0] != 0 or not m:
            found.append(("build", path + "\n" + c[2][:600]))
            continue
        removed = int(m.group(1))
        proved = set(PROVED.findall(c[2]))
        for n in range(CALLS):
            if n in g.corrupt and g.corrupt[n] not in proved:
                continue  # (what such bytes do to a routine that no entry guards is not defined)
            res = run([exe, str(n)])
            entries += res != refs[n] and res[0] != 0
            what = compare(refs[n], res, n in g.wrong)
            if what:
                found.append((what, "%s %s call %d\n  checked: %s\n  elided:  %s" % (
                    path, opt, n, refs[n], res)))
    return found, records[0].count("\n") - 1, removed, entries


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--p3", required=True)
    ap.add_argument("--self", dest="self_")
    ap.add_argument("--count", type=int, default=20)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--out")
    args = ap.parse_args()
    out = args.out or tempfile.mkdtemp(prefix="random-elide-")
    os.makedirs(out, exist_ok=True)
    bad = routines = removed = entries = 0
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as ex:
        for found, n, k, e in ex.map(lambda i: one(args, i, out), range(args.count)):
            routines, removed, entries = routines + n, removed + k, entries + e
            for kind, text in found:
                bad += 1
                print(kind, text)
    print("%d programs, %d differ; %d routines proved, %d checks removed, %d calls "
          "stopped at the entry (kept in %s)" % (args.count, bad, routines, removed, entries, out))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
