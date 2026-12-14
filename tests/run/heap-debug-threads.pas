{ Heap debugging (heapstats debug) once threads have started (every block in the debugger's
  table, behind its lock), and the numbers of heap-threads.pas: a block made while only the
  main thread runs, then eight pool tasks that each make and free blocks
  (the counters change atomically from the first thread on); a lost update
  would leave the live bytes off the baseline.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/heap-debug-threads.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/heap-debug-threads.expected
}
{$H+}
{$heapstats debug}
program heapdebugthreads;

uses SysUtils, threading;

function Churn(n: longint): int64;
var
  i: longint;
  p: pointer;
begin
  Result := 0;
  for i := 1 to n do
  begin
    unsafe
      GetMem(p, 16 + i mod 100);
      FreeMem(p);
    end;
    Result := Result + 1;
  end;
end;

function ChurnTask(n: longint): async int64;
begin
  Result := Churn(n);
end;

var
  before, mid, after: TFPCHeapStatus;
  early: pointer;
  ts: array of async int64;
  r: array of int64;
  i: longint;
  total: int64;
begin
  before := GetFPCHeapStatus;
  unsafe
    GetMem(early, 1000);
  end;
  mid := GetFPCHeapStatus;
  SetLength(ts, 8);
  for i := 0 to 7 do
    ts[i] := Pool.Run(ChurnTask(100000));
  total := Churn(100000);
  r := Wait(WhenAll(ts));
  for i := 0 to high(r) do
    total := total + r[i];
  Writeln(total);
  after := GetFPCHeapStatus;
  { the early block is the only one left: threads freed all they made }
  Writeln(after.CurrHeapUsed - mid.CurrHeapUsed);
  Writeln(mid.CurrHeapUsed - before.CurrHeapUsed >= 1000);
  Writeln(after.MaxHeapUsed >= mid.CurrHeapUsed);
  unsafe
    FreeMem(early);
  end;
  after := GetFPCHeapStatus;
  Writeln(after.CurrHeapUsed = before.CurrHeapUsed);
end.
