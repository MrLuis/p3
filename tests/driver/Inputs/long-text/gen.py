#!/usr/bin/env python3
"""Writes programs whose names, texts or paths are longer than 255
characters (tests/driver/long-text*.test): gen.py <directory>."""
import os
import sys

sys.dont_write_bytecode = True
from gen_names import DEEP, NAME

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
# Two names that agree in their first 300 characters.
N = NAME
A, B = N + "a", N + "b"


def write(name, text):
    path = os.path.join(out, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


write("names.pas", """program names;
type
  T%(A)s = record %(A)s, %(B)s: integer end;
  E = (e%(A)s, e%(B)s);
  C%(A)s = class
    procedure %(A)s;
    procedure %(B)s;
  end;
var
  %(A)s, %(B)s: integer;
  r: T%(A)s;
  o: C%(A)s;

procedure C%(A)s.%(A)s; begin write(' method-a') end;
procedure C%(A)s.%(B)s; begin write(' method-b') end;
procedure p%(A)s; begin write(' routine-a') end;
procedure p%(B)s; begin write(' routine-b') end;

begin
  %(A)s := 1; %(B)s := 2; writeln('variables ', %(A)s, ' ', %(B)s);
  r.%(A)s := 3; r.%(B)s := 4; writeln('fields ', r.%(A)s, ' ', r.%(B)s);
  writeln('enum ', ord(e%(B)s));
  write('calls'); p%(A)s; p%(B)s;
  o := C%(A)s.Create; o.%(A)s; o.%(B)s; o.Free; writeln;
end.
""" % {"A": A, "B": B})

# A routine's full name holds its parents' names.
depth = 100
write("nested.pas", "program nested;\n" +
      "".join("procedure q%d;\n" % i for i in range(depth)) +
      "".join("begin %s end;\n" % ("writeln('innermost')" if i == 0 else "q%d" % (depth - i))
              for i in range(depth)) +
      "begin q0 end.\n")

dims = 300
write("dims.pas", "program dims;\nvar a: array[%s] of integer;\nbegin a[%s] := 5; writeln('element ', a[%s]) end.\n"
      % (", ".join(["0..0"] * dims), ", ".join(["0"] * dims), ", ".join(["0"] * dims)))

write("define.pas", "program define;\nbegin {$IFDEF %s} writeln('defined') {$ELSE} writeln('not defined') {$ENDIF} end.\n" % N)

write("external.pas", "program external_;\nprocedure p; external name '%s';\nbegin p end.\n" % ("x" * 300))

# A column past what debug information can hold.
write("column.pas", "program column;\nvar x: integer;\nbegin" + " " * 70000 + "x := 7; writeln('column ', x) end.\n")

# Paths: the deep directory.
deep = DEEP
write(deep + "/main.pas", "program main;\n{$I inc.inc}\nbegin writeln('included ', k) end.\n")
write(deep + "/inc.inc", "const k = 7;\n")
write(deep + "/units/deepunit.pas", "unit deepunit;\ninterface\nprocedure hello;\nimplementation\nprocedure hello; begin writeln('from the unit') end;\nend.\n")
write("uses.pas", "program uses_;\nuses deepunit;\nbegin hello end.\n")
