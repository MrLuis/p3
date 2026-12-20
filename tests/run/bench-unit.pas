// The benchmarking unit (the measuring of `p3 bench`), used by hand. The
// times themselves differ from run to run: only their form is checked.
// RUN: %p3 --mode=objfpc -O2 %s -o %t
// RUN: not %t --time=0.02 --count=3 | FileCheck %s
// RUN: %t --list | FileCheck %s --check-prefix=LIST
// RUN: %t --filter=Sleep --time=0.02 --count=2 | FileCheck %s --check-prefix=SLEEP
// RUN: not %t --count=0 | FileCheck %s --check-prefix=BAD
program benchmarkingdemo;
{$H+}
uses sysutils, benchmarking;

procedure Multiply;
begin
  Keep(Opaque(6) * 7);
end;

procedure Join;
begin
  Keep(Opaque('ab') + 'cd');
end;

procedure Sleep2;
begin
  sleep(2);
end;

procedure Raises;
begin
  raise Exception.Create('broken');
end;

begin
  // CHECK: p3bench: ok demo.Multiply ns={{[0-9]+\.[0-9]+}} mad={{[0-9]+\.[0-9]+}} iters={{[0-9]+}} allocs={{[0-9.]+}} bytes={{[0-9.]+}} samples={{[0-9.]+,[0-9.]+,[0-9.]+$}}
  // CHECK-NEXT: p3bench: ok demo.Join ns=
  // a call that takes longer than a sample's share is timed once, and its
  // time is at least what it slept (nanoseconds)
  // CHECK-NEXT: p3bench: ok demo.Sleep2 ns={{[0-9][0-9][0-9][0-9][0-9][0-9][0-9]+}}.{{.*}} iters={{[0-9]+}}
  // CHECK-NEXT: p3bench: fail demo.Raises: broken
  // LIST:      p3bench: bench demo.Multiply
  // LIST-NEXT: p3bench: bench demo.Join
  // LIST-NEXT: p3bench: bench demo.Sleep2
  // LIST-NEXT: p3bench: bench demo.Raises
  // SLEEP-NOT: Multiply
  // SLEEP:     p3bench: ok demo.Sleep2
  // SLEEP-NOT: p3bench:
  // BAD: benchmarking: bad argument --count=0
  RunBench('demo.Multiply', @Multiply);
  RunBench('demo.Join', @Join);
  RunBench('demo.Sleep2', @Sleep2);
  RunBench('demo.Raises', @Raises);
  halt(Finish);
end.
