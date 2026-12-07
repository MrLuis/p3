{ Digit separators (--mode=tp, objfpc): 1_000, 1_000.000_5e1_0, $FF_FF,
  %1111_0000, &1_7.
  RUN: %p3 --mode=tp %s -o %t
  RUN:  %t > %t.out
  RUN: diff %S/digit-separators.expected %t.out
}
program digitseparators;
const
  Million = 1_000_000;
  Mask = %1111_0000;
var
  a: int64;
  r: double;
begin
  a := $FF_FF + &1_7 + Million;
  r := 1_000.000_5e1_0;
  writeln(a);
  writeln(Mask);
  writeln(r:0:1);
end.
