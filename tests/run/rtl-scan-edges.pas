{ The routines of sysutils and strutils that look at 16, 32 or 64 bytes at a
  time agree with a loop over single bytes at every length and start around
  the ends of the blocks, also where the text looked for is longer than the
  string. (Their loops end without adding to an index that can be near
  maxint: tests/driver/rtl-scan-loops.test.)
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | FileCheck %s
  CHECK: 0 differ
}
{$H+}
program scanedges;

uses sysutils, strutils;

var
  Bad: Integer;

procedure Same(Got, Want: Integer; const What: string; N, K: Integer);
begin
  if Got <> Want then
  begin
    Bad := Bad + 1;
    if Bad < 10 then
      writeln(What, ' length ', N, ' at ', K, ': ', Got, ', not ', Want);
  end;
end;

function Low1(C: Char): Char;
begin
  if (C >= 'A') and (C <= 'Z') then
    Low1 := Chr(Ord(C) + 32)
  else
    Low1 := C;
end;

function Find(const Sub, S: string; Start: Integer; Fold: Boolean): Integer;
var
  I, J: Integer;
  Ok: Boolean;
begin
  Find := 0;
  for I := Start to Length(S) - Length(Sub) + 1 do
  begin
    Ok := True;
    for J := 1 to Length(Sub) do
      if Fold then
        Ok := Ok and (Low1(S[I + J - 1]) = Low1(Sub[J]))
      else
        Ok := Ok and (S[I + J - 1] = Sub[J]);
    if Ok then
      exit(I);
  end;
end;

var
  N, K, D, Want: Integer;
  S, T, U: string;
begin
  Bad := 0;
  for N := 1 to 300 do
  begin
    S := DupeString('x', N);
    Same(CompareStr(S, S), 0, 'CompareStr', N, 0);
    Same(CompareText(S, UpperCase(S)), 0, 'CompareText', N, 0);
    Same(Ord(LowerCase(S) = S), 1, 'LowerCase', N, 0);
    Same(Pos('y', S), 0, 'Pos', N, 0);
    Same(Pos(S + 'x', S), 0, 'Pos of a longer text', N, 0);
    Same(Pos(DupeString('x', 400), S), 0, 'Pos of a much longer text', N, 0);
    Same(PosEx('x', S, N), N, 'PosEx', N, N);
    Same(PosEx('xx', S, N), 0, 'PosEx past the end', N, N);
    D := 1;
    if N > 40 then
      D := 7;
    K := N;
    while K >= 1 do
    begin
      T := S;
      T[K] := 'q';
      Same(Ord(CompareStr(S, T) > 0), 1, 'CompareStr', N, K);
      Same(Ord(CompareText(S, T) > 0), 1, 'CompareText', N, K);
      Same(Pos('q', T), K, 'Pos', N, K);
      Same(PosEx('q', T, K), K, 'PosEx', N, K);
      Same(PosEx('q', T, 1 + (K - 1) div 2), K, 'PosEx', N, K);
      Same(PosEx('q', T, K + 1), 0, 'PosEx', N, K);
      Want := Find('qx', T, 1, False);
      Same(Pos('qx', T), Want, 'Pos of two', N, K);
      Want := Find('xqx', T, 1, False);
      Same(PosEx('xqx', T, 1), Want, 'PosEx of three', N, K);
      U := StringReplace(T, 'Q', 'z', [rfReplaceAll, rfIgnoreCase]);
      Same(Pos('z', U), K, 'StringReplace', N, K);
      Same(Pos('Q', UpperCase(T)), K, 'UpperCase', N, K);
      Same(Ord(EndsStr(Copy(T, K, N), T)), 1, 'EndsStr', N, K);
      T[K] := 'X';
      Same(CompareText(S, T), 0, 'CompareText', N, K);
      Same(Ord(LowerCase(T) = S), 1, 'LowerCase', N, K);
      K := K - D;
    end;
  end;
  writeln(Bad, ' differ');
end.
