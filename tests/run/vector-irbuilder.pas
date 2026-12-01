{ Cases where the self-hosted compiler's own IR builder differed from
  LLVM (SH3; selfhost/tests/ircheck.pas): a vector whose size is not a
  power of two takes the next one (and so do the records holding it), a
  constant scalar left of a vector is broadcast like one right of it,
  trunc of the smallest int64 as a constant folds to it, and so does the
  address of a global as a number.
  RUN: %p3 --mode=tp %s -o %t
  RUN: %t | diff - %S/vector-irbuilder.expected
  RUN: %p3 --mode=tp -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/vector-irbuilder.expected
}
program vectorIRBuilder;
type
  V3 = vector[3] of integer;
  V4 = vector[4] of integer;
  D4 = vector[4] of double;
  TBox = record
    a: char;
    v: V3;
    b: char;
  end;
var
  x: V3;
  box: TBox;
  i: integer;
  a: array[0..9] of integer;
  n, m: V4;
  r, s: D4;
  big: int64;

procedure locals;
var
  l: TBox;
begin
  l.v := x + x;
  l.b := 'z';
  writeln(l.v[1], ' ', l.v[3], ' ', l.b)
end;

begin
  for i := 1 to 3 do
    x[i] := i;
  box.v := x;
  box.b := 'q';
  writeln(sizeof(V3), ' ', sizeof(TBox));
  writeln(box.v[3], ' ', box.b);
  locals;
  for i := 1 to 4 do
  begin
    n[i] := i;
    r[i] := i
  end;
  m := 0 + n;
  writeln(m[1], ' ', m[4]);
  m := 10 - n;
  writeln(m[1], ' ', m[4]);
  m := n * 0;
  writeln(m[1], ' ', m[4]);
  s := 0.5 * r;
  writeln(s[1]:0:1, ' ', s[4]:0:1);
  s := r + (-0.0);
  writeln(s[1]:0:1, ' ', s[4]:0:1);
  big := trunc(-9223372036854775808.0);
  writeln(big);
  big := round(-9223372036854775808.0);
  writeln(big);
  big := pointeraddress(@a[3]);
  writeln(big - pointeraddress(@a))
end.
