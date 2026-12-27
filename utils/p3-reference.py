#!/usr/bin/env python3
"""A reference interpreter for p3's integer rules (H10b of localdocs/todo.md).

It implements what docs/verification-semantics.md says (T1-T5, A1-A11, R1,
O1, O3), apart from both compilers: its own lexer, parser and evaluator, no
code from p3, no LLVM. It runs a small subset only: integer and Boolean
variables of every width, `:=`, `inc`, `dec`, `if`, `for`, `writeln`, the
integer operators, `abs`, `sqr`, `ord`, typecasts, `{$Q-}` and `{$R-}`. A program
outside it is refused ("outside subset"), never guessed at.

  utils/p3-reference.py --run FILE              what the rules say FILE does
  utils/p3-reference.py --check FILE            ... and do FILE's `// CHECK:` lines hold?
  utils/p3-reference.py --acceptance DIR        --check for each DIR/semantics-*.pas (the
                                                examples of the rules): reproduced, or outside
                                                the subset; a file it gets wrong is an error
  utils/p3-reference.py --p3 build/bin/p3 [--self build/bin/p3-self]
      [--count=200] [--seed=1] [--jobs=N] [--out=DIR] [--show-stats]

The second form makes random programs aimed at the rules Free Pascal gets
differently (narrow and unsigned operands, the width of an operation, shifts,
`not`, casts, the checks), runs the interpreter and the compilers on each, and
compares what is written and how the program ended: the kind of run-time error
and its line, not its message. A difference is either a bug in the compilers,
a bug in this file, or a rule the document states wrongly; each is reported with
the rule numbers this file applied, to be read against the document by hand.
"""
import argparse
import concurrent.futures
import os
import random
import re
import shlex
import subprocess
import sys
import tempfile

# --- the types --------------------------------------------------------------


class Ty:
    def __init__(self, name, bits, signed):
        self.name, self.bits, self.signed = name, bits, signed
        self.lo = -(1 << (bits - 1)) if signed else 0
        self.hi = (1 << (bits - 1)) - 1 if signed else (1 << bits) - 1

    def fits(self, v):
        return self.lo <= v <= self.hi

    def wrap(self, v):
        """Two's complement wrap into this type."""
        v &= (1 << self.bits) - 1
        if self.signed and v >> (self.bits - 1):
            v -= 1 << self.bits
        return v


class Sub(Ty):
    """A subrange lo..hi: it is stored in the range (R1) but computed in its host type, which
    is LongInt when the range fits it and Int64 otherwise, and always signed (not in the
    document: `f - k` of a 0..4294967295 and a Cardinal is an Int64 difference)."""

    def __init__(self, name, lo, hi):
        self.host = LONGINT if LONGINT.fits(lo) and LONGINT.fits(hi) else INT64
        Ty.__init__(self, name, self.host.bits, True)
        self.lo, self.hi = lo, hi


class OrdTy(Ty):
    """Char, or an enumeration: values 0..n-1 held in a byte. Only comparison, ord, succ, pred,
    chr, assignment and case apply (no arithmetic)."""

    def __init__(self, name, count, names=None):
        Ty.__init__(self, name, 8, False)
        self.hi = count - 1
        self.names = names  # the enumeration's constants, None for Char


class NumEnumTy(OrdTy):
    """An enumeration whose values have numbers of their own, (a = -3, b = 5, c): held in 32
    bits; Low and High are the least and the greatest number (O7)."""

    def __init__(self, name, numbers):
        OrdTy.__init__(self, name, 0, list(numbers))
        self.bits, self.signed = 32, True
        self.lo, self.hi = min(numbers.values()), max(numbers.values())
        self.gaps = len(set(numbers.values())) < self.hi - self.lo + 1


class ArrTy:
    """array[lo..hi] of elem (several dimensions are arrays of arrays)."""

    def __init__(self, lo, hi, elem):
        self.lo, self.hi, self.elem = lo, hi, elem


class RecTy:
    def __init__(self, fields):
        self.fields = fields  # name -> type, in order


def default(t):
    if t is BOOL:
        return False
    if t == "str":
        return ""
    if isinstance(t, ArrTy):
        return [default(t.elem) for _ in range(t.hi - t.lo + 1)]
    if isinstance(t, RecTy):
        return {f: default(ft) for f, ft in t.fields.items()}
    return 0


def copy_value(v):
    if isinstance(v, list):
        return [copy_value(x) for x in v]
    if isinstance(v, dict):
        return {k: copy_value(x) for k, x in v.items()}
    return v


CHAR = OrdTy("char", 256)

TYPES = {t.name: t for t in (
    Ty("shortint", 8, True), Ty("byte", 8, False), Ty("smallint", 16, True),
    Ty("word", 16, False), Ty("longint", 32, True), Ty("cardinal", 32, False),
    Ty("int64", 64, True), Ty("qword", 64, False))}
TYPES["integer"] = TYPES["longint"]
TYPES["char"] = CHAR
LONGINT, CARDINAL, INT64, QWORD = (TYPES[n] for n in ("longint", "cardinal", "int64", "qword"))
BOOL = "bool"


def widen(t):
    """T2: operands narrower than 32 bits are widened to 32-bit signed; a subrange is
    computed in its host type."""
    if isinstance(t, Sub):
        return t.host
    return LONGINT if t.bits < 32 else t


def operation_type(a, x, ac, b, y, bc):
    """T3: the type an operation on operands of types a and b (values x and y;
    ac and bc say that the operand is a constant) is done in. A Cardinal with
    an unsigned operand (Byte, Word, Cardinal) stays Cardinal, as the rule says,
    though T2 widens a Byte to signed for everything else."""
    ua, ub = not a.signed, not b.signed
    a, b = widen(a), widen(b)
    # (not in the document: a constant that is not negative takes the QWord
    # of the other operand, even when it is an Int64 constant: qq + int64(5))
    if (a is QWORD and bc and y >= 0) or (b is QWORD and ac and x >= 0):
        return QWORD
    if INT64 in (a, b):
        return INT64
    if QWORD in (a, b):
        return QWORD
    if CARDINAL in (a, b):
        if a is CARDINAL and b is CARDINAL:
            return CARDINAL
        if a is CARDINAL:
            return CARDINAL if ub or (bc and 0 <= y <= 0xFFFFFFFF) else INT64
        return CARDINAL if ua or (ac and 0 <= x <= 0xFFFFFFFF) else INT64
    return LONGINT


def literal_type(v):
    if LONGINT.fits(v):
        return LONGINT
    if INT64.fits(v):
        return INT64
    return QWORD


class Const:
    """The exact value of a constant expression."""
    def __init__(self, x):
        self.x = x


class RunError(Exception):
    def __init__(self, kind, line, rule):
        Exception.__init__(self, kind)
        self.kind, self.line, self.rule = kind, line, rule


class Outside(Exception):
    pass


# --- the lexer ----------------------------------------------------------------

TOKEN = re.compile(r"\s*(?:(\{\$[QqRr][+-]\})|(\{[^}]*\})|(\d+)|([A-Za-z_][A-Za-z_0-9]*)|"
                   r"(:=|<>|<=|>=|[-+*()=<>,;:.\[\]])|('[^']*'|#\d+))")


def strip_line_comment(text):
    """The text without a // comment (one outside a string)."""
    quoted = False
    for i, ch in enumerate(text):
        if ch == "'":
            quoted = not quoted
        elif ch == "/" and not quoted and text[i:i + 2] == "//":
            return text[:i]
    return text


def lex_lines(src):
    """Tokens with their line, counted from the text itself. {$Q+}, {$Q-}, {$R+} and {$R-}
    are tokens of their own, since they act from where they stand; other comments and
    directives are skipped."""
    toks = []
    for n, text in enumerate(src.split("\n"), 1):
        text = strip_line_comment(text)
        pos = 0
        while pos < len(text):
            m = TOKEN.match(text, pos)
            if not m:
                if text[pos:].strip():
                    raise Outside("cannot read %r" % text[pos:pos + 20])
                break
            pos = m.end()
            if m.group(1):
                toks.append(("dir", (m.group(1)[2].lower(), m.group(1)[3] == "+"), n))
            elif m.group(2):
                continue
            elif m.group(3):
                toks.append(("num", int(m.group(3)), n))
            elif m.group(4):
                toks.append(("id", m.group(4).lower(), n))
            elif m.group(5):
                toks.append(("op", m.group(5), n))
            else:
                lit = m.group(6)
                toks.append(("str", chr(int(lit[1:])) if lit[0] == "#" else lit[1:-1], n))
    merged = []  # (adjacent literals, 'a'#200'b', are one string)
    for t in toks:
        if merged and t[0] == "str" and merged[-1][0] == "str" and merged[-1][2] == t[2]:
            merged[-1] = ("str", merged[-1][1] + t[1], t[2])
        else:
            merged.append(t)
    return merged


# --- the parser: standard Pascal precedence ---------------------------------

RELOPS = ("=", "<>", "<", "<=", ">", ">=")
ADDOPS = ("+", "-", "or", "xor")
MULOPS = ("*", "div", "mod", "and", "shl", "shr")


class Parser:
    def __init__(self, toks):
        self.t, self.i = toks, 0
        self.vars = {}  # name -> Ty or BOOL
        self.pre = []  # the directives before the first statement, in order

    def directives(self):
        while self.peek()[0] == "dir":
            self.pre.append(self.take()[1])

    def peek(self, k=0):
        return self.t[self.i + k] if self.i + k < len(self.t) else ("eof", None, 0)

    def take(self, v=None):
        t = self.peek()
        if v is not None and t[1] != v:
            raise Outside("expected %s, found %s (line %d)" % (v, t[1], t[2]))
        self.i += 1
        return t

    def accept(self, v):
        if self.peek()[1] == v and self.peek()[0] != "num":
            self.i += 1
            return True
        return False

    def program(self):
        self.directives()
        self.take("program"); self.take(); self.take(";")
        self.directives()
        self.types = dict(TYPES)
        self.consts = {}  # the constants of the enumerations: name -> (value, type)
        if self.peek()[1] == "type":
            self.take("type")
            while self.peek()[0] == "id" and self.peek()[1] not in ("var", "begin"):
                name = self.take()[1]
                self.take("=")
                if self.accept("("):
                    numbers = {}  # (a value without a number has the next)
                    while True:
                        n = self.take()[1]
                        i = last + 1 if numbers else 0
                        if self.accept("="):
                            i = self.bound()
                        numbers[n] = last = i
                        if not self.accept(","):
                            break
                    self.take(")")
                    self.take(";")
                    if list(numbers.values()) == list(range(len(numbers))):
                        ty = OrdTy(name, len(numbers), list(numbers))
                    else:
                        ty = NumEnumTy(name, numbers)
                    self.types[name] = ty
                    for n, i in numbers.items():
                        self.consts[n] = (i, ty)
                    continue
                self.types[name] = self.type_def(name)
                self.take(";")
            self.directives()
        while self.peek()[1] == "var":
            self.take("var")
            while self.peek()[0] == "id" and self.peek()[1] not in ("begin", "var"):
                names = [self.take()[1]]
                while self.accept(","):
                    names.append(self.take()[1])
                self.take(":")
                tn = self.take()[1]
                if tn == "boolean":
                    ty = BOOL
                elif tn in ("string", "ansistring"):
                    ty = "str"
                elif tn in self.types:
                    ty = self.types[tn]
                else:
                    raise Outside("type %s" % tn)
                for n in names:
                    self.vars[n] = ty
                self.take(";")
            self.directives()
        self.take("begin")
        body = self.statements("end")
        self.take("end"); self.take(".")
        return body

    def type_def(self, name):
        """array[a..b, c..d] of T, record f: T; ... end, a..b, or the name of a type."""
        if self.accept("array"):
            self.take("[")
            dims = []
            while True:
                lo = self.bound()
                self.take("."); self.take(".")
                dims.append((lo, self.bound()))
                if not self.accept(","):
                    break
            self.take("]")
            self.take("of")
            t = self.type_def(None)
            for lo, hi in reversed(dims):
                if lo > hi:
                    raise Outside("empty array")
                t = ArrTy(lo, hi, t)
            return t
        if self.accept("record"):
            fields = {}
            while self.peek()[1] != "end":
                names = [self.take()[1]]
                while self.accept(","):
                    names.append(self.take()[1])
                self.take(":")
                ft = self.type_def(None)
                for n in names:
                    fields[n] = ft
                self.accept(";")
            self.take("end")
            return RecTy(fields)
        if self.peek()[0] == "id" and self.peek()[1] in self.types:
            return self.types[self.take()[1]]
        lo = self.bound()
        self.take("."); self.take(".")
        hi = self.bound()
        if lo > hi:
            raise Outside("empty subrange")
        return Sub(name or "sub", lo, hi)

    def lvalue(self):
        """A variable with its selectors: [i, j], [i][j] and .f."""
        kind, name, line = self.take()
        if kind != "id" or name not in self.vars:
            raise Outside("variable at line %d: %s" % (line, name))
        sels = []
        while True:
            if self.accept("["):
                idx = [self.expr()]
                while self.accept(","):
                    idx.append(self.expr())
                self.take("]")
                sels.append(("idx", idx))
            elif self.peek()[1] == "." and self.peek(1)[0] == "id":
                self.take()
                sels.append(("fld", self.take()[1]))
            else:
                return ("lv", name, sels, line)

    def accept_range(self):
        if self.peek()[1] == "." and self.peek(1)[1] == ".":
            self.take(); self.take()
            return True
        return False

    def bound(self):
        neg = self.accept("-")
        t = self.take()
        if t[0] != "num":
            raise Outside("bound of a subrange (line %d)" % t[2])
        return -t[1] if neg else t[1]

    def statements(self, stop):
        out = []
        while self.peek()[1] != stop or self.peek()[0] == "dir":
            if self.peek()[0] == "dir":  # (it separates statements by itself)
                out.append(("dir",) + self.take()[1])
                continue
            s = self.statement()
            if s:
                out.append(s)
            if not self.accept(";") and self.peek()[0] != "dir":
                break
        return out

    def statement(self):
        kind, v, line = self.peek()
        if v == "begin":
            self.take()
            body = self.statements("end")
            self.take("end")
            return ("block", body)
        if v == "if":
            self.take()
            c = self.expr()
            self.take("then")
            a = self.statement()
            b = self.statement() if self.accept("else") else None
            return ("if", c, a, b, line)
        if v == "for":
            self.take()
            var = self.take()[1]
            self.take(":=")
            lo = self.expr()
            down = self.take()[1] == "downto"
            hi = self.expr()
            self.take("do")
            return ("for", var, lo, hi, down, self.statement(), line)
        if v == "case":
            self.take()
            sel = self.expr()
            self.take("of")
            arms, other = [], None
            while self.peek()[1] not in ("else", "end"):
                labels = []
                while True:
                    lo = self.expr()
                    hi = self.expr() if self.accept_range() else lo
                    labels.append((lo, hi))
                    if not self.accept(","):
                        break
                self.take(":")
                arms.append((labels, self.statement()))
                if not self.accept(";"):
                    break
            if self.accept("else"):
                other = self.statements("end")
            self.take("end")
            return ("case", sel, arms, other, line)
        if v in ("inc", "dec"):
            self.take(); self.take("(")
            var = self.lvalue()
            n = self.expr() if self.accept(",") else None
            self.take(")")
            return ("inc" if v == "inc" else "dec", var, n, line)
        if v == "assert":  # (checked only where {$C+} is on: p3 verify's programs, see p3-verify-reference.py)
            self.take(); self.take("(")
            c = self.expr()
            self.take(")")
            return ("assert", c, line)
        if v in ("delete", "insert") and self.peek(1)[1] == "(":
            self.take(); self.take("(")
            if v == "delete":
                target = self.lvalue()
                self.take(",")
                a, b = self.expr(), None
                self.take(",")
                b = self.expr()
                self.take(")")
                return ("delete", target, a, b, line)
            src = self.expr()
            self.take(",")
            target = self.lvalue()
            self.take(",")
            at = self.expr()
            self.take(")")
            return ("insert", src, target, at, line)
        if v in ("checked", "unchecked") and self.peek(1)[1] != "(":
            self.take()
            body = self.statements("end")
            self.take("end")
            return ("checking", v == "checked", body, line)
        if v == "writeln":
            self.take()
            args = []
            if self.accept("("):
                args.append(self.write_arg())
                while self.accept(","):
                    args.append(self.write_arg())
                self.take(")")
            return ("writeln", args, line)
        if kind == "id" and v in self.vars:
            target = self.lvalue()
            self.take(":=")
            return ("assign", target, self.expr(), line)
        if v in (";", "end", "else"):
            return None
        raise Outside("statement at line %d: %s" % (line, v))

    def write_arg(self):
        """An argument of writeln, with its field width: e:w."""
        e = self.expr()
        if self.accept(":"):
            return ("fmt", e, self.expr())
        return e

    def expr(self):
        a = self.simple()
        if self.peek()[1] in RELOPS and self.peek()[0] == "op":
            op, line = self.take()[1], self.t[self.i - 1][2]
            return ("bin", op, a, self.simple(), line)
        return a

    def simple(self):
        sign = None
        if self.peek()[0] == "op" and self.peek()[1] in ("+", "-"):
            sign = self.take()
        a = self.term()
        if sign and sign[1] == "-":
            a = ("neg", a, sign[2])
        while (self.peek()[1] in ADDOPS and self.peek()[0] in ("op", "id")):
            op, line = self.take()[1], self.t[self.i - 1][2]
            a = ("bin", op, a, self.term(), line)
        return a

    def term(self):
        a = self.factor()
        while self.peek()[1] in MULOPS and self.peek()[0] in ("op", "id"):
            op, line = self.take()[1], self.t[self.i - 1][2]
            a = ("bin", op, a, self.factor(), line)
        return a

    def factor(self):
        kind, v, line = self.take()
        if kind == "num":
            return ("num", v, line)
        if kind == "str":
            return ("char", ord(v), line) if len(v) == 1 else ("str", v, line)
        if kind == "op" and v == "(":
            e = self.expr()
            self.take(")")
            return e
        if v == "not":
            return ("not", self.factor(), line)
        if v in ("true", "false"):
            return ("bool", v == "true", line)
        if v == "maxint":
            return ("num", 2147483647, line)
        if v == "sizeof":
            self.take("(")
            tn = self.take()[1]
            self.take(")")
            if tn not in TYPES:
                raise Outside("SizeOf(%s) (line %d)" % (tn, line))
            return ("num", TYPES[tn].bits // 8, line)
        if v in self.consts:
            return ("enum", self.consts[v][0], line, self.consts[v][1])
        if v in ("length", "pos", "copy", "upcase", "ansistring") and self.peek()[1] == "(":
            self.take("(")
            args = [self.expr()]
            while self.accept(","):
                args.append(self.expr())
            self.take(")")
            return ("call", v, args, line)
        if v in ("chr", "succ", "pred"):
            self.take("(")
            e = self.expr()
            self.take(")")
            return (v, e, line)
        if v in ("abs", "sqr", "ord"):
            self.take("(")
            e = self.expr()
            self.take(")")
            return (v, e, line)
        if v in self.types and self.peek()[1] == "(":
            self.take("(")
            e = self.expr()
            self.take(")")
            return ("cast", self.types[v], e, line)
        if v in ("low", "high"):
            self.take("(")
            t = self.types.get(self.peek()[1])
            if isinstance(t, OrdTy):  # of an enumeration (or Char)
                self.take()
                self.take(")")
                return ("enum", t.lo if v == "low" else t.hi, line, t)
            target = self.lvalue()
            self.take(")")
            return ("bound", v, target, line)
        if kind == "id" and v in self.vars:
            self.i -= 1
            target = self.lvalue()
            return ("var", v, line) if not target[2] else target
        raise Outside("expression at line %d: %s" % (line, v))


# --- the evaluator ------------------------------------------------------------


def fold64(v, t):
    """What the compilers' folder keeps of a constant: the value in 64 bits, signed unless the
    type is QWord. Their folder does not wrap at the narrower width of an Integer or a
    Cardinal, so 2147483647 + 1 is 2147483648 there."""
    v &= (1 << 64) - 1
    return v if t is QWORD or v < (1 << 63) else v - (1 << 64)


class Machine:
    def __init__(self, variables, checks_q, checks_r):
        self.types = variables
        self.val = {n: default(t) for n, t in variables.items()}
        self.q, self.r = checks_q, checks_r
        self.block = None  # "checked" or "unchecked" in such a block
        self.out = []
        self.rules = set()

    def range_on(self, t):
        """Is a value that does not fit the place t an error? With {$R+}. In a `checked` block
        also for a number, in an `unchecked` one never; a subrange still follows {$R} (C1)."""
        if isinstance(t, Sub) or self.block is None:
            return self.r
        return self.block == "checked"

    def range_kind(self, t=None):
        """A value that does not fit its place: a range error, but in a `checked` block an
        overflow when the place is a number (the range error of a subrange stays one) (C1)."""
        if self.block == "checked" and not isinstance(t, Sub):
            self.use("C1")
            return "overflow"
        return "range"

    def use(self, *rules):
        self.rules.update(rules)

    # an expression gives (value, type, constant): constant is False, or a Const holding the
    # exact mathematical value that the constant would have without any wrap (not in the
    # document: it decides whether the constant adopts the Cardinal or QWord next to it)
    def ev(self, e):
        k = e[0]
        if k == "num":
            return e[1], literal_type(e[1]), Const(e[1])
        if k == "bool":
            return e[1], BOOL, Const(e[1])
        if k == "str":
            return e[1], "str", Const(0)
        if k == "var":
            return self.val[e[1]], self.types[e[1]], False
        if k == "cast":
            v, t, c = self.ev(e[2])
            self.need_int(t, e[3])
            self.use("T5")
            w = e[1].wrap(v)
            return w, e[1], Const(w) if c else False
        if k == "call":
            return self.call(e)
        if k == "lv" and self.types[e[1]] == "str":
            return self.string_index(e)
        if k == "lv":
            box, key, t = self.locate(e)
            return box[key], t, False
        if k == "bound":
            t = self.static_type(e[2])
            if not isinstance(t, ArrTy):
                raise Outside("%s of something that is not an array (line %d)" % (e[1], e[3]))
            self.use("O8")
            return (t.lo if e[1] == "low" else t.hi), LONGINT, Const(t.lo if e[1] == "low" else t.hi)
        if k == "char":
            return e[1], CHAR, Const(e[1])
        if k == "enum":
            return e[1], e[3], Const(e[1])
        if k == "ord":
            v, t, c = self.ev(e[1])
            if t is BOOL or isinstance(t, OrdTy):
                return int(v), LONGINT, c
            return v, t, c
        if k == "chr":
            v, t, c = self.ev(e[1])
            self.need_int(t, e[2])
            self.use("O7")
            if not CHAR.fits(v):
                if self.r:
                    raise RunError(self.range_kind(), e[2], "O7")
                v = CHAR.wrap(v)
            return v, CHAR, c
        if k in ("succ", "pred"):
            v, t, c = self.ev(e[1])
            if not isinstance(t, OrdTy):
                raise Outside("%s of a number (line %d)" % (k, e[2]))
            if isinstance(t, NumEnumTy) and t.gaps:  # (does not compile)
                raise Outside("%s in an enumeration with gaps (line %d)" % (k, e[2]))
            self.use("O7")
            w = v + (1 if k == "succ" else -1)
            if not t.fits(w):
                if self.r:
                    raise RunError(self.range_kind(), e[2], "O7")
                w = t.wrap(w)
            return w, t, c
        if k == "neg":
            v, t, c = self.ev(e[1])
            self.need_int(t, e[2])
            if t in (CARDINAL, QWORD):  # (not in the document: done in Int64, a QWord reinterpreted)
                self.use("A6?neg")
                return (self.result(-INT64.wrap(v), INT64, e[2], "A6"), INT64,
                        Const(fold64(-c.x, INT64)) if c else False)
            return (self.result(-v, widen(t), e[2], "A6"), widen(t),
                    Const(fold64(-c.x, widen(t))) if c else False)
        if k == "abs":
            v, t, c = self.ev(e[1])
            self.need_int(t, e[2])
            return (self.result(abs(v), widen(t), e[2], "A6"), widen(t),
                    Const(fold64(abs(c.x), t)) if c else False)
        if k == "sqr":
            v, t, c = self.ev(e[1])
            self.need_int(t, e[2])
            return (self.result(v * v, widen(t), e[2], "A6"), widen(t),
                    Const(fold64(c.x * c.x, t)) if c else False)
        if k == "not":
            v, t, c = self.ev(e[1])
            if t is BOOL:
                return (not v), BOOL, c
            self.use("A10", "A11")
            if isinstance(t, Sub):  # (a subrange is computed in its host type)
                t = t.host
            w = t.wrap(~v)  # (a narrower type stays in it)
            return w, t, Const(w) if c else False
        return self.binary(e)

    @staticmethod
    def as_str(v, t, line):
        """A string, or a character taken as a string of one."""
        if t == "str":
            return v
        if t is CHAR:
            return chr(v)
        raise Outside("a string was expected (line %d)" % line)

    def string_index(self, e):
        """s[i]: a character, i from 1 to Length(s) (S3)."""
        if len(e[2]) != 1 or e[2][0][0] != "idx" or len(e[2][0][1]) != 1:
            raise Outside("index of a string (line %d)" % e[3])
        s = self.val[e[1]]
        i, it, _ = self.ev(e[2][0][1][0])
        self.need_int(it, e[3])
        if not 1 <= i <= len(s):
            if not self.r:
                raise Outside("string index out of bounds under {$R-} (line %d)" % e[3])
            self.use("S3")
            raise RunError("bounds", e[3], "S3")
        return ord(s[i - 1]), CHAR, False

    def call(self, e):
        """length, pos, copy and upcase (S2)."""
        _, name, args, line = e
        if name == "length" and len(args) == 1 and args[0][0] in ("var", "lv"):
            a = args[0]
            t = self.static_type(a if a[0] == "lv" else ("lv", a[1], [], line))
            if isinstance(t, ArrTy):  # (of an array: not evaluated)
                self.use("O8")
                return t.hi - t.lo + 1, LONGINT, Const(t.hi - t.lo + 1)
        self.use("S2")
        vals = [self.ev(a) for a in args]
        if name == "upcase":
            if len(vals) != 1 or vals[0][1] is not CHAR:
                raise Outside("upcase of something that is not a character (line %d)" % line)
            c = vals[0][0]
            return (c - 32 if 97 <= c <= 122 else c), CHAR, False
        if name == "ansistring":  # (a conversion: Free Pascal cannot tell which Pos is meant for two literals)
            return self.as_str(vals[0][0], vals[0][1], line), "str", False
        if name == "length":
            return len(self.as_str(vals[0][0], vals[0][1], line)), LONGINT, False
        if name == "pos":
            a, b = (self.as_str(v, t, line) for v, t, _ in vals)
            return (b.find(a) + 1 if a else 0), LONGINT, False  # (an empty one is not found)
        if name == "copy":
            s = self.as_str(vals[0][0], vals[0][1], line)
            i, n = self.arg_ints(vals[1:], line)
            i = max(i, 1)  # (an index below 1 is 1, and the count stays)
            return (s[i - 1:i - 1 + n] if n > 0 else ""), "str", False
        raise Outside("function %s (line %d)" % (name, line))

    def arg_ints(self, vals, line):
        out = []
        for v, t, _ in vals:
            self.need_int(t, line)
            if not LONGINT.fits(v):
                raise Outside("a LongInt argument that does not fit (line %d)" % line)
            out.append(v)
        return out

    @staticmethod
    def need_int(t, line):
        if t is BOOL or t == "str" or isinstance(t, (OrdTy, ArrTy, RecTy)):
            raise Outside("Boolean where a number is needed (line %d)" % line)

    def result(self, v, t, line, rule):
        """+ - * and the like: an error if it does not fit, with {$Q+}."""
        self.use("T2", "T3", rule)
        if t.fits(v):
            return v
        if self.q:
            raise RunError("overflow", line, rule)
        self.use("A7")
        return t.wrap(v)

    def binary(self, e):
        _, op, a, b, line = e
        if op in ("and", "or") and self.is_bool(a):
            self.use("O3")
            x = self.ev(a)[0]
            if (op == "and" and not x) or (op == "or" and x):
                return x, BOOL, False
            return self.ev(b)[0], BOOL, False
        x, tx, cx = self.ev(a)
        y, ty, cy = self.ev(b)
        if isinstance(tx, (ArrTy, RecTy)) or isinstance(ty, (ArrTy, RecTy)):
            raise Outside("operator %s on a whole array or record (line %d)" % (op, line))
        if tx == "str" or ty == "str" or (op == "+" and tx is CHAR and ty is CHAR):
            self.use("S1")
            x, y = self.as_str(x, tx, line), self.as_str(y, ty, line)
            if op == "+":
                return x + y, "str", False
            if op in RELOPS:  # (by the bytes, as unsigned numbers)
                return {"=": x == y, "<>": x != y, "<": x < y, "<=": x <= y,
                        ">": x > y, ">=": x >= y}[op], BOOL, False
            raise Outside("operator %s on a string (line %d)" % (op, line))
        if isinstance(tx, OrdTy) or isinstance(ty, OrdTy):
            if tx is ty and op in RELOPS:
                return {"=": x == y, "<>": x != y, "<": x < y, "<=": x <= y,
                        ">": x > y, ">=": x >= y}[op], BOOL, False
            raise Outside("operator %s on %s and %s (line %d)" % (op, tx, ty, line))
        if tx is BOOL or ty is BOOL:
            if tx is BOOL and ty is BOOL and op in ("=", "<>", "xor"):
                return ({"=": x == y, "<>": x != y, "xor": x != y})[op], BOOL, False
            raise Outside("Boolean operand of %s (line %d)" % (op, line))
        ex = cx.x if cx else x  # the exact values, which only a constant has
        ey = cy.x if cy else y
        both = bool(cx and cy)
        if op in ("shl", "shr"):
            self.use("A8", "A9", "T2")
            t = widen(tx)
            n = y % t.bits
            u = x & ((1 << t.bits) - 1)
            w = t.wrap(u << n if op == "shl" else u >> n)
            if both:  # the fold: in 64 bits for a 64-bit type, otherwise in 32 and signed
                if t.bits == 64:
                    ux, c = ex & ((1 << 64) - 1), ey & 63
                    shadow = fold64(ux << c if op == "shl" else ux >> c, t)
                else:
                    ux, c = ex & 0xFFFFFFFF, ey & 31
                    shadow = LONGINT.wrap(ux << c if op == "shl" else ux >> c)
                return w, t, Const(shadow)
            return w, t, False
        t = operation_type(tx, ex, bool(cx), ty, ey, bool(cy))
        self.use("T2", "T3")
        if t is QWORD and (cx or cy):
            self.use("T3?const")
        x, y = t.wrap(x), t.wrap(y)
        if op in RELOPS:
            return {"=": x == y, "<>": x != y, "<": x < y, "<=": x <= y,
                    ">": x > y, ">=": x >= y}[op], BOOL, False
        if op in ("+", "-", "*"):
            r = {"+": x + y, "-": x - y, "*": x * y}[op]
            exact = fold64({"+": ex + ey, "-": ex - ey, "*": ex * ey}[op], t)
            w = self.result(r, t, line, "A6")
            return w, t, Const(exact) if both else False
        if op in ("div", "mod"):
            self.use("A1", "A2", "A4", "A5")
            if y == 0:
                raise RunError("divzero", line, "A4")
            q = abs(x) // abs(y) * (1 if (x < 0) == (y < 0) else -1)
            if op == "div":
                if not t.fits(q):
                    raise RunError("overflow", line, "A5")  # whatever {$Q} says
                r = q
            else:
                r = x - y * q
            exact = r
            folds = both and ey != 0 and (op == "div" or ey > 0) and not (ex == -(1 << 63) and ey == -1)
            if folds:
                eq = abs(ex) // abs(ey) * (1 if (ex < 0) == (ey < 0) else -1)
                exact = eq if op == "div" else ex % ey  # (their mod of a negative is not the program's)
            return r, t, Const(fold64(exact, t)) if folds else False
        if op in ("and", "or", "xor"):
            self.use("A10", "A11")
            m = (1 << t.bits) - 1
            ux, uy = x & m, y & m
            r = ux & uy if op == "and" else ux | uy if op == "or" else ux ^ uy
            w = t.wrap(r)
            exact = fold64({"and": ex & ey, "or": ex | ey, "xor": ex ^ ey}[op], t)
            return w, t, Const(exact) if both else False
        raise Outside("operator %s" % op)

    def is_bool(self, e):
        k = e[0]
        if k in ("bool",):
            return True
        if k == "var":
            return self.types[e[1]] is BOOL
        if k == "not":
            return self.is_bool(e[1])
        if k == "bin":
            return e[1] in RELOPS or (e[1] in ("and", "or", "xor") and self.is_bool(e[2]))
        return False

    @staticmethod
    def need_int_or_ord(t, line):
        if t is BOOL or t == "str":
            raise Outside("case on a Boolean or a string (line %d)" % line)

    def static_type(self, lv):
        t = self.types[lv[1]]
        for sel in lv[2]:
            if sel[0] == "idx":
                for _ in sel[1]:
                    if not isinstance(t, ArrTy):
                        raise Outside("index of a non-array (line %d)" % lv[3])
                    t = t.elem
            else:
                if not isinstance(t, RecTy) or sel[1] not in t.fields:
                    raise Outside("field %s (line %d)" % (sel[1], lv[3]))
                t = t.fields[sel[1]]
        return t

    def locate(self, lv):
        """(container, key, type) of a variable with selectors. Each index is evaluated, in
        order, and checked against its bounds as soon as it is (O2, R1)."""
        box, key, t = self.val, lv[1], self.types[lv[1]]
        for sel in lv[2]:
            if sel[0] == "idx":
                for ix in sel[1]:
                    v, vt, c = self.ev(ix)
                    self.need_int(vt, lv[3])
                    if not t.lo <= v <= t.hi:
                        if not self.r:
                            raise Outside("index out of bounds under {$R-} (line %d)" % lv[3])
                        self.use("R1")
                        raise RunError("bounds", lv[3], "R1")
                    box, key, t = box[key], v - t.lo, t.elem
            else:
                box, key, t = box[key], sel[1], t.fields[sel[1]]
        return box, key, t

    def fit(self, t, v, line):
        """The value v for a place of type t: checked (R1) or cut to the host width."""
        if t is BOOL or not isinstance(t, Ty):
            return v
        if not t.fits(v):
            if self.range_on(t):
                self.use("R1")
                raise RunError(self.range_kind(t), line, "R1")
            v = t.wrap(v)
        return v

    def store(self, name, v, line):
        self.val[name] = self.fit(self.types[name], v, line) if self.types[name] is not BOOL else bool(v)

    def run(self, stmts):
        for s in stmts:
            self.step(s)

    def step(self, s):
        k = s[0]
        if k == "block":
            self.run(s[1])
        elif k == "checking":
            # checked: overflow and a value that does not fit stop with an overflow whatever
            # {$Q} and {$R} say; unchecked: both wrap (C1)
            saved = (self.q, self.block)
            self.q, self.block = s[1], ("checked" if s[1] else "unchecked")
            try:
                self.run(s[2])
            finally:
                self.q, self.block = saved
        elif k == "dir":
            if s[1] == "q":
                self.q = s[2]
            else:
                self.r = s[2]
        elif k == "assign" and self.types[s[1][1]] == "str" and s[1][2]:
            # s[i] := c: the value first, then the index (S3)
            v, t, c = self.ev(s[2])
            if t is not CHAR:
                raise Outside("a character was expected (line %d)" % s[3])
            cur = self.val[s[1][1]]
            self.string_index(s[1])
            i = self.ev(s[1][2][0][1][0])[0]
            self.val[s[1][1]] = cur[:i - 1] + chr(v) + cur[i:]
        elif k == "assign" and self.types[s[1][1]] == "str":
            v, t, c = self.ev(s[2])
            self.val[s[1][1]] = self.as_str(v, t, s[3])
        elif k == "delete":
            self.use("S2")
            name = s[1][1]
            if self.types[name] != "str" or s[1][2]:
                raise Outside("delete of something that is not a string (line %d)" % s[4])
            i, n = self.arg_ints([self.ev(s[2]), self.ev(s[3])], s[4])
            cur = self.val[name]
            if i >= 1 and n > 0:  # (outside the string, or no count: nothing)
                self.val[name] = cur[:i - 1] + cur[i - 1 + n:]
        elif k == "insert":
            self.use("S2")
            name = s[2][1]
            if self.types[name] != "str" or s[2][2]:
                raise Outside("insert into something that is not a string (line %d)" % s[4])
            src = self.ev(s[1])
            src = self.as_str(src[0], src[1], s[4])
            i, = self.arg_ints([self.ev(s[3])], s[4])
            cur = self.val[name]
            i = min(max(i, 1), len(cur) + 1)
            self.val[name] = cur[:i - 1] + src + cur[i - 1:]
        elif k == "assign":
            v, t, c = self.ev(s[2])
            dest = self.static_type(s[1])
            if isinstance(dest, (ArrTy, RecTy)):
                if t is not dest:
                    raise Outside("assignment of another type (line %d)" % s[3])
                box, key, _ = self.locate(s[1])
                box[key] = copy_value(v)
                return
            # (the value is checked against the place's type before the indexes are evaluated)
            v = bool(v) if dest is BOOL else self.fit(dest, v, s[3])
            box, key, _ = self.locate(s[1])
            box[key] = v
        elif k in ("inc", "dec"):
            # (not in the document: the sum is done in the T3 type of the variable and
            # the amount, then it must fit the variable; see below for 64 bits)
            box, key, t = self.locate(s[1])  # (the place first, then the amount)
            if s[2] is None:
                n, nt, nc = 1, LONGINT, True
            else:
                n, nt, nc = self.ev(s[2])
                self.need_int(nt, s[3])

            self.use("A6", "T3", "A7?inc")
            # (a 64-bit variable: the sum is done in the variable's own type, so inc(q, j)
            # of a QWord and an Int64 is a QWord sum where q + j is an Int64 one)
            # (and the amount is first taken as an Int64, so a QWord 2^64-1 is -1)
            n, nt, nc = INT64.wrap(n), INT64, False
            host = t.host if isinstance(t, Sub) else LONGINT if isinstance(t, NumEnumTy) else t
            op = host if t.bits == 64 else operation_type(host if isinstance(t, NumEnumTy) else t, box[key], False, nt, n, nc)
            a, b = op.wrap(box[key]), op.wrap(n)
            v = self.result(a + b if k == "inc" else a - b, op, s[3], "A6")
            if not t.fits(v) and isinstance(t, Sub) and t.bits == 64:
                # (a subrange held in 64 bits: the sum has been checked in Int64, and what is
                # left is the subrange, a range error, which {$R-} does not report)
                if self.range_on(t):
                    self.use("R1")
                    raise RunError(self.range_kind(t), s[3], "R1")
                v = t.wrap(v)
            elif not t.fits(v):  # the variable's own type
                # ({$Q-} alone wraps only a 64-bit variable; a narrower one is stopped by
                # {$R+}, and the error it raises is EIntOverflow)
                if self.q or (self.range_on(t) and t.bits < 64):
                    raise RunError("overflow", s[3], "A6")
                v = t.wrap(v)
            box[key] = v
        elif k == "case":
            v, t, c = self.ev(s[1])
            self.need_int_or_ord(t, s[4])
            for labels, body in s[2]:
                if any(self.ev(lo)[0] <= v <= self.ev(hi)[0] for lo, hi in labels):
                    if body:
                        self.step(body)
                    return
            self.use("O5")
            if s[3] is not None:
                self.run(s[3])
        elif k == "if":
            if self.ev(s[1])[0]:
                if s[2]:
                    self.step(s[2])
            elif s[3]:
                self.step(s[3])
        elif k == "for":
            lo, hi = self.ev(s[2])[0], self.ev(s[3])[0]  # (O4: once)
            self.use("O4")
            seq = range(lo, hi - 1, -1) if s[4] else range(lo, hi + 1)
            for i in seq:
                self.store(s[1], i, s[6])
                self.step(s[5])
        elif k == "assert":
            if not self.ev(s[1])[0]:
                raise RunError("assert", s[2], "A?assert")
        elif k == "writeln":
            for a in s[1]:  # (each argument is written as it is evaluated)
                if a[0] == "fmt":
                    text = self.show(self.ev(a[1]))
                    w = self.ev(a[2])
                    self.need_int(w[1], s[2] if len(s) > 2 else 0)
                    self.use("S4")
                    self.out.append(str(text).rjust(w[0]))  # (a width below the text's changes nothing)
                else:
                    self.out.append(self.show(self.ev(a)))
            self.out.append("\n")

    @staticmethod
    def show(r):
        v, t, c = r
        if isinstance(t, OrdTy):
            if t is CHAR:
                return chr(v)
            raise Outside("writeln of an enumeration")
        return v if t == "str" else ("TRUE" if v else "FALSE") if t is BOOL else str(v)


def interpret(src):
    """(output text, ending, rules) where ending is None or (kind, line)."""
    p = Parser(lex_lines(src))
    body = p.program()
    m = Machine(p.vars, True, True)
    for which, on in p.pre:
        if which == "q":
            m.q = on
        else:
            m.r = on
    end = None
    try:
        m.run(body)
    except RunError as e:
        end = (e.kind, e.line)
        m.rules.add(e.rule)
    return "".join(m.out), end, sorted(m.rules)


# --- random programs ----------------------------------------------------------

NAMES = {"shortint": "s", "byte": "b", "smallint": "m", "word": "w",
         "longint": "i", "cardinal": "c", "int64": "j", "qword": "q"}
# subranges (H10e): the range, and the first letter of the variables of that type
SUBRANGES = {"sub1": (-5, 100, "u"), "sub2": (0, 200, "v"), "sub3": (0, 70000, "x"),
             "sub4": (100, 4000000000, "y"), "sub5": (0, 4294967295, "z"),
             "sub6": (5, 9223372036854775807, "t"), "sub7": (3, 9, "p"), "sub8": (-100, 100, "o")}
for _n, (_lo, _hi, _l) in SUBRANGES.items():
    NAMES[_n] = _l
VARS = [(NAMES[t] + str(n), t) for t in NAMES for n in (0, 1)]
EDGES = {"shortint": [0, 1, -1, 127, -128, 100], "byte": [0, 1, 255, 128, 200],
         "smallint": [0, 1, -1, 32767, -32768, 1000], "word": [0, 1, 65535, 40000],
         "longint": [0, 1, -1, 2147483647, -2147483648, 65536, 46341, 100000],
         "cardinal": [0, 1, 4294967295, 2147483648, 65536, 3000000000],
         "int64": [0, 1, -1, 9223372036854775807, -9223372036854775808, 4294967296, 3037000500],
         "qword": [0, 1, 18446744073709551615, 9223372036854775808, 4294967296]}
for _n, (_lo, _hi, _l) in SUBRANGES.items():
    EDGES[_n] = sorted({_lo, _hi, _lo + 1, _hi - 1, (_lo + _hi) // 2, min(max(_lo, 0), _hi),
                        min(max(_lo, 1), _hi)})
SHIFTS = [0, 1, 7, 8, 15, 16, 31, 32, 33, 63, 64]
SMALL_CONSTANTS = False  # --small-constants: the literals are 0 to 9; the large values come from variables


def lit(v):
    if v < 0:
        return "(-%d)" % -v if v > -(1 << 63) and v >= -2147483647 else (
            "(-%d - 1)" % (-v - 1))
    return str(v)


class Gen:
    # A cast to a subrange is not checked and gives a value outside the range. It is made only
    # where {$R-} is on: with checks on, whether a later store of the value is checked depends
    # on the types (T7), which no rule here says.
    sub_casts = False
    cast_types = list(TYPES)[:8]
    safe_index = False
    vars, names = VARS, list(NAMES)
    cvars, evars = ["h0", "h1"], []

    def __init__(self, rng):
        self.r = rng

    def var(self):
        return self.r.choice(self.vars)[0]

    def atom(self):
        r = self.r
        k = r.random()
        if k < 0.55:
            return self.var()
        if k < 0.62:
            return "ord(%s)" % self.r.choice(self.cvars + self.evars)
        if k < 0.70:
            return self.comp_place()
        if k < 0.72:
            return "%s(%s)" % (self.r.choice(["low", "high", "length"]), self.r.choice(["ar1", "at1", "mx1", "ns1", "ak1"]))
        t = r.choice([t for t in EDGES if t in self.names])
        if SMALL_CONSTANTS or r.random() >= 0.7:
            return str(r.randrange(0, 10))
        return lit(r.choice(EDGES[t]))

    def expr(self, d=0):
        r = self.r
        if d > 2 or r.random() < 0.25:
            return self.atom()
        k = r.randrange(16)
        a = self.expr(d + 1)
        if k < 6:
            return "(%s %s %s)" % (a, r.choice(["+", "-", "*"]), self.expr(d + 1))
        if k == 6:
            return "(%s %s %s)" % (a, r.choice(["and", "or", "xor"]), self.expr(d + 1))
        if k == 7:
            return "(%s %s %d)" % (a, r.choice(["shl", "shr"]), r.choice(SHIFTS))
        if k == 8:
            return "(%s %s (abs(%s) mod 70))" % (a, r.choice(["shl", "shr"]), self.expr(d + 1))
        if k == 9:
            return "(not %s)" % a
        if k == 10:
            return "%s(%s)" % (r.choice(self.cast_types + (list(SUBRANGES) if self.sub_casts else [])), a)
        if k == 11:
            return "(%s %s (abs(%s) mod 7 + 1))" % (a, r.choice(["div", "mod"]), self.expr(d + 1))
        if k == 12 and r.random() < 0.3:  # (a divisor that may be zero: it ends the program)
            return "(%s %s %s)" % (a, r.choice(["div", "mod"]), self.expr(d + 1))
        if k == 13:
            return "abs(%s)" % a
        if k == 14:
            return "sqr(%s)" % a
        return "(-%s)" % a

    def cond(self):
        r = self.r
        c = "(%s %s %s)" % (self.expr(1), r.choice(["=", "<>", "<", "<=", ">", ">="]), self.expr(1))
        if r.random() < 0.3:
            c = "(%s %s (%s %s %s))" % (c, r.choice(["and", "or"]), self.expr(1),
                                         r.choice(["<", ">"]), self.expr(1))
        return c

    def simple(self):
        r = self.r
        k = r.randrange(10)
        v = self.var()
        if k < 5:
            return "%s := %s;" % (v, self.expr())
        if k == 5:
            return "inc(%s, %s);" % (v, self.expr(1))
        if k == 6:
            return "dec(%s);" % v
        if k == 7 and (self.sub_casts or NAMES_BY_VAR[v] not in SUBRANGES):
            return "%s := %s(%s);" % (v, NAMES_BY_VAR[v], self.expr())
        return "%s := %s;" % (v, self.expr())

    def ix(self, lo, hi):
        """An index for lo..hi. With {$R-} an index must be inside (the compilers do not
        check, and a write outside would be anyone's memory): abs(e mod n) + lo is."""
        r = self.r
        n = hi - lo + 1
        k = r.random()
        if self.safe_index or k < 0.6:
            # (integer(): in a QWord, abs(...) + lo with a negative lo would wrap to a huge number)
            return "(integer(abs(%s mod %d)) + %s)" % (self.expr(1), n, lit(lo))
        if k < 0.85:
            return str(r.randint(lo, hi)) if lo >= 0 else "(%d)" % r.randint(lo, hi)
        # (may be outside: an error with {$R+}; it has a variable, as a constant one outside the
        # bounds is refused when the program is compiled)
        return "(%s + %s)" % (self.var(), self.expr(1))

    def place(self, d, text):
        """A random place of description d (a number, in the end), as source text."""
        r = self.r
        while d[0] != "int":
            if d[0] == "arr":
                if d[3][0] == "arr" and r.random() < 0.5:  # a[i, j]
                    inner = d[3]
                    text += "[%s, %s]" % (self.ix(d[1], d[2]), self.ix(inner[1], inner[2]))
                    d = inner[3]
                else:
                    text += "[%s]" % self.ix(d[1], d[2])
                    d = d[3]
            else:
                f, fd = r.choice(d[1])
                text += "." + f
                d = fd
        return text

    def comp_place(self):
        name, tn = self.r.choice(COMP_VARS)
        return self.place(COMP_DESC[tn], name)

    def composite(self):
        r = self.r
        k = r.randrange(10)
        if k < 5:
            return "%s := %s;" % (self.comp_place(), self.expr())
        if k == 5:
            return "inc(%s, %s);" % (self.comp_place(), self.expr(1))
        if k == 6:
            return "dec(%s);" % self.comp_place()
        if k == 7:
            a, b = r.choice([("ar1", "ar2"), ("ar2", "ar1"), ("rc1", "rc2"), ("rc2", "rc1"),
                             ("rd1.r", "rc1"), ("rc2", "rd1.r"), ("ak1[%s]" % self.ix(0, 1), "rc1"),
                             ("rc1", "ak1[%s]" % self.ix(0, 1))])
            return "%s := %s;" % (a, b)
        if k == 8:
            return "%s := %s;" % (self.var(), self.comp_place())
        return "writeln(%s);" % ", ' ', ".join(self.comp_place() for _ in range(r.randrange(1, 3)))

    def ordinal(self):
        """A statement on the chars and enumerations, and a case."""
        r = self.r
        k = r.randrange(9)
        h = r.choice(self.cvars)
        if k == 0:
            return "%s := chr(abs(%s) mod 300);" % (h, self.expr(1))
        if k == 1:
            return "%s := %s(%s);" % (h, r.choice(["succ", "pred"]), h)
        if k == 2:
            return "%s := %s;" % (h, r.choice(["'a'", "'z'", "'0'", "' '", "chr(255)", "chr(0)", r.choice(self.cvars)]))
        if k == 3 and self.evars:
            e = r.choice(self.evars)
            return "%s := %s;" % (e, r.choice(ENUM + [r.choice(self.evars), "%s(%s)" % (r.choice(["succ", "pred"]), e)]))
        if k == 4:
            return "if %s %s %s then %s" % (h, r.choice(["=", "<>", "<", ">", "<=", ">="]),
                                         r.choice(["'a'", "'m'", r.choice(self.cvars)]), self.simple())
        if k == 5 and self.evars:
            return "if %s %s %s then %s" % (r.choice(self.evars), r.choice(["=", "<>", "<", ">="]),
                                         r.choice(ENUM + self.evars), self.simple())
        return self.case()

    def case(self):
        r = self.r
        kind = r.choice(["int", "int", "char", "enum" if self.evars else "int"])
        if kind == "int":
            # (an Integer: a label outside the range of the selector's type is refused)
            sel, dom, fmt = "integer(%s) mod 14" % self.expr(1), list(range(-3, 12)), str
        elif kind == "char":
            sel, dom = r.choice(self.cvars), list(range(94, 106))
            fmt = lambda v: "'%s'" % chr(v)
        else:
            sel, dom, fmt = r.choice(self.evars), list(range(len(ENUM))), lambda v: ENUM[v]
        used, arms = set(), []
        for _ in range(r.randrange(1, 4)):
            free = [v for v in dom if v not in used]
            if not free:
                break
            lo = r.choice(free)
            k = r.random()
            if k < 0.35:  # a range of up to four consecutive values, all free
                hi = lo
                while hi + 1 in free and hi - lo < r.randrange(1, 4):
                    hi += 1
                used.update(range(lo, hi + 1))
                labels = fmt(lo) if hi == lo else "%s..%s" % (fmt(lo), fmt(hi))
            elif k < 0.6 and len(free) > 1:  # two single labels
                other = r.choice([v for v in free if v != lo])
                used.update((lo, other))
                labels = "%s, %s" % (fmt(lo), fmt(other))
            else:
                used.add(lo)
                labels = fmt(lo)
            arms.append("%s: %s" % (labels, self.simple()))
        text = "case %s of %s" % (sel, " ".join(arms))
        if r.random() < 0.5:
            text += " else " + self.simple()
        return text + " end;"

    asserts = False

    def statement(self):
        r = self.r
        k = r.randrange(12)
        if self.asserts and r.random() < 0.08:
            return "assert(%s);" % self.cond()
        if r.random() < 0.05:
            # checked and unchecked blocks (their statements have no index outside its array:
            # what the blocks do to that check is not said anywhere)
            # (and no subrange: under {$R-} one can hold a value outside its range, and whether a
            # store of it into a wider type is checked is what T7 leaves open)
            saved = (self.safe_index, self.vars, self.sub_casts)
            self.safe_index = True
            self.rminus, self.sub_casts = self.sub_casts, False
            if self.rminus:
                self.vars = [v for v in self.vars if v[1] not in SUBRANGES]
            body = " ".join(self.simple() for _ in range(r.randrange(1, 4)))
            self.safe_index, self.vars, self.sub_casts = saved
            return "%s %s end;" % (r.choice(["checked", "unchecked"]), body)
        if r.random() < 0.18:
            return self.ordinal()
        if r.random() < 0.22:
            return self.composite()
        if k < 7:
            return self.simple()
        if k < 9:
            return "if %s then %s else %s" % (self.cond(), self.simple().rstrip(";"), self.simple())
        if k == 9:
            return "for k := 0 to %d do %s" % (r.randrange(4), self.simple())
        return "writeln(%s);" % ", ' ', ".join(self.expr(1) for _ in range(r.randrange(1, 3)))

    def program(self):
        r = self.r
        lines = []
        mode = r.choice(["", "{$Q-}", "{$R-}", "{$Q-}{$R-}", "{$Q-}{$R-}", "{$Q-}{$R-}"])
        # (H10h: with {$C+} an Assert that is false stops the program; without it none is written)
        self.asserts = r.random() < 0.3
        if self.asserts:
            mode = "{$C+}" + mode
        # Casts to a subrange (unchecked, so a value outside the range) only where {$R-} is on:
        # with checks on, what is done with such a value after a cast of a cast is not defined
        # (a cast between subranges keeps the inner type for the check; see T7).
        self.sub_casts = "{$R-}" in mode
        self.names = list(NAMES)
        self.vars = [(n, t) for n, t in VARS if t in self.names]
        # An enumeration only where {$R-} is off: a Succ of its last value wraps there into
        # what its 32 bits hold (-1 for the Pred of the first), which no rule says yet.
        self.evars = ["e0", "e1"] if "{$R-}" not in mode else []
        lines.append("program rp;")
        if mode:
            lines.append(mode)
        self.safe_index = "{$R-}" in mode
        lines.append("type")
        if self.evars:
            lines.append("  color = (%s);" % ", ".join(ENUM))
        if any(t in SUBRANGES for t in self.names):
            for n, (lo, hi, _) in SUBRANGES.items():
                lines.append("  %s = %d..%d;" % (n, lo, hi))
        for n, text, _ in COMP_TYPES:
            lines.append("  %s = %s;" % (n, text))
        lines.append("var")
        for t in self.names:
            lines.append("  %s: %s;" % (", ".join(n for n, tt in self.vars if tt == t), t))
        for n, tn in COMP_VARS:
            lines.append("  %s: %s;" % (n, tn))
        lines.append("  h0, h1: char;")
        if self.evars:
            lines.append("  e0, e1: color;")
        lines.append("  k: longint; g0, g1: boolean;")
        lines.append("begin")
        init = []
        for n, t in self.vars:
            init.append("%s := %s;" % (n, lit(r.choice(EDGES[t]))))
        lines.append("  " + " ".join(init))
        lines.append("  k := 0; g0 := false; g1 := true;")
        lines.append("  h0 := chr(%d); h1 := chr(%d);" % (r.choice([0, 1, 65, 97, 127, 128, 254, 255]),
                                                         r.choice([0, 255, 100, 200])))
        if self.evars:
            lines.append("  e0 := %s; e1 := %s;" % (r.choice(ENUM), r.choice(ENUM)))
        for n, tn in COMP_VARS:
            for text, leaf in leaves(n, COMP_DESC[tn]):
                lines.append("  %s := %s;" % (text, lit(r.choice(EDGES[leaf]))))
        for _ in range(r.randrange(10, 28)):
            lines.append("  " + self.statement())
        lines.append("  writeln(%s);" % ", ' ', ".join(
            [n for n, _ in self.vars] + ["ord(%s)" % n for n in self.cvars + self.evars]))
        for n, tn in COMP_VARS:
            lines.append("  writeln(%s);" % ", ' ', ".join(t for t, _ in leaves(n, COMP_DESC[tn])))
        lines.append("end.")
        return "\n".join(lines) + "\n"


# strings (H10h): programs of ansistrings, characters, LongInts and Booleans, with the field
# widths of writeln. The rules S1-S4 are those of Free Pascal, which --fpc runs as a fourth opinion
# (it does not say where a run-time error is, and does not tell a range error from an index one).
STRLITS = ["''", "'a'", "'abc'", "'Hello'", "'hello world'", "'ab'", "'zzz'", "'AbC'", "'  '", "'x'",
           "#200", "#65", "'a'#200'b'", "'Z'", "'0123456789'"]
CHARLITS = ["'a'", "'z'", "'A'", "'Z'", "' '", "'0'", "'~'", "#200", "#255", "#1", "'{'", "'`'"]


class SGen:
    def __init__(self, rng):
        self.r = rng
        self.svars = ["s0", "s1", "s2"]
        self.cvars = ["c0", "c1"]
        self.ivars = ["i0", "i1", "i2"]

    def se(self, d=0):
        r = self.r
        k = r.random()
        if d > 2 or k < 0.3:
            return r.choice(STRLITS) if r.random() < 0.4 else r.choice(self.svars)
        if k < 0.55:
            return "(%s + %s)" % (self.se(d + 1), self.se(d + 1))
        if k < 0.8:
            # (ansistring(): Free Pascal does a copy of a literal as a ShortString one)
            return "copy(ansistring(%s), %s, %s)" % (self.se(d + 1), self.ie(d + 1), self.ie(d + 1))
        if k < 0.9:
            return "(%s + %s)" % (self.se(d + 1), self.ce(d + 1))
        return "(%s + %s)" % (self.ce(d + 1), self.ce(d + 1))

    def ie(self, d=0):
        r = self.r
        k = r.random()
        if d > 2 or k < 0.25:
            return lit(r.choice([0, 1, 2, 3, 5, 7, 10, 12, -1, -2, -5, 100])) if r.random() < 0.5 \
                else r.choice(self.ivars)
        if k < 0.45:
            return "length(%s)" % self.se(d + 1)
        if k < 0.6:
            return "pos(ansistring(%s), ansistring(%s))" % (self.se(d + 1), self.se(d + 1))
        if k < 0.7:
            return "ord(%s)" % self.ce(d + 1)
        if k < 0.85:
            return "(%s %s %s)" % (self.ie(d + 1), r.choice(["+", "-"]), self.ie(d + 1))
        return "(%s mod 7)" % self.ie(d + 1)

    def ce(self, d=0):
        r = self.r
        k = r.random()
        if d > 2 or k < 0.35:
            return r.choice(CHARLITS) if r.random() < 0.5 else r.choice(self.cvars)
        if k < 0.55:
            return "upcase(%s)" % self.ce(d + 1)
        if k < 0.7:
            return "chr(abs(longint(%s)) mod 256)" % self.ie(d + 1)
        v = r.choice(self.svars)
        if k < 0.97:  # (an index inside the string; an empty one divides by zero)
            return "%s[abs(longint(%s)) mod length(%s) + 1]" % (v, self.ie(d + 1), v)
        # (may be outside: an error; it has a variable, as Free Pascal refuses a constant one)
        return "%s[%s + %s]" % (v, r.choice(self.ivars), self.ie(d + 1))

    def cond(self):
        r = self.r
        k = r.random()
        if k < 0.35:
            return "(%s %s %s)" % (self.se(1), r.choice(["=", "<>", "<", "<=", ">", ">="]), self.se(1))
        if k < 0.6:
            return "(%s %s %s)" % (self.ie(1), r.choice(["=", "<>", "<", "<=", ">", ">="]), self.ie(1))
        if k < 0.8:
            return "(%s %s %s)" % (self.ce(1), r.choice(["=", "<>", "<", ">"]), self.ce(1))
        return "(pos(ansistring(%s), ansistring(%s)) > 0)" % (self.se(1), self.se(1))

    def simple(self):
        r = self.r
        k = r.randrange(12)
        v = r.choice(self.svars)
        if k < 3:
            return "%s := %s;" % (v, self.se())
        if k == 3:
            return "%s := %s;" % (r.choice(self.cvars), self.ce())
        if k == 4:
            return "%s := %s;" % (r.choice(self.ivars), self.ie())
        if k == 5:
            return "if length(%s) > 0 then %s[abs(longint(%s)) mod length(%s) + 1] := %s;" % (
                v, v, self.ie(1), v, self.ce(1))
        if k == 6 and r.random() < 0.3:
            return "%s[%s + %s] := %s;" % (v, r.choice(self.ivars), self.ie(1), self.ce(1))  # (may be outside)
        if k == 6:
            return "%s := %s;" % (v, self.se())
        if k < 9:
            return "delete(%s, %s, %s);" % (v, self.ie(1), self.ie(1))
        return "insert(%s, %s, %s);" % (self.se(1), v, self.ie(1))

    def item(self):
        r = self.r
        k = r.random()
        e = self.se(1) if k < 0.4 else self.ie(1) if k < 0.7 else self.ce(1) if k < 0.85 else self.cond()
        if r.random() < 0.5:
            e += ":" + (lit(r.randint(-2, 12)) if r.random() < 0.6 else self.ie(2))
        return e

    def statement(self):
        r = self.r
        k = r.randrange(10)
        if k < 5:
            return self.simple()
        if k == 5:
            return "if %s then %s else %s" % (self.cond(), self.simple().rstrip(";"), self.simple())
        if k == 6:
            return "for k := 0 to %d do %s" % (r.randrange(3), self.simple())
        return "writeln(%s);" % ", '|', ".join(self.item() for _ in range(r.randrange(1, 4)))

    def program(self):
        r = self.r
        lines = ["program rp;", "var", "  s0, s1, s2: ansistring;", "  c0, c1: char;",
                 "  i0, i1, i2, k: longint;", "begin"]
        for v in self.svars:
            lines.append("  %s := %s;" % (v, r.choice(STRLITS)))
        lines.append("  c0 := %s; c1 := %s; i0 := %s; i1 := %d; i2 := %d;" % (
            r.choice(CHARLITS), r.choice(CHARLITS), lit(r.randint(-3, 9)), r.randint(0, 20), r.choice([0, 1, 7, 100])))
        for _ in range(r.randrange(8, 24)):
            lines.append("  " + self.statement())
        for v in self.svars:
            lines.append("  writeln(length(%s), '|', %s, '|');" % (v, v))
        lines.append("  writeln(c0, c1, ' ', i0, ' ', i1, ' ', i2);")
        lines.append("end.")
        return "\n".join(lines) + "\n"


# arrays and records (H10g): the type declarations, a description of each (so that the
# generator can name its places), and the variables
INT = lambda n: ("int", n)
D_REC = ("rec", [("x", INT("longint")), ("y", INT("byte")), ("z", INT("int64"))])
COMP_TYPES = [
    ("tarr1", "array[1..4] of longint", ("arr", 1, 4, INT("longint"))),
    ("tarr2", "array[-2..3] of byte", ("arr", -2, 3, INT("byte"))),
    ("tmat", "array[0..2, 1..3] of int64", ("arr", 0, 2, ("arr", 1, 3, INT("int64")))),
    ("tnest", "array[0..2] of array[1..2] of word", ("arr", 0, 2, ("arr", 1, 2, INT("word")))),
    ("trec", "record x: longint; y: byte; z: int64 end", D_REC),
    ("trec2", "record n: shortint; arr: array[0..2] of cardinal; r: trec end",
     ("rec", [("n", INT("shortint")), ("arr", ("arr", 0, 2, INT("cardinal"))), ("r", D_REC)])),
    ("tarec", "array[0..1] of trec", ("arr", 0, 1, D_REC)),
]
COMP_DESC = {n: d for n, _, d in COMP_TYPES}
COMP_VARS = [("ar1", "tarr1"), ("ar2", "tarr1"), ("at1", "tarr2"), ("mx1", "tmat"), ("ns1", "tnest"),
             ("rc1", "trec"), ("rc2", "trec"), ("rd1", "trec2"), ("ak1", "tarec")]


def leaves(text, d):
    """Every number of a place of description d, as source text."""
    if d[0] == "int":
        return [(text, d[1])]
    out = []
    if d[0] == "arr":
        for i in range(d[1], d[2] + 1):
            out += leaves("%s[%d]" % (text, i), d[3])
    else:
        for f, fd in d[1]:
            out += leaves("%s.%s" % (text, f), fd)
    return out


NAMES_BY_VAR = {n: t for n, t in VARS}
ENUM = ["red", "green", "blue", "cyan", "black"]


# --- comparing with the compilers --------------------------------------------

ENDING = re.compile(r"Runtime error: (?:unhandled exception (\w+) at \S+?:(\d+):\d+|"
                    r"(array index out of bounds|string index out of bounds|value out of range|'chr' argument out of range|'succ' of the last value of its type|"
                    r"'pred' of the first value of its type) at \S+?:(\d+):\d+)")
KINDS = {"EIntOverflow": "overflow", "EDivByZero": "divzero", "ERangeError": "range",
         "EAssertionFailed": "assert"}


def compiled(comp, src, tmp, tag):
    path = os.path.join(tmp, tag + ".pas")
    exe = os.path.join(tmp, tag)
    with open(path, "w") as f:
        f.write(src)
    # (comp may carry options, as %p3 does in a test)
    c = subprocess.run(shlex.split(comp, posix=os.name != "nt") +
                       ["--no-project", "--mode=objfpc", "-O0", "-fdiagnostics-color=never",
                        path, "-o", exe], capture_output=True, text=True, timeout=60)
    if c.returncode != 0:
        return ("compile", c.stderr.strip().splitlines()[0] if c.stderr.strip() else "")
    try:
        p = subprocess.run([exe], capture_output=True, timeout=20)
    except subprocess.TimeoutExpired:
        return ("hang", "")
    # (no newline translation, which would turn a program's #13 into a line end; but on Windows
    # a line end is two bytes)
    p.stdout, p.stderr = (b.decode("latin-1").replace("\r\n", "\n") if os.name == "nt" else b.decode("latin-1")
                          for b in (p.stdout, p.stderr))
    end = None
    if p.returncode != 0:
        m = ENDING.search(p.stderr + p.stdout)
        if not m:
            return ("odd", p.stderr[:200])
        end = ((KINDS.get(m.group(1), m.group(1)) if m.group(1) else
                "bounds" if m.group(3) in ("array index out of bounds", "string index out of bounds") else "range"),
               int(m.group(2) or m.group(4)))
    return ("run", (p.stdout, end))


def fpc_run(fpc, src, tmp):
    """Free Pascal with range and overflow checks: its output, and its error number."""
    path = os.path.join(tmp, "f.pas")
    exe = os.path.join(tmp, "f")
    with open(path, "w") as f:
        f.write(src)
    c = subprocess.run(shlex.split(fpc) + ["-Mobjfpc", "-Cr", "-Co", "-o" + exe, path],
                       capture_output=True, text=True, timeout=120)
    if c.returncode != 0:
        return ("compile", (c.stdout.strip().splitlines() or [""])[-1])
    try:
        p = subprocess.run([exe], capture_output=True, timeout=20)
    except subprocess.TimeoutExpired:
        return ("hang", "")
    p.stdout, p.stderr = (b.decode("latin-1").replace("\r\n", "\n") if os.name == "nt" else b.decode("latin-1")
                          for b in (p.stdout, p.stderr))
    m = re.search(r"Runtime error (\d+)", p.stderr + p.stdout)
    return ("run", (p.stdout[:m.start()] if m else p.stdout, int(m.group(1)) if m else None))


FPC_KINDS = {200: "divzero", 215: "overflow", 201: "range"}


def same_as_fpc(r, mine):
    """What Free Pascal wrote, and the kind of its error (not its line, and a range error and
    an index one are one error 201)."""
    if r[0] != "run":
        return False
    out, end = r[1]
    mout, mend = mine
    kind = (mend[0] if mend else None)
    kind = "range" if kind in ("bounds", "range") else kind
    # (what is written before the error: the line it was in the middle of is not compared)
    # (Free Pascal loses what it had buffered when it stops with an error, and does the value of
    # an assignment after its index, so which error it reaches first can differ: that both stop
    # is what is compared)
    if end is not None or mend:
        return (end is not None) == bool(mend)
    return out == mout


def complete(run):
    """What a run wrote, without the line it was in the middle of when it failed: p3 writes
    the arguments of a writeln that contain a cast one by one and the others after all
    are evaluated, which no rule of the document speaks of."""
    out, end = run
    return (out[: out.rfind("\n") + 1] if end else out), end


def one(args, i):
    rng = random.Random(args.seed * 1000003 + i)
    src = (SGen if args.strings else Gen)(rng).program()
    try:
        out, end, rules = interpret(src)
    except Outside as e:
        return ("outside", i, src, str(e))
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
        res = {}
        # (the same compiler with check elision off must give the same: elision is a speed-up)
        for tag, comp in (("p3", args.p3), ("self", args.self_),
                          ("p3 -fno-check-elision", args.p3 + " -fno-check-elision")):
            if comp:
                res[tag] = compiled(comp, src, tmp, tag.split()[0])
        if args.fpc:
            res["fpc"] = fpc_run(args.fpc, src, tmp)
    if res["p3"][0] == "compile":
        return ("compile", i, src, res["p3"][1])
    diffs = []
    for tag, r in res.items():
        if tag == "fpc":
            if not same_as_fpc(r, (out, end)):
                diffs.append("fpc: %s\n   reference: output %r ending %s" % (r, out[-120:], end))
        elif r[0] != "run":
            diffs.append("%s: %s %s" % (tag, r[0], r[1]))
        elif complete(r[1]) != complete((out, end)):
            diffs.append("%s: output %r ending %s\n   reference: output %r ending %s" % (
                tag, r[1][0][-120:], r[1][1], out[-120:], end))
    return ("differ" if diffs else "same", i, src, "\n".join(diffs) + "\nrules applied: " + " ".join(rules),
            end)


CHECKLINE = re.compile(r"CHECK:\s?(.*?)\s*$")


def check_file(path):
    """("ok", number of checks), ("outside", why) or ("failed", what) for the CHECK lines
    of a test of the compilers, matched in order as substrings of the lines of the output,
    as FileCheck does. Only the lines of the program's output are in what the interpreter
    gives: a file that ends in an error is outside, as are the ones with `not %t`."""
    src = open(path).read()
    wanted = [m.group(1) for line in src.split("\n") for m in [CHECKLINE.search(line)] if m]
    try:
        out, end, _ = interpret(src)
    except Outside as e:
        return "outside", str(e)
    if end:
        return "failed", "the interpreter stops with %s at line %d" % end
    lines = out.split("\n")
    at = 0
    for n, text in enumerate(wanted, 1):
        while at < len(lines) and text not in lines[at]:
            at += 1
        if at == len(lines):
            return "failed", "check %d, %r, is not in the output after the lines matched before" % (n, text)
        at += 1
    return "ok", len(wanted)


def report(name, res):
    kind, what = res
    if kind == "ok":
        return "%s: ok, %d checks" % (name, what)
    if kind == "outside":
        return "%s: outside subset" % name
    return "%s: FAILED: %s" % (name, what)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--run")
    ap.add_argument("--check")
    ap.add_argument("--acceptance")
    ap.add_argument("--p3")
    ap.add_argument("--self", dest="self_")
    ap.add_argument("--count", type=int, default=200)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--strings", action="store_true", help="programs of strings (H10h)")
    ap.add_argument("--fpc", help="also run Free Pascal (a command), with its range and overflow checks")
    ap.add_argument("--small-constants", action="store_true",
                    help="literals are 0 to 9 (no folded constant at the limits of a type)")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--out", default="p3-reference-out")
    args = ap.parse_args()
    global SMALL_CONSTANTS
    SMALL_CONSTANTS = args.small_constants
    if args.check:
        res = check_file(args.check)
        print(report(os.path.basename(args.check), res))
        if res[0] == "outside":
            print("  (%s)" % res[1])
        return 1 if res[0] == "failed" else 0
    if args.acceptance:
        bad = 0
        for name in sorted(os.listdir(args.acceptance)):
            if name.startswith("semantics-") and name.endswith(".pas"):
                res = check_file(os.path.join(args.acceptance, name))
                print(report(name, res))
                bad += res[0] == "failed"
        return 1 if bad else 0
    if args.run:
        out, end, rules = interpret(open(args.run).read())
        sys.stdout.write(out)
        print("ended:", end or "normally", "| rules:", " ".join(rules))
        return 0
    if not args.p3:
        ap.error("--p3 or --run is needed")
    os.makedirs(args.out, exist_ok=True)
    counts = {}
    ends = {}
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as ex:
        for r in ex.map(lambda i: one(args, i), range(args.count)):
            counts[r[0]] = counts.get(r[0], 0) + 1
            if r[0] in ("same", "differ") and len(r) > 4:
                key = r[4][0] if r[4] else "normal"
                ends[key] = ends.get(key, 0) + 1
            if r[0] in ("differ", "outside", "compile") and (r[0] == "differ" or args.count <= 50):
                name = os.path.join(args.out, "rp%04d.%s" % (r[1], r[0]))
                with open(name + ".pas", "w") as f:
                    f.write(r[2])
                with open(name + ".txt", "w") as f:
                    f.write(r[3] + "\n")
                if r[0] == "differ":
                    print("differ", name + ".pas")
                    print("   " + r[3].replace("\n", "\n   ")[:1500])  # (what differs, for a log)
    print("%d programs: %s" % (args.count, ", ".join("%d %s" % (v, k) for k, v in sorted(counts.items()))))
    print("how the programs that both could run ended: " + ", ".join(
        "%d %s" % (v, k) for k, v in sorted(ends.items())))
    return 1 if counts.get("differ") else 0


if __name__ == "__main__":
    sys.exit(main())
