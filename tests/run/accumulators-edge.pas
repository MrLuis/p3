{ Sums at the edge of what the compiler can prove (R15b): one step below it,
  where the check is gone, the result is right; one step above, it still
  fails, at the operation that overflows, with the sum as it was before.
  RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast && %t.fast | FileCheck %s
  RUN: %p3 --mode=objfpc -fno-check-elision %s -o %t.all && %t.all | FileCheck %s
  CHECK: 2147450880
  CHECK-NEXT: 10737418240
  CHECK-NEXT: -2147450880
  CHECK-NEXT: 1: overflow at 32769
  CHECK-NEXT: 2: overflow at 1
  CHECK-NEXT: 3: overflow at 3
  CHECK-NEXT: 4: overflow at 2
  CHECK-NEXT: 5: overflow at 10
  CHECK-NEXT: 3: overflow at 2
}
program accumulatorsedge;
uses sysutils;

type
  TWords = array of word;
  TInts = array of longint;
  TQuads = array of int64;

var
  w: TWords;
  n: TInts;
  q: TQuads;
  reached: longint;

{ 32768 * 65535 = 2147450880 fits a longint... }
function fits: longint;
var i, x: longint;
begin
  x := 0;
  for i := 1 to 32768 do
    x := x + w[i mod 4];
  fits := x;
end;

{ ...and 32769 * 65535 does not. }
function above: longint;
var i, x: longint;
begin
  x := 0;
  for i := 1 to 32769 do
  begin
    reached := i;
    x := x + w[i mod 4];
  end;
  above := x;
end;

{ Downwards: -32768 - 32767 * 65536 fits, one step more does not. }
function down(steps: longint): longint;
var i, x: longint;
begin
  x := -32768;
  for i := steps downto 1 do
  begin
    reached := i;
    x := x - w[i mod 4] - 1;
  end;
  down := x;
end;

function narrow: longint;
var i, x: longint;
begin
  x := 0;
  for i := 0 to 3 do
  begin
    reached := i;
    x := x + n[i];
  end;
  narrow := x;
end;

function quads: int64;
var i: longint; x: int64;
begin
  x := 0;
  for i := 0 to 3 do
  begin
    reached := i;
    x := x + q[i];
  end;
  quads := x;
end;

{ The extremes of the step's type, in a sum that is proven. }
function wide: int64;
var i: longint; x: int64;
begin
  x := 0;
  for i := 0 to high(n) do
    x := x + n[i] - n[0];
  wide := x;
end;

{ The start of the sum counts. }
function late(start: longint): longint;
var i, x: longint;
begin
  if start > 0 then
    x := maxint - 9
  else
    x := 0;
  for i := 1 to 10 do
  begin
    reached := i;
    x := x + (start and 1);
  end;
  late := x;
end;

procedure try1(which: longint);
var r: int64;
begin
  try
    case which of
      1: r := above;
      2: r := down(32768);
      3: r := narrow;
      4: r := quads;
      5: r := late(1);
    end;
    writeln(which, ': no error, ', r);
  except
    on EIntOverflow do
      writeln(which, ': overflow at ', reached);
  end;
end;

var
  i: longint;
begin
  setlength(w, 4);
  setlength(n, 4);
  setlength(q, 4);
  for i := 0 to 3 do
    w[i] := 65535;
  n[0] := low(longint);
  n[1] := maxint;
  n[2] := maxint;
  n[3] := 2;
  q[1] := high(int64);
  q[2] := 1;
  writeln(fits);
  writeln(wide);
  writeln(down(32767));
  try1(1);
  try1(2);
  try1(3);
  try1(4);
  try1(5);
  n[0] := 0;
  n[2] := 1;
  try1(3);
end.
