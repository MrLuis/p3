// What has no NUL at its end is not a C string, and a string constant is a
// pointer to characters only (as in Free Pascal).
// RUN: not %p3 --mode=objfpc --check %s 2>&1 | FileCheck %s
program p;
var
  S: string[10];
  C: char;
  P: PAnsiChar;
  Q: pointer;
begin
  // CHECK: :[[@LINE+1]]:8: error: invalid typecast from 'string[10]' to 'pchar' (a short string has no end marker: use an 'AnsiString')
  P := PAnsiChar(S);
  // CHECK: :[[@LINE+1]]:8: error: invalid typecast from 'char' to 'pchar' (only between
  P := PAnsiChar(C);
  // CHECK: :[[@LINE+1]]:8: error: invalid typecast from 'string of length 3' to 'pointer' (only between
  Q := pointer('abc');
end.
