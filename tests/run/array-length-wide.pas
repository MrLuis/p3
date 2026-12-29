{ Length and High are a LongInt: of an array with more elements than one
  counts they stop the program. They gave the low 32 bits: 2 for 4294967298
  elements. The array itself works: SetLength makes it, and an Int64 indexes it.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s --check-prefix=FITS
  RUN: not %t length 2>&1 | FileCheck %s
  RUN: not %t high 2>&1 | FileCheck %s
  RUN: not %t just 2>&1 | FileCheck %s
  RUN: not %t inner 2>&1 | FileCheck %s
  RUN: not %t open 2>&1 | FileCheck %s
  RUN: not %t openhigh 2>&1 | FileCheck %s
  RUN: not %t span 2>&1 | FileCheck %s
  RUN: not %t spanhigh 2>&1 | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | FileCheck %s --check-prefix=FITS
  RUN: not %t.fast length 2>&1 | FileCheck %s
  RUN: not %t.fast high 2>&1 | FileCheck %s
  RUN: not %t.fast openhigh 2>&1 | FileCheck %s
  RUN: not %t.fast span 2>&1 | FileCheck %s
  CHECK-NOT: gave
  CHECK: Runtime error: the length of an array does not fit a longint at
  CHECK-NOT: gave
}
program arraylengthwide;
type
  { (no bytes: only the length is large, not the array) }
  TNothing = record end;
  TSpanOf = specialize TReadOnlySpan<TNothing>;
var
  a: array of TNothing;
  m: array of array of TNothing;
  bytes: array of Byte;
  n, sum: Int64;
  what: string;
  e: TNothing;

function OpenLength(const x: array of TNothing): LongInt;
begin
  OpenLength := Length(x);
end;

function OpenHigh(const x: array of TNothing): LongInt;
begin
  OpenHigh := High(x);
end;

function SpanLength(const x: TSpanOf): LongInt;
begin
  SpanLength := Length(x);
end;

function SpanHigh(const x: TSpanOf): LongInt;
begin
  SpanHigh := High(x);
end;

begin
  what := ParamStr(1);
  n := 4294967298;
  if what = 'just' then
    n := 2147483648;
  if what = '' then
  begin
    SetLength(a, MaxInt); { the longest that has a Length }
    // FITS: 2147483647 2147483646 2147483647 2147483646 2147483647 2147483646
    WriteLn(Length(a), ' ', High(a), ' ', OpenLength(a), ' ', OpenHigh(a), ' ',
            SpanLength(a), ' ', SpanHigh(a));
    { a longer one, without its Length }
    SetLength(a, n); a[n - 1] := e;
    sum := 0;
    for e in a[0..4] do
      sum := sum + 1;
    SetLength(a, 7);
    // FITS: 5 7
    WriteLn(sum, ' ', Length(a));
    exit;
  end;
  SetLength(a, n);
  SetLength(m, 1, n);
  if what = 'high' then
    n := High(a)
  else if what = 'inner' then
    n := Length(m[0])
  else if what = 'open' then
    n := OpenLength(a)
  else if what = 'openhigh' then
    n := OpenHigh(a)
  else if what = 'span' then
    n := SpanLength(a)
  else if what = 'spanhigh' then
    n := SpanHigh(a)
  else
    n := Length(a);
  WriteLn('gave ', n, ' ', Length(bytes));
end.
