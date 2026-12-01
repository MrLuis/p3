#!/usr/bin/env python3
"""Writes a program with one construct nested n deep (tests/sema/
nesting-limit.test): gen.py <kind> <n> <output file>."""
import sys

kind, n, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
head = ("program deep;\n"
        "type PN = ^TN; TN = record nx: PN end;\n"
        "var x, y: integer; b: boolean; s: string; p: PN;\n"
        "function f(a: integer): integer; begin f := a end;\n")


def program(body):
    return head + "begin\n" + body + "\nend.\n"


if kind == "add":
    text = program("y := 1; x := y" + " + y" * n + "; writeln(x)")
elif kind == "concat":
    text = program("s := ''; s := s" + " + 'a'" * n + "; writeln(length(s))")
elif kind == "not":
    text = program("b := " + "not " * n + "b; writeln(b)")
elif kind == "negate":
    text = program("x := " + "- " * n + "y")
elif kind == "deref":
    text = program("p := p" + "^.nx" * n)
elif kind == "elseif":
    text = program("x := %d;\nif x = 0 then y := 0\n" % (n - 1) +
                   "".join("else if x = %d then y := %d\n" % (i, i) for i in range(1, n)) +
                   "else y := -1;\nwriteln(y)")
elif kind == "calls":
    text = program("x := " + "f(" * n + "y" + ")" * n)
elif kind == "routines":
    # (short names: the self-hosted compiler cuts long ones, see SH9)
    text = (head + "".join("procedure q%d;\n" % i for i in range(n)) +
            "begin end;\n" * n + "begin end.\n")
elif kind == "afteruses":
    # (loading the unit for 'async' happens in the middle of the routine's
    # heading: the parser's count must come through it)
    text = ("program deep;\nuses sysutils;\nfunction s: async;\n"
            "var x: integer;\nbegin\n  x := " + "- " * n + "x\nend;\n"
            "begin\nend.\n")
else:
    sys.exit("unknown kind " + kind)
open(out, "w").write(text)
