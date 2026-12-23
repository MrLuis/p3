// An empty AnsiString is a null pointer. Writing it with a field width (or without) copies
// nothing and must not hand the null pointer to memcpy (the sanitizers job, which runs this
// with UBSan, found it through tests/codegen/reference-fuzz.test).
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
program writeemptywidth;
var
  s: AnsiString;
begin
  s := '';
  WriteLn('[', s:4, ']', '[', s, ']', '[', s:0, ']', '[', Copy('abc', 5, 2):2, ']');
  // CHECK: [    ][][][  ]
end.
