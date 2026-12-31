{ An optimized routine keeps the pointer and the length of a local dynamic array
  in registers, next to the variable. Everything that changes the variable has
  to be seen by the next a[i], Length(a), High(a), slice and loop.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/dynarray-registers.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/dynarray-registers.expected
  RUN: %p3 --mode=objfpc -O2 -fno-check-elision %s -o %t.checks
  RUN: %t.checks | diff - %S/dynarray-registers.expected
  RUN: not %t.fast 1 2>&1 | FileCheck %s --check-prefix=NONE
  RUN: not %t.fast 2 2>&1 | FileCheck %s --check-prefix=RANGE
  RUN: not %t.fast 3 2>&1 | FileCheck %s --check-prefix=RANGE
  RUN: not %t.fast 4 2>&1 | FileCheck %s --check-prefix=RANGE
  RUN: not %t.fast 5 2>&1 | FileCheck %s --check-prefix=RANGE
  RUN: not %t.fast 6 2>&1 | FileCheck %s --check-prefix=RANGE
  RUN: not %t.fast 7 2>&1 | FileCheck %s --check-prefix=RANGE
}
{$H+}
program dynarrayregisters;
uses SysUtils;

type
  TInts = array of Integer;
  TGrid = array of array of Integer;
  TWords = array of string;

var
  Global: TInts;

function Made(N, First: Integer): TInts;
var
  I: Integer;
begin
  SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := First + I;
end;

function Sum(const A: array of Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(A) do
    Result := Result + A[I];
end;

function SpanSum(A: specialize TSpan<Integer>): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Length(A) - 1 do
    Result := Result + A[I];
end;

procedure Longer(var A: TInts);
begin
  SetLength(A, Length(A) + 1);
  A[High(A)] := 100;
end;

procedure Fresh(out A: TInts);
begin
  A := Made(2, 70);
end;

procedure Show(const S: string; const A: TInts);
var
  I: Integer;
begin
  Write(S, ' ', Length(A), ':');
  for I := 0 to High(A) do
    Write(' ', A[I]);
  WriteLn;
end;

{ SetLength in a loop that also reads and writes, growing and shrinking }
procedure Resized;
var
  A: TInts;
  I, Total: Integer;
begin
  Total := Length(A);
  for I := 1 to 40 do
  begin
    SetLength(A, I * 7 mod 23 + 1);
    A[High(A)] := I;
    A[0] := A[0] + 1;
    Total := Total + A[High(A)] + Length(A);
  end;
  SetLength(A, 0);
  WriteLn('resized ', Total, ' ', Length(A), ' ', High(A), ' ', A = nil);
end;

{ assignments: an array of someone else, a call, Copy, nil, a list, itself }
procedure Assigned_;
var
  A, B: TInts;
  I: Integer;
begin
  A := Made(3, 10);
  B := A;
  SetLength(B, 5);
  B[0] := 1;
  Show('a', A);
  Show('b', B);
  B := A;
  B[1] := 55; { one array, two names }
  WriteLn('shared ', A[1], ' ', B[1]);
  SetLength(A, 3); { a copy of its own }
  A[1] := 66;
  WriteLn('own ', A[1], ' ', B[1]);
  A := Copy(B, 1, 2);
  Show('copy', A);
  A := A;
  Show('itself', A);
  A := nil;
  WriteLn('nil ', Length(A));
  A := [4, 5, 6, 7];
  Show('list', A);
  for I := 0 to 3 do
    if Odd(I) then
      A := Made(I + 1, I)
    else
      A := B;
  Show('last', A);
  Global := A;
  SetLength(Global, 1);
  Show('kept', A);
end;

{ changed where the routine does not see how }
procedure Outside;
var
  A, B, C, D: TInts;
  P: ^TInts;
  O: TInts absolute D;

  procedure Inner;
  begin
    SetLength(C, Length(C) + 2);
    C[High(C)] := 9;
  end;

var
  I: Integer;
begin
  A := Made(1, 1);
  for I := 1 to 3 do
  begin
    Longer(A);
    A[0] := A[0] + A[High(A)];
  end;
  Show('var', A);
  Fresh(A);
  Show('out', A);
  B := Made(1, 1);
  P := @B;
  SetLength(P^, 3);
  B[2] := 8;
  Show('pointer', B);
  C := Made(1, 1);
  Inner;
  Inner;
  Show('nested', C);
  D := Made(2, 1);
  O := Made(4, 20);
  Show('absolute', D);
end;

{ the result: set by name, by Exit, from a local variable }
function ByExit(N: Integer): TInts;
var
  L: TInts;
begin
  SetLength(Result, 2);
  Result[1] := 5;
  if N = 0 then
    Exit;
  if N = 1 then
    Exit(Made(3, 30));
  L := Made(N, 0);
  L[0] := Length(L) + Length(Result);
  if N = 2 then
    Exit(L);
  Result := L;
  if N = 3 then
  begin
    SetLength(Result, 4);
    Result[3] := Result[0];
    Exit;
  end;
  ByExit := L;
end;

function Tail(N: Integer): TInts;
  ensures Length(Result) = N;
var
  L: TInts;
begin
  L := Made(N, 1);
  L[N - 1] := 77;
  Result := L;
end;

{ loops over the array while it changes, and slices and open arrays of it }
procedure Walked;
var
  A: TInts;
  X, Total: Integer;
begin
  A := Made(4, 1);
  Total := 0;
  for X in A do
  begin
    SetLength(A, Length(A) + X); { the loop goes over the array it began with }
    Total := Total * 10 + X;
  end;
  WriteLn('for in ', Total, ' ', Length(A));
  WriteLn('open ', Sum(A));
  SetLength(A, 2);
  WriteLn('open ', Sum(A), ' ', SpanSum(A[1..High(A)]));
  X := 0;
  while X < Length(A) do
  begin
    if Length(A) < 6 then
      SetLength(A, Length(A) + 1);
    A[X] := X * X;
    X := X + 1;
  end;
  Show('while', A);
end;

{ moved away: the array is empty after it }
procedure Moved;
var
  A, B: isolated TInts;
begin
  SetLength(A, 3);
  B := move A;
  Write('moved ', Length(A), ' ', Length(B));
  SetLength(A, 2);
  A[1] := 4;
  B := move A;
  WriteLn(' ', Length(A), ' ', Length(B), ' ', B[1]);
end;

{ arrays of arrays, and of strings }
procedure Nested;
var
  G: TGrid;
  W: TWords;
  I, J, Total: Integer;
begin
  SetLength(G, 3, 2);
  for I := 0 to High(G) do
    for J := 0 to High(G[I]) do
      G[I][J] := I * 10 + J;
  SetLength(G[1], 5);
  G[1][4] := 1000;
  SetLength(G, 4);
  G[3] := G[1];
  Total := 0;
  for I := 0 to High(G) do
    for J := 0 to High(G[I]) do
      Total := Total + G[I][J];
  WriteLn('grid ', Length(G), ' ', Length(G[3]), ' ', Total);
  for I := 1 to 5 do
  begin
    SetLength(W, I);
    W[I - 1] := IntToStr(I);
    W[0] := W[0] + W[I - 1];
  end;
  WriteLn('words ', W[0], ' ', W[4]);
end;

{ in a routine that catches exceptions }
procedure Caught;
var
  A: TInts;
begin
  A := Made(2, 1);
  try
    SetLength(A, 6);
    A[5] := 3;
    raise Exception.Create('x');
  except
    A[0] := Length(A);
  end;
  Show('caught', A);
end;

{ jumps out of the middle of a loop that changes the array }
procedure Jumped;
var
  A: TInts;
begin
  repeat
    SetLength(A, Length(A) + 1);
    A[High(A)] := Length(A);
    if Odd(Length(A)) then
      continue;
    A := Copy(A, 0, Length(A));
    if Length(A) = 8 then
      break;
    A[0] := A[0] + A[High(A)];
  until Length(A) > 20;
  Show('jumps', A);
end;

{ the checks are all there }
function Wrong(Kind: Integer): Integer;
var
  A: TInts;
  I: Integer;
begin
  Result := 0;
  I := Kind;
  if Kind = 1 then
    Exit(A[0]); { no array yet }
    // NONE: array index out of bounds at {{.*}}dynarray-registers.pas:[[@LINE-1]]:
  SetLength(A, 3);
  A[2] := 1;
  case Kind of
    2: I := 3;
    3: I := -1;
    4: I := Low(Integer);
    5: begin
         I := 2;
         A[I] := 2;
         SetLength(A, 2);
       end;
    6: begin
         I := 0;
         A := nil;
       end;
    7: begin
         I := 2;
         A := Made(2, 0);
       end;
  end;
  A[I] := 5;
  // RANGE: array index out of bounds at {{.*}}dynarray-registers.pas:[[@LINE-1]]:
  Result := A[I];
end;

var
  N: Integer;
begin
  if ParamCount > 0 then
  begin
    WriteLn(Wrong(StrToInt(ParamStr(1))));
    Halt(0);
  end;
  Resized;
  Assigned_;
  Outside;
  for N := 0 to 4 do
    Show('exit', ByExit(N));
  Show('tail', Tail(3));
  Walked;
  Moved;
  Nested;
  Caught;
  Jumped;
  WriteLn('right ', Wrong(0));
end.
