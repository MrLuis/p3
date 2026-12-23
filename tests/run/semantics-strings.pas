// The rules of docs/verification-semantics.md about strings (S1-S4) and about `checked` and
// `unchecked` blocks (C1). They are those of Free Pascal for an AnsiString, which the
// reference interpreter (utils/p3-reference.py) also reproduces; the errors (an index
// outside a string, and a `checked` store that does not fit) are in semantics-errors.pas.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2 && %t.o2 | FileCheck %s
program semanticsstrings;
var
  s, t: AnsiString;
  c: Char;
  b: Byte;
  w: Word;
  i: LongInt;
begin
  s := 'Hello, World'; t := '';
  // Copy: an index below 1 is 1 and the count stays; a count below 1, or an index past the end, gives ''.
  WriteLn('S2c ', Copy(s, 0, 3), '|', Copy(s, 5, 100), '|', Copy(s, 13, 2), '|', Copy(s, -2, 5), '|', Copy(s, 3, -1), '|');
  // CHECK: S2c Hel|o, World||Hello||
  // Pos finds the first place, and the empty string is not found.
  WriteLn('S2p ', Pos('o', s), ' ', Pos('', s), ' ', Pos('xyz', s), ' ', Pos('World', s), ' ', Pos('o', t));
  // CHECK: S2p 5 0 0 8 0
  // Length and UpCase (only a to z change).
  WriteLn('S2l ', Length(s), ' ', Length(t), ' ', UpCase('a'), UpCase('Z'), UpCase('1'), Ord(UpCase(Chr(200))));
  // CHECK: S2l 12 0 AZ1200
  // Delete does nothing for an index below 1 or past the end, and cuts at the end for a long count.
  Delete(s, 3, 2); WriteLn('S2d ', s);
  // CHECK: S2d Heo, World
  Delete(s, 0, 2); Delete(s, 100, 2); Delete(s, 2, -1); WriteLn('S2d ', s);
  // CHECK: S2d Heo, World
  Delete(s, 2, 100); WriteLn('S2d ', s);
  // CHECK: S2d H
  // Insert puts the string at an index from 1 to Length + 1; one outside is taken to be the nearest.
  s := 'abc'; Insert('XY', s, 2); WriteLn('S2i ', s);
  // CHECK: S2i aXYbc
  Insert('Z', s, 0); Insert('Q', s, 100); WriteLn('S2i ', s);
  // CHECK: S2i ZaXYbcQ
  // Comparison is by the bytes, as unsigned numbers, and the shorter of two equal starts is the smaller.
  WriteLn('S1 ', 'ab' < 'abc', ' ', '' < 'a', ' ', 'B' < 'a', ' ', Chr(200) + 'x' > 'x', ' ', 'abc' = 'abc', ' ', 'a' + 'b');
  // CHECK: S1 TRUE TRUE TRUE TRUE TRUE ab
  // An element is read and written from 1 to Length.
  s := 'abc'; s[2] := 'k'; c := s[3]; WriteLn('S3 ', s, c, Length(s));
  // CHECK: S3 akcc3
  // A field width pads on the left with spaces and never cuts.
  i := -5;
  WriteLn('S4 ', i:6, '|', i:1, '|', i:0, '|', 'Hello':8, '|', 'Hello':3, '|', 'x':4, '|', True:6, '|', 'c':-3, '|');
  // CHECK: S4     -5|-5|-5|   Hello|Hello|   x|  TRUE|c|
  // checked: a store that does not fit a number, and an overflow, stop whatever {$Q} says
  // (see semantics-errors.pas); unchecked wraps, and wraps a store into a Byte too.
  i := 300; b := 200;
{$Q+}{$R+}
  unchecked b := i; w := b + 70000; end;
  WriteLn('C1 ', b, ' ', w);
  // CHECK: C1 44 4508
  i := MaxInt;
  unchecked i := i + 1; b := 255; Inc(b); end;
  WriteLn('C1 ', i, ' ', b);
  // CHECK: C1 -2147483648 0
end.
