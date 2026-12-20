// Keep and Opaque of the benchmarking unit at -O2: the work between them is
// neither removed nor done when compiling.
// RUN: %p3 --mode=objfpc -O2 -S --emit-llvm %s -o - | FileCheck %s
// (Work is inlined into main; the barrier is inlined too where the runtime's
// IR is.)
// CHECK-LABEL: define {{.*}}@main(
// CHECK: {{asm sideeffect ""|@__pas_bench_keep}}
// CHECK: {{mul|shl}}
// CHECK: {{asm sideeffect ""|@__pas_bench_keep}}
program keepdemo;
uses benchmarking;

procedure Work;
var
  i, sum: Int64;
begin
  sum := 0;
  for i := 1 to 100 do
    sum := sum + Opaque(i) * 7;
  Keep(sum);
end;

begin
  Work;
end.
