{ TSpan<T>, TReadOnlySpan<T>, slicing a[lo..hi], and safe span/bit/vector builtins.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/span.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/span.expected
  RUN: %p3 --mode=objfpc --safe=verified --Wunsafe -c %s -o %t.safe.o
}
program span;
{$R+}
{$H+}

type
  TB4 = vector[4] of Byte;
  TRec = record
    a: integer;
    b: byte;
  end;

generic function SumGeneric<T>(s: specialize TReadOnlySpan<T>): integer;
var
  x: T;
  total: integer;
begin
  total := 0;
  for x in s do
    total := total + Ord(x);
  Result := total;
end;

function SumBytes(s: specialize TReadOnlySpan<Byte>): integer;
var
  i, acc: integer;
begin
  acc := 0;
  for i := 0 to High(s) do
    acc := acc + s[i];
  Result := acc;
end;

procedure IncBytes(s: specialize TSpan<Byte>);
var
  i: integer;
begin
  for i := 0 to High(s) do
    s[i] := s[i] + 1;
end;

procedure TestAll;
var
  arr: array[0..4] of Byte;
  dyn: array of Byte;
  cbuf: array[0..5] of Char;
  sp: specialize TSpan<Byte>;
  ro: specialize TReadOnlySpan<Char>;
  s: ansistring;
  ss: string[10];
  v: TB4;
  bits: qword;
  d: double;
  p: pointer;
  r: TRec;
begin
  arr[0] := 1; arr[1] := 2; arr[2] := 3; arr[3] := 4; arr[4] := 5;
  SetLength(dyn, 4);
  dyn[0] := 10; dyn[1] := 20; dyn[2] := 30; dyn[3] := 40;
  sp := arr;
  IncBytes(sp[1..3]);
  WriteLn(SumBytes(arr));
  WriteLn(SumBytes(dyn[1..2]));
  WriteLn(Length(arr[5..4]), ' ', Length(dyn[4..]));
  s := 'abcdef';
  ro := s[2..5];
  WriteLn(SpanToString(ro));
  ss := 'hello';
  WriteLn(SpanToString(ss[2..4]));
  SpanCopy(s, cbuf);
  SpanCopy('XYZ', cbuf[1..3]);
  WriteLn(SpanToString(cbuf));
  SpanFill(arr[0..2], 7);
  WriteLn(SumBytes(arr));
  v := VectorLoad(TB4, arr, 0);
  WriteLn(v[1], ' ', v[4]);
  v[2] := 99;
  VectorStore(arr, 1, v);
  WriteLn(arr[2]);
  bits := DoubleToBits(3.5);
  d := BitsToDouble(bits);
  WriteLn(d:0:2);
  p := @r;
  WriteLn(PointerAddress(p) <> 0);
  WriteLn(specialize SumGeneric<Byte>(arr[0..2]));
end;

begin
  TestAll;
end.
