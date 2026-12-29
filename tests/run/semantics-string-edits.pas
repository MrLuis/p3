// What p3 verify relies on about SetLength, Concat, ShortStrings and `in` (S5-S7 of
// docs/verification-semantics.md). See semantics-strings.pas for S1-S4, which the
// reference interpreter (utils/p3-reference.py) runs too; this file is outside its subset.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t && %t | FileCheck %s
program semanticsstringedits;
{$H+}
var
  s: AnsiString;
  i: LongInt;
  big: Int64;
  short: string[255];
  five: string[5];

function Untouched: AnsiString;
begin
end;
function Next(var n: LongInt): LongInt;
begin
  Inc(n);
  Next := n;
end;

begin
  // SetLength keeps the first characters; below 1 it gives ''. Concat joins.
  s := 'abcdef'; SetLength(s, 4); Write('S5s ', s, Length(s)); SetLength(s, 6);
  Write(' ', Length(s), Copy(s, 1, 4)); SetLength(s, -3); WriteLn(' ', Length(s), '|', s, '|');
  // CHECK: S5s abcd4 6abcd 0||
  s := 'xy'; WriteLn('S5c ', Concat(s, '-', s, 'z'), ' ', Concat(s), ' ', Untouched = '', ' ', Length(Untouched));
  // CHECK: S5c xy-xyz xy TRUE 0
  // The integers of Copy, Delete and Insert are cut to a LongInt: 2^32 + 1 is 1, and 2^31 is below 1.
  big := 4294967297; s := 'hello';
  Write('S5i ', Copy(s, big, big + 1), ' ', Copy(s, 2147483648 + (big - big), 2), ' ');
  Delete(s, big, big); Insert('J', s, big); WriteLn(s);
  // CHECK: S5i he he Jello
  // That of SetLength is not: -(2^32) + 1 is below 1. (Above MaxInt: setlength-toolong.pas.)
  big := 3; SetLength(s, big); Write('S5l ', s, ' '); big := -4294967295; SetLength(s, big); WriteLn(Length(s));
  // CHECK: S5l Jel 0
  // A ShortString: at most 255 characters, or as many as it says.
  short := ''; for i := 1 to 200 do short := short + 'q';
  WriteLn('S6 ', Length(short + short), ' ', Length(short + 'r'), ' ', short < short + 'r', ' ', Pos('r', short + 'r'));
  // CHECK: S6 255 201 TRUE 201
  five := 'abc'; big := 4294967297; SetLength(five, big); WriteLn('S6l ', Length(five), Copy(five, 1, 3));
  // CHECK: S6l 5abc
  five := 'abcdefgh'; Write('S6 ', five, ' '); SetLength(five, 9); Write(Length(five), ' ');
  Delete(five, 2, 3); WriteLn(five, ' ', Copy(five, 0, 1), ' ', five = 'ae');
  // CHECK: S6 abcde 5 ae a TRUE
  // in: the elements that are not 0..255 are not in the set, and x is evaluated once.
  i := 0;
  WriteLn('S7 ', 'b' in ['a'..'c', 'x'], ' ', 'd' in ['a'..'c', 'x'], ' ', 'b' in ['c'..'a'], ' ', 'b' in [], ' ',
          Next(i) in [2..5], ' ', i, ' ', i - 2 in [0..9], ' ', 300 + i in [0..255]);
  // CHECK: S7 TRUE FALSE FALSE FALSE FALSE 1 FALSE FALSE
end.
