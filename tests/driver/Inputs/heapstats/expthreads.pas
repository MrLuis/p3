{$heapstats report}
program expthreads;
uses sysutils, threading;
{ Eight pool tasks and the main thread make blocks, mark every other one as an
  expected leak, and free them all (a free takes the mark off); the main thread
  has marked a block that stays, and leaves one that is not marked. At the end
  the report says exactly one block: a mark left behind, or one taken off twice,
  would show in the count. }

function Churn(n: longint): int64;
var
  i: longint;
  p: pointer;
begin
  Result := 0;
  for i := 1 to n do
  begin
    unsafe GetMem(p, 16 + i mod 100); end;
    if i mod 2 = 0 then
      RegisterExpectedMemoryLeak(p);
    if i mod 7 = 0 then
      UnregisterExpectedMemoryLeak(p);
    unsafe FreeMem(p); end;
    Result := Result + 1;
  end;
end;

function ChurnTask(n: longint): async int64;
begin
  Result := Churn(n);
end;

var
  kept, leak: pointer;
  ts: array of async int64;
  r: array of int64;
  i: longint;
  total: int64;
begin
  unsafe
    GetMem(kept, 1000);
    GetMem(leak, 24);
  end;
  writeln(RegisterExpectedMemoryLeak(kept));
  SetLength(ts, 8);
  for i := 0 to 7 do
    ts[i] := Pool.Run(ChurnTask(50000));
  total := Churn(50000);
  r := Wait(WhenAll(ts));
  for i := 0 to high(r) do
    total := total + r[i];
  writeln(total);
end.
