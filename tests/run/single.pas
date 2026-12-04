{ single: a 32-bit float. Arithmetic with a real constant stays single,
  with a double widens, assignment narrows, a single and a double pick
  their own overloads.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/single.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/single.expected
}
program SingleTest;

type
  TRec = record a: single; b: double; c: longint; end;
  TV8 = vector[8] of single;

var
  s, t: single;
  d: double;
  i, k: longint;
  r: TRec;
  arr: array[0..3] of single;
  v: TV8;
  f: array[0..7] of single;

function Half(x: single): single;
begin
  Half := x / 2;
end;

procedure Bump(var x: single);
begin
  x := x + 1.5;
end;

function Which(x: double): integer; overload;
begin
  Which := 2;
end;

function Which(x: single): integer; overload;
begin
  Which := 1;
end;

begin
  s := 1.5;
  t := s * 2.5;
  d := s;
  d := d + 0.1;
  i := 7;
  t := t + i;
  writeln(t:0:3);
  writeln(d:0:6);
  writeln(Half(t):0:4);
  s := 0.1;
  d := s;
  writeln(d:0:10);
  writeln(sizeof(single), ' ', sizeof(double), ' ', sizeof(TRec));
  r.a := 3.25; r.b := 3.25; r.c := 3;
  writeln(r.a:0:2, ' ', r.b:0:2, ' ', r.c);
  for k := 0 to 3 do arr[k] := k * 0.5;
  s := 0;
  for k := 0 to 3 do s := s + arr[k];
  Bump(s);
  writeln(s:0:2);
  writeln(sqrt(s):0:5, ' ', abs(-s):0:2, ' ', sqr(s):0:2);
  writeln(trunc(s), ' ', round(s));
  if s > 1.0 then writeln('gt');
  if s = 4.5 then writeln('eq');
  s := 1 / 3;
  writeln(s:0:8);
  writeln(-s:0:8);
  writeln(Single(7):0:1, ' ', Double(s):0:10);
  writeln(Which(s), ' ', Which(d), ' ', Which(1.5));
  for i := 1 to 8 do v[i] := i;
  v := v * 2.5 + 1;
  VectorStore(f, 0, v);
  writeln(f[0]:0:1, ' ', f[7]:0:1);
end.
