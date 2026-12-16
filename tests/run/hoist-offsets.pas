{ Bounds checks of a loop whose accesses are a[i + c] (G4 of localdocs/todo.md):
  one check before the loop for the lowest and the highest index, not one in
  each iteration. Each scenario is run by number; the ones that go out of
  bounds stop with the error (some before the first iteration, since the
  check is before the loop), the others write their sums.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t 0 | diff - %S/hoist-offsets.expected
  RUN: not %t 1 2>&1 | FileCheck %s --check-prefix=E
  RUN: not %t 2 2>&1 | FileCheck %s --check-prefix=E
  RUN: not %t 3 2>&1 | FileCheck %s --check-prefix=E
  RUN: not %t 4 2>&1 | FileCheck %s --check-prefix=E
  RUN: not %t 5 2>&1 | FileCheck %s --check-prefix=E
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast 0 | diff - %S/hoist-offsets.expected
  RUN: not %t.fast 1 2>&1 | FileCheck %s --check-prefix=E
  RUN: not %t.fast 2 2>&1 | FileCheck %s --check-prefix=E
  RUN: not %t.fast 3 2>&1 | FileCheck %s --check-prefix=E
  RUN: not %t.fast 4 2>&1 | FileCheck %s --check-prefix=E
  RUN: not %t.fast 5 2>&1 | FileCheck %s --check-prefix=E
  RUN: %p3 --mode=objfpc -fno-check-elision %s -o %t.all
  RUN: %t.all 0 | diff - %S/hoist-offsets.expected
  E: array index out of bounds
}
program hoistoffsets;
{$H+}

uses sysutils;

type
  TInts = array of Integer;

var
  A, B: TInts;

procedure Fill(N: Integer);
var
  I: Integer;
begin
  SetLength(A, N);
  SetLength(B, N);
  for I := 0 to N - 1 do
    A[I] := I * 3 mod 17;
end;

{ the blur: right bounds }
function Blur(N: Integer): Integer;
var
  S, D: TInts;
  I, K, T: Integer;
begin
  SetLength(S, N);
  SetLength(D, N);
  for I := 0 to N - 1 do
    S[I] := I * 3 mod 17;
  for K := 1 to 3 do
    for I := 1 to N - 2 do
      D[I] := (S[I - 1] + S[I] + S[I + 1]) div 3;
  T := 0;
  for I := 0 to N - 1 do
    T := T + D[I];
  Result := T;
end;

{ downto, a lower and a higher offset }
function Down(N: Integer): Integer;
var
  S: TInts;
  I, T: Integer;
begin
  SetLength(S, N);
  for I := 0 to N - 1 do
    S[I] := I;
  T := 0;
  for I := N - 3 downto 2 do
    T := T + S[I + 2] - S[I - 2];
  Result := T;
end;

{ i is Int64, a constant on the left, a named constant }
function Wide(N: Integer): Int64;
const
  Two = 2;
var
  S: TInts;
  I: Int64;
  T: Int64;
begin
  SetLength(S, N);
  for I := 0 to N - 1 do
    S[I] := Integer(I);
  T := 0;
  for I := 1 to N - 1 - Two do
    T := T + S[1 + I] + S[I - 1] + S[I + Two];
  Result := T;
end;

{ a span and an open array }
function Spans(const O: array of Integer; P: specialize TSpan<Integer>): Integer;
var
  I, T: Integer;
begin
  T := 0;
  for I := 1 to High(O) - 1 do
    T := T + O[I - 1] * O[I + 1];
  for I := 0 to Length(P) - 2 do
    T := T + P[I + 1] - P[I];
  Result := T;
end;

{ the same index in two loops, and the lower bound of a loop that is not
  entered }
function Empty(N: Integer): Integer;
var
  S: TInts;
  I, T: Integer;
begin
  SetLength(S, N);
  T := 0;
  for I := 5 to 3 do
    T := T + S[I - 9];
  for I := 0 to N - 1 do
    T := T + S[I];
  Result := T;
end;

procedure Scenario(K: Integer);
var
  I, T: Integer;
  Sp: specialize TSpan<Integer>;
begin
  case K of
    0:
      begin
        WriteLn('blur ', Blur(40), ' ', Blur(3), ' ', Blur(2));
        WriteLn('down ', Down(20), ' ', Down(5), ' ', Down(2));
        WriteLn('wide ', Wide(30), ' ', Wide(4), ' ', Wide(3));
        Fill(10);
        Sp := A[2..7];
        WriteLn('spans ', Spans(A, Sp));
        WriteLn('empty ', Empty(6), ' ', Empty(0));
      end;
    1: { the first index is -1 }
      begin
        Fill(8);
        T := 0;
        for I := 0 to 7 do
          T := T + A[I - 1];
        WriteLn(T);
      end;
    2: { the last index is the length }
      begin
        Fill(8);
        T := 0;
        for I := 0 to 7 do
          T := T + A[I] + A[I + 1];
        WriteLn(T);
      end;
    3: { downto: the lowest index is -2 }
      begin
        Fill(8);
        T := 0;
        for I := 7 downto 1 do
          T := T + A[I - 2];
        WriteLn(T);
      end;
    4: { two arrays, one too short }
      begin
        Fill(8);
        SetLength(B, 6);
        T := 0;
        for I := 1 to 6 do
          T := T + A[I - 1] + B[I + 1];
        WriteLn(T);
      end;
    5: { a span }
      begin
        Fill(8);
        Sp := A[0..4];
        T := 0;
        for I := 0 to 4 do
          T := T + Sp[I + 1];
        WriteLn(T);
      end;
  end;
end;

begin
  Scenario(StrToInt(ParamStr(1)));
end.
