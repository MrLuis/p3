#!/usr/bin/env python3
"""Generates random valid Pascal programs for differential testing of the
two compilers' code generation (SELFHOST.md S10): the C++ p3 and the
self-hosted one must write identical --emit-llvm output for each.

  utils/gen-pascal.py [--mode iso|tp|checks] [--seed N] [--count N] --out DIR

Programs use typed expressions over integers of several sizes, reals,
booleans, chars, enumerations, subranges, sets, arrays, records, pointers,
short strings (Turbo mode), nested routines with value/var parameters and
functions, every statement form (if, case, while, repeat, for, with, goto
in ISO mode), and write the values they compute. Loops are bounded, so the
programs terminate; runtime errors (range, overflow) may happen and are
part of the behavior.

--mode checks writes objfpc programs for fuzzing the removal of range and
overflow checks instead (utils/check-elision-fuzz.py): loops over dynamic
arrays, a static array, a string and spans, with indices such as i-1, i+1,
Length(a)-1-i and bounds off by one, arithmetic that may overflow, and sums
that end within a few units of their type's limit.
"""
import argparse
import os
import random


class Gen:
    def __init__(self, rng, mode):
        self.r = rng
        self.tp = mode == "tp"
        self.lines = []
        self.indent = 0
        self.counter = 0
        # name -> type (simple type names: integer, real, boolean, char,
        # color, small, int64/byte/word/... (tp), str (tp), arr, rec, set, ptr)
        self.scopes = [{}]
        self.loop_vars = []
        self.params = set()  # not allowed as for control variables
        self.depth = 0

    # --- output ---
    def emit(self, s):
        self.lines.append("  " * self.indent + s)

    def fresh(self, prefix):
        self.counter += 1
        return "%s%d" % (prefix, self.counter)

    def vars_of(self, types):
        out = []
        for scope in self.scopes:
            for n, t in scope.items():
                if t in types and n not in self.loop_vars:
                    out.append(n)
        return out

    # --- types ---
    def int_types(self):
        if self.tp:
            return ["integer", "int64", "byte", "word", "shortint", "smallint", "cardinal"]
        return ["integer"]

    # --- expressions ---
    def int_lit(self):
        return str(self.r.choice([0, 1, 2, 3, 7, 10, 42, 100, 255, 1000, 32767]))

    def int_expr(self, d=0):
        r = self.r
        if d > 3 or r.random() < 0.3:
            vs = self.vars_of(self.int_types() + ["small"])
            if vs and r.random() < 0.6:
                return r.choice(vs)
            return self.int_lit()
        k = r.randrange(12)
        a = self.int_expr(d + 1)
        b = self.int_expr(d + 1)
        if k == 0:
            return "(%s + %s)" % (a, b)
        if k == 1:
            return "(%s - %s)" % (a, b)
        if k == 2:
            return "(%s * %s)" % (a, b)
        if k == 3:
            return "(%s div %s)" % (a, r.choice(["3", "7", "(abs(%s) + 1)" % b]))
        if k == 4:
            return "(%s mod %s)" % (a, r.choice(["5", "16", "(abs(%s) + 1)" % b]))
        if k == 5:
            return "abs(%s)" % a
        if k == 6:
            return "sqr(%s mod 100)" % a
        if k == 7:
            return "ord(%s)" % self.char_expr(d + 1)
        if k == 8:
            return "trunc(%s)" % self.real_expr(d + 1)
        if k == 9:
            return "(-%s)" % a
        if k == 10 and self.tp:
            return "(%s %s %s)" % (a, r.choice(["and", "or", "xor", "shl", "shr"]),
                                   r.choice(["1", "3", b]))
        if k == 11:
            vs = self.vars_of(["arr"])
            if vs:
                return "%s[%d]" % (r.choice(vs), r.randint(1, 5))
            vs = self.vars_of(["rec"])
            if vs:
                return "%s.count" % r.choice(vs)
        return "ord(%s)" % self.bool_expr(d + 1)

    def real_expr(self, d=0):
        r = self.r
        if d > 3 or r.random() < 0.3:
            vs = self.vars_of(["real"])
            if vs and r.random() < 0.6:
                return r.choice(vs)
            return r.choice(["0.5", "1.0", "2.5", "3.14159", "0.1", "100.0", "1e3",
                             "123456.0", "1234567.0"])
        k = r.randrange(8)
        a = self.real_expr(d + 1)
        b = self.real_expr(d + 1)
        if k == 0:
            return "(%s + %s)" % (a, b)
        if k == 1:
            return "(%s - %s)" % (a, b)
        if k == 2:
            return "(%s * %s)" % (a, b)
        if k == 3:
            return "(%s / (abs(%s) + 1.0))" % (a, b)
        if k == 4:
            return "sqrt(abs(%s))" % a
        if k == 5:
            return r.choice(["sin", "cos", "arctan"]) + "(%s)" % a
        if k == 6:
            return "(%s + %s)" % (self.int_expr(d + 1), a)
        return "abs(%s)" % a

    def bool_expr(self, d=0):
        r = self.r
        if d > 3 or r.random() < 0.25:
            vs = self.vars_of(["boolean"])
            if vs and r.random() < 0.5:
                return r.choice(vs)
            return r.choice(["true", "false"])
        k = r.randrange(9)
        if k == 0:
            return "(%s %s %s)" % (self.int_expr(d + 1), r.choice(["<", "<=", "=", "<>", ">", ">="]),
                                   self.int_expr(d + 1))
        if k == 1:
            return "(%s and %s)" % (self.bool_expr(d + 1), self.bool_expr(d + 1))
        if k == 2:
            return "(%s or %s)" % (self.bool_expr(d + 1), self.bool_expr(d + 1))
        if k == 3:
            return "not %s" % self.bool_expr(d + 1)
        if k == 4:
            return "odd(%s)" % self.int_expr(d + 1)
        if k == 5:
            return "(%s < %s)" % (self.real_expr(d + 1), self.real_expr(d + 1))
        if k == 6:
            vs = self.vars_of(["set"])
            if vs:
                return "(%d in %s)" % (r.randint(0, 40), r.choice(vs))
        if k == 7:
            return "(%s = %s)" % (self.char_expr(d + 1), self.char_expr(d + 1))
        if k == 8:
            vs = self.vars_of(["color"])
            if vs:
                return "(%s > %s)" % (r.choice(vs), r.choice(["red", "green", "blue"]))
        return "true"

    def char_expr(self, d=0):
        r = self.r
        vs = self.vars_of(["char"])
        k = r.randrange(4)
        if k == 0 and vs:
            return r.choice(vs)
        if k == 1:
            return "chr(%d + %s mod 26)" % (65, "abs(%s)" % self.int_expr(d + 1))
        if k == 2 and self.tp:
            return "upcase(%s)" % r.choice(["'a'", "'z'", "'Q'"])
        return r.choice(["'a'", "'b'", "'Z'", "' '", "'0'"])

    def set_expr(self, d=0):
        r = self.r
        vs = self.vars_of(["set"])
        k = r.randrange(5)
        if k == 0 and vs:
            return r.choice(vs)
        if k == 1:
            return "[%d..%d]" % (r.randint(0, 10), r.randint(5, 40))
        if k == 2 and vs:
            return "(%s %s %s)" % (r.choice(vs), r.choice(["+", "*", "-"]), self.set_expr(d + 1))
        return "[%s]" % ", ".join(str(r.randint(0, 40)) for _ in range(r.randint(0, 4)))

    def str_expr(self, d=0):
        r = self.r
        vs = self.vars_of(["str"])
        k = r.randrange(5)
        if k == 0 and vs:
            return r.choice(vs)
        if k == 1 and vs and d < 2:
            return "(%s + %s)" % (r.choice(vs), self.str_expr(d + 1))
        if k == 2 and vs:
            return "copy(%s, 1, %d)" % (r.choice(vs), r.randint(0, 5))
        return r.choice(["'hello'", "'x'", "''", "'Pascal!'"])

    # --- statements ---
    def assign(self):
        r = self.r
        choices = []
        for n in self.vars_of(self.int_types()):
            choices.append((n, "int"))
        for n in self.vars_of(["real"]):
            choices.append((n, "real"))
        for n in self.vars_of(["boolean"]):
            choices.append((n, "bool"))
        for n in self.vars_of(["char"]):
            choices.append((n, "char"))
        for n in self.vars_of(["set"]):
            choices.append((n, "set"))
        for n in self.vars_of(["str"]):
            choices.append((n, "str"))
        for n in self.vars_of(["arr"]):
            choices.append(("%s[%d]" % (n, r.randint(1, 5)), "int"))
        for n in self.vars_of(["rec"]):
            choices.append(("%s.count" % n, "int"))
            choices.append(("%s.weight" % n, "real"))
        for n in self.vars_of(["small"]):
            choices.append((n, "small"))
        for n in self.vars_of(["color"]):
            choices.append((n, "color"))
        if not choices:
            return
        target, kind = r.choice(choices)
        if kind == "int":
            v = self.int_expr()
            if self.tp:
                v = "(%s) mod 100" % v  # keep narrow types mostly in range
            self.emit("%s := %s;" % (target, v))
        elif kind == "real":
            self.emit("%s := %s;" % (target, self.real_expr()))
        elif kind == "bool":
            self.emit("%s := %s;" % (target, self.bool_expr()))
        elif kind == "char":
            self.emit("%s := %s;" % (target, self.char_expr()))
        elif kind == "set":
            self.emit("%s := %s;" % (target, self.set_expr()))
        elif kind == "str":
            self.emit("%s := %s;" % (target, self.str_expr()))
        elif kind == "small":
            self.emit("%s := %d + abs(%s) mod 10;" % (target, 1, self.int_expr()))
        else:
            self.emit("%s := %s;" % (target, r.choice(["red", "green", "blue", "succ(red)"])))

    def write_stmt(self):
        r = self.r
        items = []
        for _ in range(r.randint(1, 3)):
            k = r.randrange(6)
            if k == 0:
                items.append(self.int_expr())
            elif k == 1:
                items.append("%s:0:3" % self.real_expr())
            elif k == 2:
                items.append(self.bool_expr())
            elif k == 3:
                items.append(self.char_expr())
            elif k == 4 and self.tp and self.vars_of(["str"]):
                items.append(r.choice(self.vars_of(["str"])))
            else:
                items.append("'%s'" % r.choice(["a", "value", " = ", "ok"]))
        self.emit("writeln(%s);" % ", ".join(items))

    def statement(self):
        r = self.r
        self.depth += 1
        k = r.randrange(14) if self.depth < 4 else r.randrange(3)
        if k in (0, 1):
            self.assign()
        elif k == 2:
            self.write_stmt()
        elif k == 3:
            self.emit("if %s then" % self.bool_expr())
            self.block_stmt()
            if r.random() < 0.5:
                self.emit("else")
                self.block_stmt()
            self.lines[-1] += ""
            self.emit(";")
        elif k == 4:
            # ISO: the control variable is a local of the current routine
            vs = [v for v, t in self.scopes[-1].items()
                  if t == "integer" and v not in self.loop_vars and v not in self.params]
            if vs:
                v = r.choice(vs)
                self.loop_vars.append(v)
                lo, hi = r.randint(-2, 3), r.randint(0, 6)
                if r.random() < 0.5:
                    self.emit("for %s := %d to %d do" % (v, lo, hi))
                else:
                    self.emit("for %s := %d downto %d do" % (v, hi, lo))
                self.block_stmt()
                self.emit(";")
                self.loop_vars.remove(v)
        elif k == 5:
            c = self.fresh_counter()
            self.emit("%s := 0;" % c)
            self.emit("while (%s < %d) and %s do" % (c, r.randint(1, 5), self.bool_expr()))
            self.emit("begin")
            self.indent += 1
            self.emit("%s := %s + 1;" % (c, c))
            self.statement()
            self.indent -= 1
            self.emit("end;")
        elif k == 6:
            c = self.fresh_counter()
            self.emit("%s := 0;" % c)
            self.emit("repeat")
            self.indent += 1
            self.emit("%s := %s + 1;" % (c, c))
            self.statement()
            self.indent -= 1
            self.emit("until (%s >= %d) or %s;" % (c, r.randint(1, 4), self.bool_expr()))
        elif k == 7:
            self.emit("case abs(%s) mod 6 of" % self.int_expr())
            self.indent += 1
            labels = list(range(6))
            r.shuffle(labels)
            used = 0
            while used < len(labels):
                n = r.randint(1, 2)
                ls = labels[used:used + n]
                used += n
                self.emit("%s:" % ", ".join(str(x) for x in ls))
                self.indent += 1
                self.block_stmt()
                self.emit(";")
                self.indent -= 1
            self.indent -= 1
            self.emit("end;")
        elif k == 8:
            vs = self.vars_of(["rec"])
            if vs:
                self.emit("with %s do" % r.choice(vs))
                self.emit("begin")
                self.indent += 1
                self.emit("count := count + %s;" % self.int_lit())
                self.emit("weight := weight * 0.5;")
                self.indent -= 1
                self.emit("end;")
        elif k == 9 and self.routines:
            self.call_stmt()
        elif k == 10:
            vs = self.vars_of(["ptr"])
            if vs:
                p = r.choice(vs)
                self.emit("new(%s);" % p)
                self.emit("%s^ := %s;" % (p, self.int_expr()))
                self.emit("writeln(%s^);" % p)
                self.emit("dispose(%s);" % p)
        elif k == 11 and self.tp:
            vs = self.vars_of(["str"])
            if vs:
                s = r.choice(vs)
                self.emit("writeln(length(%s), ' ', pos('l', %s));" % (s, s))
        elif k == 12:
            vs = self.vars_of(["integer"])
            if vs and self.tp:
                self.emit("inc(%s, %d);" % (r.choice(vs), r.randint(1, 5)))
        else:
            self.assign()
        self.depth -= 1

    def fresh_counter(self):
        # one counter per nesting depth: inner loops never reset outer ones
        return self.counters[-1][min(self.depth, 7)]

    def block_stmt(self):
        self.emit("begin")
        self.indent += 1
        for _ in range(self.r.randint(1, 3)):
            self.statement()
        self.indent -= 1
        self.emit("end")

    def call_stmt(self):
        r = self.r
        name, params, is_func = r.choice(self.routines)
        args = []
        for kind, byref in params:
            if byref:
                vs = self.vars_of(["integer"])
                if not vs:
                    return
                args.append(r.choice(vs))
            elif kind == "integer":
                args.append(self.int_expr())
            else:
                args.append(self.real_expr())
        call = name + ("(%s)" % ", ".join(args) if args else "")
        if is_func:
            self.emit("writeln(%s);" % call)
        else:
            self.emit("%s;" % call)

    # --- declarations ---
    def var_decls(self, scope, n):
        r = self.r
        decls = []
        for _ in range(n):
            t = r.choice(self.int_types() * 2 + ["real", "boolean", "char", "set", "arr",
                                                  "rec", "small", "color", "ptr"] +
                         (["str"] if self.tp else []))
            name = self.fresh("v")
            scope[name] = t
            pascal = {"set": "set of 0..63", "arr": "array[1..5] of integer",
                      "rec": "rec", "small": "1..10", "color": "color",
                      "ptr": "^integer", "str": "string[20]"}.get(t, t)
            decls.append("%s: %s;" % (name, pascal))
        return decls

    def routine(self, depth):
        r = self.r
        is_func = r.random() < 0.5
        name = self.fresh("f" if is_func else "p")
        params = []
        ptext = []
        local = {}
        for _ in range(r.randint(0, 3)):
            pn = self.fresh("a")
            kind = r.choice(["integer", "real"])
            byref = kind == "integer" and r.random() < 0.4
            params.append((kind, byref))
            local[pn] = kind
            self.params.add(pn)
            ptext.append(("var " if byref else "") + "%s: %s" % (pn, kind))
        if is_func and not params:
            # parameterless functions are fine in Pascal, but keep calls simple
            pn = self.fresh("a")
            params.append(("integer", False))
            local[pn] = "integer"
            self.params.add(pn)
            ptext.append("%s: integer" % pn)
        head = ("function " if is_func else "procedure ") + name
        if ptext:
            head += "(" + "; ".join(ptext) + ")"
        if is_func:
            head += ": integer"
        self.emit(head + ";")
        self.scopes.append(local)
        decls = self.var_decls(local, r.randint(1, 3))
        counter = [self.fresh("c") for _ in range(8)]
        for c in counter:
            local[c] = "counter"
        decls.append("%s: integer;" % ", ".join(counter))
        self.emit("var")
        self.indent += 1
        for d in decls:
            self.emit(d)
        self.indent -= 1
        saved = self.routines
        self.routines = list(saved)
        if depth < 2 and r.random() < 0.4:
            self.routine(depth + 1)
        self.counters.append(counter)
        self.emit("begin")
        self.indent += 1
        for n, t in local.items():
            if t == "ptr":
                self.emit("%s := nil;" % n)
        for _ in range(r.randint(1, 4)):
            self.statement()
        if is_func:
            self.emit("%s := %s;" % (name, self.int_expr()))
        self.indent -= 1
        self.emit("end;")
        self.counters.pop()
        self.routines = saved
        self.scopes.pop()
        self.routines.append((name, params, is_func))

    def program(self):
        r = self.r
        self.routines = []
        self.counters = []
        self.emit("program gen(output);")
        self.emit("type")
        self.emit("  color = (red, green, blue, yellow);")
        self.emit("  rec = record count: integer; weight: real; tag: char end;")
        g = self.scopes[0]
        decls = self.var_decls(g, r.randint(3, 8))
        counter = [self.fresh("c") for _ in range(8)]
        for c in counter:
            g[c] = "counter"
        decls.append("%s: integer;" % ", ".join(counter))
        self.emit("var")
        self.indent += 1
        for d in decls:
            self.emit(d)
        self.indent -= 1
        for _ in range(r.randint(0, 3)):
            self.routine(0)
        self.counters.append(counter)
        self.emit("begin")
        self.indent += 1
        for n, t in g.items():
            if t == "ptr":
                self.emit("%s := nil;" % n)
        for _ in range(r.randint(3, 10)):
            self.statement()
        self.indent -= 1
        self.emit("end.")
        return "\n".join(self.lines) + "\n"


class ChecksGen:
    """A program of procedures whose loops index arrays with offsets (i-1,
    i+1, Length(a)-1-i) over bounds that are right, or, now and then, one
    off, so that a check the compiler removes wrongly shows as a program that
    goes on where it must stop. A runtime error ends the program, so most
    loops are right: the program then runs on to its other loops."""

    def __init__(self, rng):
        self.r = rng
        self.lines = []
        self.indent = 0
        self.loops = 0
        self.bad_loop = rng.choice([-1, -1] + list(range(0, 14)))

    def emit(self, s):
        self.lines.append("  " * self.indent + s)

    def off(self, c):
        return "" if c == 0 else (" + %d" % c if c > 0 else " - %d" % -c)

    def wrong(self, p=0.5):
        """One loop of the program, chosen at random, is one off (most
        programs are right throughout, to run all their loops)."""
        return self.bad_loop == self.loops and self.r.random() < p

    def bounds(self, lo, hi):
        """lo and hi as source text, one off now and then."""
        r = self.r
        lo, hi = str(lo), str(hi)
        if self.wrong():
            lo = "%s - 1" % lo
        if self.wrong():
            hi = "%s + 1" % hi
        return lo, hi

    def offsets(self):
        r = self.r
        return sorted(set(r.choice([-2, -1, 0, 0, 1, 2]) for _ in range(r.randint(1, 3))))

    def valid(self, length, offs, base, rev):
        """The range of i for which every base + i + c (reversed:
        base + L-1 - i + c) is an index of an array of the given length
        expression, as (lo, hi) text; base is the first index."""
        mn, mx = min(offs), max(offs)
        if not rev:
            lo = base + max(0, -mn)
            hi = "%s%s" % (length, self.off(base - 1 - max(0, mx)))
        else:
            lo = max(0, mx)
            hi = "%s%s" % (length, self.off(-1 + min(0, mn)))
        return lo, hi

    def element(self, arr, v, c, rev, length):
        ix = "%s - 1 - %s%s" % (length, v, self.off(c)) if rev else "%s%s" % (v, self.off(c))
        return "%s[%s]" % (arr, ix) if arr != "s" else "Ord(s[%s])" % ix

    def stmt(self, arrs, v, offs, rev, length, ints=True):
        """One statement using the arrays arrs (all as long as length)."""
        r = self.r
        el = lambda: self.element(r.choice(arrs), v, r.choice(offs), rev, length)
        tg = lambda: self.element(r.choice([a for a in arrs if a != "s"] or ["a"]),
                                  v, r.choice(offs), rev, length)
        k = r.randint(0, 9)
        if k <= 2:
            return "x := x + %s;" % el()
        if k == 3 and "s" not in arrs:
            return "%s := x + %s;" % (tg(), v)
        if k == 4 and "s" not in arrs:
            return "%s := %s;" % (tg(), el())
        if k == 5:
            return "y := y mod 100003 * %d + %s;" % (r.choice([3, 7, 1000, 65537]), el())
        if k == 6:
            return "x := x mod 1000 * %d + %s;" % (r.choice([2, 3, 10, 1000, 100000, 3000000]), v)
        if k == 7:
            return "bt := (x mod 7 + 7) mod 7 + %s;" % r.choice(["3", "20", "1"])
        if k == 8:
            return "if %s > 0 then x := x + %s;" % (el(), v)
        return "x := x - %s;" % el()

    def loop(self):
        r = self.r
        self.loops += 1
        kind = r.choice(["dyn", "dyn", "dyn", "dyn", "st", "str", "span", "mm", "while"])
        offs = self.offsets()
        rev = r.random() < 0.25 and kind in ("dyn", "st", "span")
        if kind in ("dyn", "while"):
            length, arrs, base = "Length(a)", ["a", "b"], 0
        elif kind == "st":
            length, arrs, base = "8", ["st"], 0
        elif kind == "span":
            length, arrs, base = "Length(sp)", ["sp"], 0
        elif kind == "str":
            length, arrs, base = "Length(s)", ["s"], 1
        else:
            length, arrs, base = "3", ["mm"], 0
        lo, hi = self.valid(length, offs, base, rev)
        lo, hi = self.bounds(lo, hi)
        down = r.random() < 0.2
        if kind == "mm":
            jo = self.offsets()
            jlo, jhi = self.valid("4", jo, 0, False)
            jlo, jhi = self.bounds(jlo, jhi)
            self.emit("for i := %s to %s do" % (lo, hi))
            self.emit("  for j := %s to %s do" % (jlo, jhi))
            self.emit("  begin")
            self.indent += 2
            for _ in range(r.randint(1, 3)):
                a = "mm[i%s][j%s]" % (self.off(r.choice(offs)), self.off(r.choice(jo)))
                t = r.randint(0, 3)
                self.emit({0: "x := x + %s;", 1: "%s := x + i;", 2: "y := y * 3 + %s;",
                           3: "x := x - %s;"}[t] % a)
            self.indent -= 2
            self.emit("  end;")
            return
        if kind == "while":
            self.emit("i := %s;" % lo)
            self.emit("while i <= %s do" % hi)
        elif down:
            self.emit("for i := %s downto %s do" % (hi, lo))
        else:
            self.emit("for i := %s to %s do" % (lo, hi))
        self.emit("begin")
        self.indent += 1
        for _ in range(r.randint(1, 3)):
            self.emit(self.stmt(arrs, "i", offs, rev, length))
        if kind == "while":
            self.emit("Inc(i);")
        self.indent -= 1
        self.emit("end;")

    def statement(self):
        r = self.r
        k = r.randint(0, 9)
        if k <= 6:
            self.loop()
        elif k == 7:
            self.emit("sp := a[%s..%s];" % self.bounds(0, "Length(a) - 1"))
        elif k == 8:
            self.emit("SetLength(a, %s); SetLength(b, Length(a));" % r.choice(["2", "3", "n", "n + 1"]))
            self.emit("for i := 0 to Length(a) - 1 do begin a[i] := (i * 7 + 3) mod 11 - 5; b[i] := i - 3; end;")
            self.emit("if Length(a) > 0 then sp := a[0..Length(a) - 1];")
        else:
            self.emit("WriteLn('s ', x, ' ', y, ' ', bt);")

    def routine(self, num):
        r = self.r
        self.emit("procedure P%d(n: Integer);" % num)
        self.emit("var")
        self.emit("  a, b: TInts;")
        self.emit("  mm: array of TInts;")
        self.emit("  st: TRow;")
        self.emit("  s: string;")
        self.emit("  sp: specialize TSpan<Integer>;")
        self.emit("  i, j, x: Integer;")
        self.emit("  y: Int64;")
        self.emit("  bt: Byte;")
        self.emit("begin")
        self.indent += 1
        self.emit("x := 0; y := 1; bt := 0;")
        self.emit("SetLength(a, %d); SetLength(b, Length(a));" % r.randint(1, 9))
        self.emit("for i := 0 to Length(a) - 1 do begin a[i] := (i * 7 + 3) mod 11 - 5; b[i] := i - 3; end;")
        self.emit("SetLength(mm, 3);")
        self.emit("for i := 0 to 2 do begin SetLength(mm[i], 4); for j := 0 to 3 do mm[i][j] := i * 4 + j - 5; end;")
        self.emit("for i := 0 to 7 do st[i] := i * 3 - 5;")
        self.emit("s := 'checks and ranges';")
        self.emit("sp := a[0..Length(a) - 1];")
        for _ in range(r.randint(2, 6)):
            self.statement()
        self.emit("WriteLn(x, ' ', y, ' ', bt);")
        self.indent -= 1
        self.emit("end;")
        self.emit("")

    INTS = {"ShortInt": (-128, 127), "Byte": (0, 255),
            "SmallInt": (-32768, 32767), "Word": (0, 65535),
            "Integer": (-2**31, 2**31 - 1), "Cardinal": (0, 2**32 - 1),
            "Int64": (-2**63, 2**63 - 1)}

    def sums(self, num):
        """A sum of elements at the ends of their type, that starts so that it
        ends within a few units of its own type's limit (R15b): what a loop
        can add at most decides whether the overflow check is needed, and one
        iteration or unit more must still fail."""
        r = self.r
        et = r.choice(["ShortInt", "Byte", "SmallInt", "Word", "Integer", "Cardinal"])
        elo, ehi = self.INTS[et]
        xt = r.choice(["SmallInt", "Integer", "Integer", "Int64", "Int64"])
        xlo, xhi = self.INTS[xt]
        trips = r.randint(1, 40)
        up = r.random() < 0.6 or elo == 0
        # form: the text of the new value, and the most it adds (up) or takes
        el, small = "u[i and 3]", r.randint(0, 9)
        forms = [("x + %s" % el, ehi, elo), ("%s + x" % el, ehi, elo),
                 ("x - %s" % el, -elo, -ehi), ("x + %s + %d" % (el, small), ehi + small, elo + small),
                 ("x + (%s and 7)" % el, 7, 0), ("x + (i mod 5)", None, 0),
                 ("x + %s - k" % el, ehi + 3, elo - 3)]
        text, most, least = r.choice(forms)
        if most is None:
            most = 4
        step = most if up else least
        start = (xhi if step > 0 else xlo) - trips * step + r.choice([-2, -1, 0, 0, 0, 1, 2])
        # The literal must fit; a sum of narrow steps may not reach the limit.
        start = max(xlo + 1, min(xhi, start))
        self.emit("procedure S%d(n: Integer);" % num)
        self.emit("var i, k: Integer; x: %s; u: array[0..3] of %s;" % (xt, et))
        self.emit("begin")
        self.indent += 1
        self.emit("k := %s;" % r.choice(["n mod 4", "3 - n mod 4", "3"]))
        for i in range(4):
            v = r.choice([elo, ehi, ehi, elo + 1, ehi - 1] if r.random() < 0.3
                         else [ehi if (up != text.startswith("x - ")) else elo])
            self.emit("u[%d] := %s;" % (i, "Low(Integer)" if v == -2**31 else v))
        self.emit("x := %d;" % start)
        limit = r.choice(["%d" % trips, "n"])
        self.emit(r.choice(["for i := 1 to %s do", "for i := %s downto 1 do"]) % limit)
        body = "x := %s;" % text
        self.emit("  " + r.choice([body, "if i > 0 then %s" % body,
                                   "begin %s k := (k + 1) mod 4; end;" % body]))
        # What the loop leaves is within a few units of the limit too.
        if r.random() < 0.6:
            self.emit("x := x %s %d;" % ("+" if step > 0 else "-", r.randint(1, 3)))
        self.emit("WriteLn('sum ', x);")
        self.indent -= 1
        self.emit("end;")
        self.emit("")
        return trips

    def neighbours(self, num):
        """A while loop that uses elements next to each other through one or
        two indexes (R18c: their checks become one, before a copy of the code
        without them), called with starts near the ends of the array and of
        the index's type. A failure must come at the same place, after the
        same output. Returns the calls, most of which run to the end."""
        r = self.r
        it = r.choice(["Integer"] * 4 + ["Int64"] * 4 + ["SmallInt", "Cardinal"])
        ilo, ihi = self.INTS[it]
        et = r.choice(["Byte", "Byte", "Word", "Integer", "Int64"])
        length = r.randint(6, 40)
        kind = r.choice(["open"] * 6 + ["dyn", "static"])
        self.emit("type TA%d = array%s of %s;" % (
            num, "[0..%d]" % (length - 1) if kind == "static" else "", et))
        par = "array of %s" % et if kind == "open" else "TA%d" % num
        self.emit("[NoInline]")
        self.emit("procedure N%d(var a: %s; p, q: %s; n: Integer);" % (num, par, it))
        self.emit("var i, j: %s; k: Integer; x: Int64;" % it)
        self.emit("begin")
        self.indent += 1
        self.emit("i := p; j := q; k := 0; x := 0;")
        self.emit("while k < n do")
        self.emit("begin")
        self.indent += 1
        lo = 0 if r.random() < 0.7 else r.choice([-1, -2, -3, 1, 2])
        width = r.randint(1, 5)
        used = {"i": [], "j": []}

        def el():
            v = r.choice(["i", "i", "j"])
            c = lo + r.randint(0, width)
            used[v].append(c)
            if c > 1 and r.random() < 0.1: # (two additions)
                return "a[%s + %d + %d]" % (v, 1, c - 1)
            return "a[%s%s]" % (v, self.off(c))

        for _ in range(r.randint(3, 9)):
            f = r.random()
            if f < 0.35:
                self.emit("%s := k and 63;" % el())
            elif f < 0.6:
                self.emit("%s := %s;" % (el(), el()))
            elif f < 0.9:
                self.emit("x := (x + %s) mod 1000003;" % el())
            elif f < 0.97:
                self.emit("Write(x mod 10);")
            else:
                self.emit("if x mod 5 = k then x := x + %s;" % el())
        step = {"i": r.randint(0, 4), "j": r.randint(0, 3)}
        for v in ("i", "j"):
            if step[v]:
                self.emit("%s := %s + %d;" % (v, v, step[v]))
        self.emit("k := k + 1;")
        self.indent -= 1
        self.emit("end;")
        self.emit("WriteLn('near ', x, ' ', i, ' ', j);")
        self.indent -= 1
        self.emit("end;")
        self.emit("var g%d: TA%d; z%d: Integer;" % (num, num, num))
        self.emit("")

        def good(v, trips):
            """The first and the last start for which nothing fails."""
            cs = used[v] or [0]
            return max(0, -min(cs)), length - 1 - max(0, max(cs)) - step[v] * (trips - 1)

        calls = []
        if kind != "static": # (an open array is given a dynamic one)
            calls.append("  SetLength(g%d, %d);" % (num, length))
        calls.append("  for z%d := 0 to %d do g%d[z%d] := z%d * 3 and 63;"
                     % (num, length - 1, num, num, num))
        bad = r.random() < 0.7
        for c in range(r.randint(1, 4)):
            trips = r.randint(1, 5)
            at = {}
            for v in ("i", "j"):
                a, b = good(v, trips)
                at[v] = r.choice([a, b, r.randint(a, b)]) if a <= b else 0
                if a > b:
                    trips = 0
            calls.append("  N%d(g%d, %d + zero, %d + zero, %d + zero);"
                         % (num, num, at["i"], at["j"], trips))
        if bad:
            trips = r.randint(1, 6)
            at = {v: max(0, min(good(v, 1))) for v in ("i", "j")}
            v = r.choice(["i", "j"])
            wrong = r.choice([
                good(v, trips)[1] + r.randint(1, 4), good(v, 1)[1] + r.randint(1, 3),
                good(v, 1)[0] - r.randint(1, 3), good(v, 1)[0] - 1,
                length - 1, ihi - r.randint(0, 9), ilo + r.randint(0, 9)])
            at[v] = max(ilo, min(ihi, wrong))
            args = ["Low(Int64)" if at[k] == -2**63 else "%d" % at[k] for k in ("i", "j")]
            calls.append("  N%d(g%d, %s + zero, %s + zero, %d + zero);"
                         % (num, num, args[0], args[1], trips))
        return calls

    def near_program(self):
        """Programs of `neighbours` only: marked, because a failure of theirs is
        compared too (utils/check-elision-fuzz.py)."""
        self.emit("{ exact } program near;")
        self.emit("{$H+}")
        self.emit("type TBye = procedure; cdecl;")
        self.emit("function c_atexit(p: TBye): Integer; cdecl; external name 'atexit';")
        self.emit("var zero: Integer;")
        count = self.r.randint(1, 4)
        calls = [c for n in range(count) for c in self.neighbours(n)]
        # The arrays as the end or a failure leaves them.
        self.emit("procedure Bye; cdecl;")
        self.emit("begin")
        for n in range(count):
            self.emit("  for z%d := 0 to High(g%d) do Write(g%d[z%d], ' ');" % (n, n, n, n))
        self.emit("  WriteLn('bye'); Flush(Output);")
        self.emit("end;")
        self.emit("begin")
        # (0, which the compiler does not know: the arguments are not constants)
        self.emit("  zero := c_atexit(@Bye);")
        for c in calls:
            self.emit(c)
        self.emit("end.")
        return "\n".join(self.lines) + "\n"

    def program(self):
        r = self.r
        if r.random() < 0.3:
            return self.near_program()
        self.emit("program checks;")
        self.emit("{$H+}")
        self.emit("type")
        self.emit("  TInts = array of Integer;")
        self.emit("  TRow = array[0..7] of Integer;")
        count = r.randint(2, 4)
        for n in range(count):
            self.routine(n)
        calls = ["  P%d(%d);" % (n, r.randint(1, 8)) for n in range(count)]
        # (first: a sum is what fails least often, and a failure ends the run)
        sums = ["  S%d(%d);" % (n, self.sums(n)) for n in range(r.randint(1, 3))]
        self.emit("begin")
        for c in r.choice([sums + calls, calls + sums]):
            self.emit(c)
        self.emit("end.")
        return "\n".join(self.lines) + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--mode", default="iso", choices=["iso", "tp", "checks"])
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--count", type=int, default=100)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    for i in range(args.count):
        seed = args.seed * 1000003 + i
        rng = random.Random(seed)
        text = (ChecksGen(rng) if args.mode == "checks"
                else Gen(rng, args.mode)).program()
        with open(os.path.join(args.out, "gen%d-%s.pas" % (seed, args.mode)), "w") as f:
            f.write(text)


if __name__ == "__main__":
    main()
