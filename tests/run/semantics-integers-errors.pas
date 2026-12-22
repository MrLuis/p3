// The rules of docs/verification-semantics.md that end a program with an error and are shown
// here by catching it (T3, A6, A7), in objfpc.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2 && %t.o2 | FileCheck %s
program semanticsintegerserrors;
var
  b: Byte;
  q: Int64;
  qw: QWord;
  c: Cardinal;
  w: Word;
begin
  // T3: a constant that is not negative takes the QWord of the other operand, an Int64 constant
  // too: qw + Int64(5) is a QWord sum, so it overflows where an Int64 one would not.
  qw := 18446744073709551615;
  try
    WriteLn('T3c ', qw + Int64(5));
  except
    on EIntOverflow do WriteLn('T3c overflow');
  end;
  // CHECK: T3c overflow
  // T3: a Cardinal and a Word make a Cardinal sum, so 3 - 60000 is an overflow.
  c := 3; w := 60000;
  try
    WriteLn('T3w ', c - w);
  except
    on EIntOverflow do WriteLn('T3w overflow');
  end;
  // CHECK: T3w overflow
  // A7: with {$Q-} alone Inc of a byte is still stopped by {$R+}, as an overflow.
{$Q-}
  b := 255;
  try
    Inc(b);
    WriteLn('A7b ', b);
  except
    on EIntOverflow do WriteLn('A7b overflow');
  end;
  // CHECK: A7b overflow
{$Q+}
  // A6: Inc(v, n) of a QWord is done in QWord, with n taken as an Int64: -1 is 2^64 - 1, and
  // 5 + (2^64 - 1) overflows where qw + q (an Int64 sum) would give 4.
  qw := 5; q := -1;
  try
    Inc(qw, q);
    WriteLn('A6i ', qw);
  except
    on EIntOverflow do WriteLn('A6i overflow');
  end;
  // CHECK: A6i overflow
  WriteLn('A6j ', qw + q);
  // CHECK: A6j 4
end.
