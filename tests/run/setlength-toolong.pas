{ SetLength of a string to more than MaxInt characters stops the program. The
  length was cut to 32 bits: 4294967298 made a string of 2, and code that then
  filled the string wrote past its end.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s --check-prefix=FITS
  RUN: not %t int64 2>&1 | FileCheck %s
  RUN: not %t cardinal 2>&1 | FileCheck %s
  RUN: not %t qword 2>&1 | FileCheck %s
  RUN: not %t constant 2>&1 | FileCheck %s
  RUN: not %t array 2>&1 | FileCheck %s --check-prefix=ARRAY
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | FileCheck %s --check-prefix=FITS
  RUN: not %t.fast int64 2>&1 | FileCheck %s
  RUN: not %t.fast cardinal 2>&1 | FileCheck %s
  RUN: not %t.fast qword 2>&1 | FileCheck %s
  RUN: not %t.fast constant 2>&1 | FileCheck %s
  RUN: not %t.fast array 2>&1 | FileCheck %s --check-prefix=ARRAY
  CHECK-NOT: length
  CHECK: Runtime error: out of memory in a string
  CHECK-NOT: length
  An array's is not cut either: the low 32 bits of this negative one are 1.
  ARRAY: Runtime error: invalid length of a dynamic array
}
{$H+}
program setlengthtoolong;
type
  TShort = string[7];
const
  Wide: Int64 = 4;
var
  s: string;
  t: TShort;
  i: Int64;
  c: Cardinal;
  q: QWord;
  a: array of Byte;
begin
  s := 'abcdef';
  i := 4294967298;
  c := 4294967295;
  q := 18446744073709551615;
  if ParamStr(1) = 'int64' then
    SetLength(s, i)
  else if ParamStr(1) = 'cardinal' then
    SetLength(s, c)
  else if ParamStr(1) = 'qword' then
    SetLength(s, q)
  else if ParamStr(1) = 'constant' then
    SetLength(s, 2147483648)
  else if ParamStr(1) = 'array' then
  begin
    i := -4294967295; SetLength(a, i);
  end
  else
  begin
    { a short string takes what it has room for }
    t := 'ab'; SetLength(t, i); Write(Length(t));
    t := 'ab'; SetLength(t, c); Write(Length(t));
    t := 'ab'; SetLength(t, q); Write(Length(t));
    i := -i; SetLength(t, i); Write(Length(t));
    { and these fit }
    SetLength(s, Wide); Write(' ', s);
    c := 3; SetLength(s, c); Write(' ', s);
    q := 2; SetLength(s, q); Write(' ', s);
    SetLength(s, i); Write(' ', Length(s));
    // FITS: {{^}}7770 abcd abc ab 0
  end;
  WriteLn(' length ', Length(s));
end.
