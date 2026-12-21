{ A parenthesized array index: a[(i)], a[(i + 1)] and a[(i) mod 8] on a plain
  variable. (The self-hosted compiler stripped the parentheses through the
  wrong field and stopped with a nil dereference; found by
  utils/random-programs.py.)
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/index-parens.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/index-parens.expected
}
program indexparens;
var
  a: array[0..7] of longint;
  s: string;
  i: longint;
begin
  for i := 0 to 7 do
    a[(i)] := i * 10;
  i := 3;
  writeln(a[(i)], ' ', a[(i + 1)], ' ', a[(i) mod 8], ' ', a[((i))]);
  s := 'abcdef';
  writeln(s[(i)]);
end.
