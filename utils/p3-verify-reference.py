#!/usr/bin/env python3
"""H10i: the reference interpreter (p3-reference.py) as a check of `p3 verify`.

Random routines over integers, each with a `requires` (bounds on its parameters), a body
and `Assert`s or an `ensures`. Each file is given to `p3 verify` (both compilers) and what it
says is held against the interpreter, which evaluates the documented rules and nothing of the
encoder or of the compilers:

  proved   the interpreter runs the routine on many inputs that satisfy the requires (the
           edges of the types and of the bounds, and random ones): no run may fail
  failed   the interpreter runs the routine on the values `p3 verify` shows ("when x = 2,
           y = 0"): it must fail, at the line of the check that was named
  all      the values shown satisfy the requires, and p3 and p3-self write the same answer

A finding is a bug in the encoder, in the interpreter, or a rule that the document states
wrongly. `utils/random-programs.py --audit` looks only at the checks of overflow, division,
range and index, and with compiled runs; an `Assert` or an `ensures` that was proved is not
in its list (docs/verification.md, "Auditing the proofs").

  utils/p3-verify-reference.py --p3 build/bin/p3 [--self build/bin/p3-self] [--count=100]
      [--seed=1] [--jobs=N] [--out=DIR]
"""
import argparse
import concurrent.futures
import importlib.util
import os
import random
import re
import shlex
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("p3reference", os.path.join(HERE, "p3-reference.py"))
ref = importlib.util.module_from_spec(_spec)
sys.modules["p3reference"] = ref
_spec.loader.exec_module(ref)

# (no qword: p3 verify makes a routine "unknown" where it is mixed with a signed number)
TYPENAMES = ["shortint", "byte", "smallint", "word", "longint", "cardinal", "int64"]
SMALL = [(0, 9), (0, 100), (-50, 50), (-1000, 1000), (0, 255), (-128, 127), (1, 10)]


class VGen(ref.Gen):
    cast_types = TYPENAMES

    def __init__(self, rng, params, locals_):
        self.r = rng
        self.vars = params + locals_
        self.targets = locals_

    def atom(self):
        r = self.r
        if r.random() < 0.6:
            return self.var()
        if r.random() < 0.7 or getattr(self, "small", False):
            return str(r.randrange(0, 10))
        return ref.lit(r.choice(ref.EDGES[r.choice(TYPENAMES)]))

    def assign(self):
        r = self.r
        v = r.choice(self.targets)[0]
        k = r.randrange(8)
        if k < 5:
            return "%s := %s;" % (v, self.expr())
        if k == 5:
            return "inc(%s, %s);" % (v, self.expr(1))
        if k == 6:
            return "dec(%s);" % v
        return "if %s then %s := %s else %s := %s;" % (
            self.cond(), v, self.expr(1), v, self.expr(1))


class Routine:
    pass


def bounds_of(rng, tn, friendly):
    t = ref.TYPES[tn]
    full = (t.lo, t.hi)
    k = rng.random()
    if friendly:
        k = 0.3  # (small bounds: the wide types hold what is computed, so most checks are proved)
    if k < 0.2:
        return None
    if k < 0.5:
        lo, hi = rng.choice(SMALL)
    else:
        a, b = sorted(rng.choice(ref.EDGES[tn] + [t.lo, t.hi]) for _ in range(2))
        lo, hi = a, b
    lo, hi = max(lo, full[0]), min(hi, full[1])
    return (lo, hi) if lo <= hi else full


def make_routine(rng, n, first_line):
    """A routine named R<n> as lines of text (its first line is number first_line)."""
    rt = Routine()
    rt.name = "R%d" % n
    rt.is_func = rng.random() < 0.4
    names = ["x", "y", "z"][: rng.randrange(1, 4)]
    rt.params = [(p, rng.choice(TYPENAMES)) for p in names]
    friendly = rng.random() < 0.6
    rt.bounds = {p: bounds_of(rng, t, friendly) for p, t in rt.params}
    locs = [("l%d" % i, rng.choice(["int64", "longint"] if friendly else TYPENAMES))
            for i in range(rng.randrange(1, 3))]
    rt.locals = locs
    rt.rtype = rng.choice(TYPENAMES) if rt.is_func else None
    targets = list(locs) + ([("Result", rt.rtype)] if rt.is_func else [])
    g = VGen(rng, rt.params, targets)
    g.small = friendly
    lines = []
    head = "%s %s(%s)%s;" % ("function" if rt.is_func else "procedure", rt.name,
                             "; ".join("%s: %s" % (p, t) for p, t in rt.params),
                             ": " + rt.rtype if rt.is_func else "")
    lines.append(head)
    reqs = []
    for p, t in rt.params:
        b = rt.bounds[p]
        if b:
            reqs.append("(%s >= %s) and (%s <= %s)" % (p, ref.lit(b[0]), p, ref.lit(b[1])))
    if reqs:
        lines.append("  requires " + " and ".join(reqs) + ";")
    rt.req_line = len(lines) + first_line - 1 if reqs else None
    lines.append("var " + " ".join("%s: %s;" % (n_, t) for n_, t in locs))
    lines.append("begin")
    rt.begin_line = len(lines) + first_line - 1
    body = []
    gi = VGen(rng, rt.params, [])  # (a local is read only after it is written)
    for n_, t in locs:
        body.append("%s := %s;" % (n_, gi.expr(1)))
    if rt.is_func:
        body.append("Result := %s;" % gi.expr(1))
    for _ in range(rng.randrange(1, 5)):
        body.append(g.assign())
    rt.body = body
    rt.conds = [g.cond() for _ in range(rng.randrange(6, 14))]
    rt.vg = g
    rt.gi = gi
    rt.header = lines
    rt.first_line = first_line
    return rt


def finish(rt, asserts, ens):
    """The lines of the routine, with the chosen asserts and the ensures."""
    lines = list(rt.header)
    if ens:
        # (an ensures goes before `var`, after the requires)
        lines.insert(len(lines) - 2, "  ensures " + ens + ";")
    rt.ens = ens
    rt.ens_line = rt.first_line + len(lines) - 3 if ens else None
    rt.begin_line = rt.first_line + len(lines) - 1
    for b in rt.body:
        lines.append("  " + b)
    for a in asserts:
        lines.append("  Assert(%s);" % a)
    lines.append("end;")
    rt.end_line = rt.first_line + len(lines) - 1
    rt.lines = lines
    return lines


def interp_text(rt, inputs, tail=""):
    """The routine as a program for the interpreter, line for line as in the file: the
    declarations are on line 1, the inputs on the line of `begin` and the ensures (as an assert)
    on the line of the last `end`."""
    decl = "program t; var %s %s %s" % (
        " ".join("%s: %s;" % (p, t) for p, t in rt.params),
        " ".join("%s: %s;" % (n, t) for n, t in rt.locals),
        ("result: %s;" % rt.rtype) if rt.is_func else "")
    lines = [""] * (rt.begin_line - 1)
    lines[0] = decl
    lines.append("begin " + " ".join("%s := %s;" % (p, ref.lit(inputs[p])) for p, _ in rt.params))
    rt_body = rt.lines[rt.begin_line - rt.first_line + 1: -1]
    lines += rt_body
    end = ("assert(%s); " % rt.ens if rt.ens else "") + tail + "end."
    lines.append(end)
    assert len(lines) == rt.end_line, (len(lines), rt.end_line)
    return "\n".join(lines) + "\n"


def run(rt, inputs, tail=""):
    """None if the routine runs to its end, else (kind, line)."""
    out, end, rules = ref.interpret(interp_text(rt, inputs, tail))
    return out, end


def sample(rt, rng, n):
    cands = {}
    for p, t in rt.params:
        ty = ref.TYPES[t]
        b = rt.bounds[p] or (ty.lo, ty.hi)
        vals = {b[0], b[1], min(max(0, b[0]), b[1]), min(max(1, b[0]), b[1]), min(max(-1, b[0]), b[1])}
        vals |= {v for v in ref.EDGES[t] if b[0] <= v <= b[1]}
        cands[p] = sorted(vals), b
    for _ in range(n):
        yield {p: (rng.choice(vs) if rng.random() < 0.5 else rng.randint(*b))
               for p, (vs, b) in cands.items()}


def choose_properties(rt, rng):
    """Asserts and an ensures that held on every sampled input (they are what the solver is
    asked to prove; the ones that do not hold are refuted, with values the interpreter replays)."""
    ins = list(sample(rt, rng, 6))
    good = []
    for c in rt.conds:
        finish(rt, [], None)
        ok = True
        for i in ins:
            out, end = run(rt, i, "writeln(%s); " % c)
            if end or out.strip() != "TRUE":
                ok = False
                break
        if ok:
            good.append(c)
    # (a property that holds on the samples, and some that may not)
    asserts = good[:rng.randrange(0, 3)] + ([rng.choice(rt.conds)] if rng.random() < 0.3 else [])
    ens = None
    if rt.is_func and rng.random() < 0.7:
        ens = "Result %s %s" % (rng.choice(["=", "<>", "<", "<=", ">", ">="]), rt.gi.expr(1))
    return asserts, ens


def make_file(seed, n_routines):
    rng = random.Random(seed)
    lines = ["program vr;"]
    rts = []
    for i in range(n_routines):
        rt = make_routine(rng, i, len(lines) + 1)
        asserts, ens = choose_properties(rt, rng)
        lines += finish(rt, asserts, ens)
        rts.append(rt)
    lines += ["begin", "end."]
    return "\n".join(lines) + "\n", rts


LINE = re.compile(r"^(?P<file>.+?):(?P<line>\d+)(?::(?P<col>\d+))?: (?P<status>proved|failed|unknown)\s+"
                  r"(?P<name>\w+)(?:: (?P<what>.*)| \((?P<n>\d+) checks?\))?$")
WHEN = re.compile(r"^\s+when (.*)$")


def parse(text):
    """The answers of p3 verify: [(status, name, line, what, {var: value})]."""
    res = []
    for ln in text.splitlines():
        m = LINE.match(ln)
        if m:
            res.append([m["status"], m["name"], int(m["line"]), m["what"] or "", {}, m["col"]])
            continue
        m = WHEN.match(ln)
        if m and res:
            for part in m.group(1).split(", "):
                k, _, v = part.partition(" = ")
                try:
                    res[-1][4][k] = int(v)
                except ValueError:
                    res[-1][4][k] = v
    return res


def verify(comp, path):
    try:
        p = subprocess.run(shlex.split(comp, posix=os.name != "nt") + ["--mode=objfpc", "verify", "--timeout=3", path],
                           capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        return None
    return p.stdout


def one(args, i):
    seed = args.seed * 1000003 + i
    src, rts = make_file(seed, args.routines)
    by = {rt.name: rt for rt in rts}
    findings = []
    stats = {"proved": 0, "failed": 0, "unknown": 0, "runs": 0, "replays": 0}
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        path = os.path.join(tmp, "vr.pas")
        with open(path, "w") as f:
            f.write(src)
        outs = {}
        for tag, comp in (("p3", args.p3), ("self", args.self_)):
            if comp:
                o = verify(comp, path)
                if o is None:
                    return ("timeout", i, src, tag, stats)
                outs[tag] = o.replace(path, "vr.pas")
    if len(outs) == 2:
        # (a solver that gives up under load is not an answer: compare what both decided)
        a, b = ({(e[1], e[2], e[5]): e for e in parse(outs[t]) if "gave up" not in e[3]} for t in ("p3", "self"))
        for key in sorted(set(a) & set(b)):
            if a[key] != b[key]:
                findings.append("p3 and p3-self answer differently:\n   p3:   %s\n   self: %s" % (
                    a[key], b[key]))
    answers = parse(outs.get("p3", outs.get("self")))
    rng = random.Random(seed ^ 0x5eed)
    for status, name, line, what, when, _col in answers:
        rt = by.get(name)
        if rt is None:
            continue
        stats[status] += 1
        if status == "proved":
            for inp in sample(rt, rng, args.inputs):
                stats["runs"] += 1
                try:
                    out, end = run(rt, inp)
                except ref.Outside as e:
                    findings.append("%s: outside the interpreter: %s" % (name, e))
                    break
                if end:
                    findings.append("%s proved, but it fails at line %d (%s) with %s" % (
                        name, end[1], end[0], inp))
                    break
        elif status == "failed" and not when:
            stats["nowitness"] = stats.get("nowitness", 0) + 1  # (no values were shown)
        elif status == "failed":
            inp = {}
            try:
                for p, t in rt.params:
                    inp[p] = when[p]
            except KeyError:
                # (a parameter that the answer does not name: any value will do)
                for p, t in rt.params:
                    inp.setdefault(p, when.get(p, 0))
            for p, t in rt.params:
                b = rt.bounds[p]
                if b and not b[0] <= inp[p] <= b[1]:
                    findings.append("%s: the values shown break the requires: %s = %s" % (name, p, inp[p]))
            stats["replays"] += 1
            try:
                out, end = run(rt, inp)
            except ref.Outside as e:
                findings.append("%s: outside the interpreter: %s" % (name, e))
                continue
            # (the interpreter checks the ensures where the routine ends)
            want = rt.end_line if what.startswith("ensures") or line == rt.ens_line else line
            if end is None:
                findings.append("%s failed (%s at line %d) with %s, but it runs to its end" % (
                    name, what, line, inp))
            elif end[1] != want:
                findings.append("%s failed (%s at line %d) with %s, but the interpreter stops at "
                                "line %d (%s)" % (name, what, line, inp, end[1], end[0]))
    return ("finding" if findings else "same", i, src, "\n".join(findings), stats)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--p3", required=True)
    ap.add_argument("--self", dest="self_")
    ap.add_argument("--count", type=int, default=100)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--routines", type=int, default=12, help="routines in a file")
    ap.add_argument("--inputs", type=int, default=60, help="inputs tried for a proved routine")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--out", default="p3-verify-reference-out")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    total = {}
    counts = {}
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as ex:
        for kind, i, src, text, stats in ex.map(lambda i: one(args, i), range(args.count)):
            counts[kind] = counts.get(kind, 0) + 1
            for k, v in stats.items():
                total[k] = total.get(k, 0) + v
            if kind != "same":
                name = os.path.join(args.out, "vr%04d.%s" % (i, kind))
                with open(name + ".pas", "w") as f:
                    f.write(src)
                with open(name + ".txt", "w") as f:
                    f.write(text + "\n")
                print(kind, name + ".pas")
    print("%d files: %s" % (args.count, ", ".join("%d %s" % (v, k) for k, v in sorted(counts.items()))))
    print("(%d failed answers showed no values)" % total.get("nowitness", 0))
    print("routines: %d proved (%d runs of the interpreter), %d failed (%d replays), %d unknown" % (
        total.get("proved", 0), total.get("runs", 0), total.get("failed", 0), total.get("replays", 0),
        total.get("unknown", 0)))
    return 1 if counts.get("finding") else 0


if __name__ == "__main__":
    sys.exit(main())
