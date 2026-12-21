{ An array whose size in bytes does not fit an int64 does not crash the
  compiler.
  RUN: %p3 --mode=tp %s --emit-llvm -o - | FileCheck %s
  CHECK: define i32 @main
}
program hugearraysize;
type
  TMatrix = array[1..2147483648, 1..2147483648] of longint;
var
  m: TMatrix;
begin
end.
