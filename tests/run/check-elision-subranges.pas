// What a program does must not depend on check elision (-fno-check-elision turns it off):
// elision may only use what a value is certain to be. A subrange holds a value outside its
// range after a cast to it (not checked) or a store with {$R-}, so the range of a subrange
// type is not such a fact; its host type's is (H14 of localdocs/todo.md).
// RUN: %p3 --mode=objfpc %s -o %t && %t 1 | FileCheck %s --check-prefix=MOD
// RUN: %p3 --mode=objfpc -O2 %s -o %t && %t 1 | FileCheck %s --check-prefix=MOD
// RUN: %p3 --mode=objfpc -fno-check-elision %s -o %t && %t 1 | FileCheck %s --check-prefix=MOD
// RUN: %p3 --mode=objfpc %s -o %t && not %t 2 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: %p3 --mode=objfpc -O2 %s -o %t && not %t 2 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: %p3 --mode=objfpc -fno-check-elision %s -o %t && not %t 2 2>&1 | FileCheck %s --check-prefix=RANGE
// MOD: mod 2 div -357913941 sum 2147483642
// RANGE: value out of range
program checkelisionsubranges;
type
  Small = 3..9;
var
  c: Cardinal;
  p: Small;
  s: Integer;
  h: Small;
begin
  case ParamStr(1) of
    '1': begin
      // p holds -6 (the store is not checked); the operation is an Int64 one with a Cardinal,
      // so c mod p and c div p are the signed ones (T3, T7), not those of 4294967290.
      c := 2147483648;
{$R-}
      p := -6;
{$R+}
      WriteLn('mod ', c mod p, ' div ', c div p, ' sum ', c + p);
    end;
    '2': begin
      // Small(s) is not checked and is 100; widened to an Int64 it is still 100, and the
      // store into h is checked.
      s := 100;
      h := Int64(Small(s));
      WriteLn(h);
    end;
  end;
end.
