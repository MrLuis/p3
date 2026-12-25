{ The routines of strutils whose result is as long as their arguments ask do
  not wrap: a length past maxint is an EIntOverflow (it was a buffer shorter
  than what was copied into it), a count of maxint is the rest of the string,
  and a width below zero pads nothing.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | FileCheck %s
  CHECK: total 0: EIntOverflow
  CHECK: total 32704: EIntOverflow
  CHECK: total 131073: EIntOverflow
  CHECK: total -2: EIntOverflow
  CHECK: total -2147483648: EIntOverflow
  CHECK: twice: 131072
  CHECK: rest: hello!
  CHECK: from the first: !
  CHECK: from below: !hello
  CHECK: none from below: !hello
  CHECK: past the end: hello!
  CHECK: count below zero: hello!hello
  CHECK: narrow: hello hello hello hello
  CHECK: ends: TRUE TRUE FALSE TRUE FALSE
  CHECK: 0 differ
}
{$H+}
program strutilslengths;

uses sysutils, strutils;

var
  Bad: Integer;

procedure TooLong(N, Count: Integer; const Total: string);
var
  S, R: string;
begin
  S := DupeString('x', N);
  try
    R := DupeString(S, Count);
    writeln('total ', Total, ': made ', Length(R));
  except
    on E: Exception do
      writeln('total ', Total, ': ', E.ClassName);
  end;
end;

{ StuffString as its parts, one character at a time }
function Stuff(const S: string; Start, Count: Integer; const Sub: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    if I < Start then
      Result := Result + S[I];
  Result := Result + Sub;
  for I := 1 to Length(S) do
    if I >= Start + Count then
      Result := Result + S[I];
end;

const
  Low32 = -2147483647 - 1;
var
  N, A, C: Integer;
  S: string;
begin
  TooLong(65536, 65536, '0');
  TooLong(100000, 42950, '32704');
  TooLong(65537, 65537, '131073');
  TooLong(2, 2147483647, '-2');
  TooLong(65536, 32768, '-2147483648');
  writeln('twice: ', Length(DupeString(DupeString('x', 65536), 2)));
  writeln('rest: ', StuffString('hello world', 6, 2147483647, '!'));
  writeln('from the first: ', StuffString('hello world', 1, 2147483647, '!'));
  writeln('from below: ', StuffString('hello', Low32, 1, '!'));
  writeln('none from below: ', StuffString('hello', Low32, Low32, '!'));
  writeln('past the end: ', StuffString('hello', 2147483647, 2147483647, '!'));
  writeln('count below zero: ', StuffString('hello', 6, Low32, '!'));
  writeln('narrow: ', PadLeft('hello', Low32), ' ', PadRight('hello', Low32), ' ',
          AddChar('*', 'hello', -2147483647), ' ', AddCharR('*', 'hello', 5));
  writeln('ends: ', EndsStr('', 'abc'), ' ', EndsText('', ''), ' ', EndsStr('abcd', 'abc'), ' ',
          EndsText('BC', 'abc'), ' ', ContainsText('abc', ''));
  Bad := 0;
  for N := 0 to 12 do
  begin
    S := Copy('abcdefghijkl', 1, N);
    for A := -3 to 15 do
      for C := -3 to 18 do
        if StuffString(S, A, C, 'XY') <> Stuff(S, A, C, 'XY') then
          Bad := Bad + 1;
  end;
  S := DupeString('abcdefghij', 40);
  for A := 0 to 45 do
    for C := 0 to 45 do
      if StuffString(S, A * 9, C * 9, 'XY') <> Stuff(S, A * 9, C * 9, 'XY') then
        Bad := Bad + 1;
  writeln(Bad, ' differ');
end.
