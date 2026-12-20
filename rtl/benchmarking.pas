{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's benchmarking: times a procedure without parameters, one call being one
  operation. RunBench doubles the number of calls until a batch takes long
  enough, then takes samples and writes their median time per call (ns) and
  their spread (the median absolute deviation, in percent of the median).
  Then it calls the procedure some more, counting what the runtime allocates:
  blocks and bytes per call (strings and dynamic arrays too; not what C
  libraries allocate).

  The optimizer removes work whose result nobody uses and does work on
  constants when compiling: Keep(x) says that x is used, and Opaque(x) is x
  in a way the compiler cannot see through.

  The program's arguments: --list, --filter=TEXT (names that have TEXT),
  --time=SECONDS (measuring time per benchmark, 1), --count=N (samples, 10). }
unit benchmarking;

{$H+}

interface

uses sysutils;

type
  TBenchProc = procedure;

procedure Keep(v: Int64); overload;
procedure Keep(v: double); overload;
procedure Keep(v: boolean); overload;
procedure Keep(const v: string); overload;
procedure Keep(v: pointer); overload;

function Opaque(v: Int64): Int64; overload;
function Opaque(v: double): double; overload;
function Opaque(v: boolean): boolean; overload;
function Opaque(const v: string): string; overload;
function Opaque(v: pointer): pointer; overload;

{ A monotonic clock in nanoseconds. }
function NanoTime: Int64;

{ Measures one benchmark (unless --filter or --list says otherwise). }
procedure RunBench(const name: string; proc: TBenchProc);
{ After the last one: the exit status (1 if a benchmark raised). }
function Finish: longint;

implementation

const
  MaxCount = 1000;
  CalibrateNs = 10000000;

procedure rt_keep(p: pointer); cdecl; external name '__pas_bench_keep';
function rt_tick_ns: Int64; cdecl; external name '__pas_sys_tick_ns';
procedure rt_count_start; cdecl; external name '__pas_alloc_count_start';
procedure rt_count_stop(out_: pointer); cdecl; external name '__pas_alloc_count_stop';

var
  failed: longint;
  filter: string;
  listOnly: boolean;
  seconds: double;
  count: longint;
  inited: boolean;

procedure Keep(v: Int64);
begin
  rt_keep(@v);
end;

procedure Keep(v: double);
begin
  rt_keep(@v);
end;

procedure Keep(v: boolean);
begin
  rt_keep(@v);
end;

procedure Keep(const v: string);
begin
  rt_keep(pointer(v));
end;

procedure Keep(v: pointer);
begin
  rt_keep(v);
end;

function Opaque(v: Int64): Int64;
begin
  rt_keep(@v);
  result := v;
end;

function Opaque(v: double): double;
begin
  rt_keep(@v);
  result := v;
end;

function Opaque(v: boolean): boolean;
begin
  rt_keep(@v);
  result := v;
end;

function Opaque(const v: string): string;
var
  s: string;
begin
  s := v;
  rt_keep(@s);
  result := s;
end;

function Opaque(v: pointer): pointer;
begin
  rt_keep(@v);
  result := v;
end;

function NanoTime: Int64;
begin
  result := rt_tick_ns;
end;

procedure badArgument(const a: string);
begin
  writeln('benchmarking: bad argument ', a);
  halt(2);
end;

procedure init;
var
  i: longint;
  a: string;
begin
  inited := true;
  seconds := 1;
  count := 10;
  for i := 1 to paramcount do
  begin
    a := paramstr(i);
    if a = '--list' then
      listOnly := true
    else if copy(a, 1, 9) = '--filter=' then
      filter := copy(a, 10, length(a))
    else if copy(a, 1, 7) = '--time=' then
    begin
      if not TryStrToFloat(copy(a, 8, length(a)), seconds) or
         not ((seconds > 0) and (seconds <= 3600)) then
        badArgument(a);
    end
    else if copy(a, 1, 8) = '--count=' then
    begin
      if not TryStrToInt(copy(a, 9, length(a)), count) or
         (count < 1) or (count > MaxCount) then
        badArgument(a);
    end;
  end;
end;

{ The time of n calls. The procedure is read back from memory the compiler
  must take as changed, so the calls stay calls. }
function batch(proc: TBenchProc; n: Int64): Int64;
var
  box: record
    p: TBenchProc;
  end;
  i, start: Int64;
begin
  box.p := proc;
  rt_keep(@box);
  start := NanoTime;
  i := 0;
  while i < n do
  begin
    box.p();
    i := i + 1;
  end;
  result := NanoTime - start;
end;

procedure sort(var a: array of double);
var
  i, j: longint;
  v: double;
begin
  for i := 1 to high(a) do
  begin
    v := a[i];
    j := i - 1;
    while (j >= 0) and (a[j] > v) do
    begin
      a[j + 1] := a[j];
      j := j - 1;
    end;
    a[j + 1] := v;
  end;
end;

{ Of a sorted array. }
function median(const a: array of double): double;
var
  n: longint;
begin
  n := length(a);
  result := (a[(n - 1) div 2] + a[n div 2]) / 2;
end;

function num(v: double): string;
begin
  result := Format('%.3f', [v]);
end;

procedure measure(const name: string; proc: TBenchProc);
var
  n, t, perSample, enough, calls: Int64;
  counted: array[0..1] of Int64;
  samples, sorted, off: array of double;
  i: longint;
  med, mad: double;
  all: string;
begin
  perSample := trunc(seconds * 1e9 / count);
  enough := CalibrateNs;
  if perSample < enough then
    enough := perSample;
  n := 1;
  t := batch(proc, n);
  while (t < enough) and (n < 1000000000) do
  begin
    n := n * 2;
    t := batch(proc, n);
  end;
  if t < 1 then
    t := 1;
  n := trunc(n * (perSample / t));
  if n < 1 then
    n := 1;

  setlength(samples, count);
  setlength(sorted, count);
  setlength(off, count);
  all := '';
  for i := 0 to count - 1 do
  begin
    samples[i] := batch(proc, n) / n;
    sorted[i] := samples[i];
    if i > 0 then
      all := all + ',';
    all := all + num(samples[i]);
  end;
  sort(sorted);
  med := median(sorted);
  for i := 0 to count - 1 do
    off[i] := abs(samples[i] - med);
  sort(off);
  mad := 0;
  if med > 0 then
    mad := median(off) / med * 100;
  calls := n;
  if calls > 100 then
    calls := 100;
  rt_count_start;
  batch(proc, calls);
  rt_count_stop(@counted);
  writeln('p3bench: ok ', name, ' ns=', num(med), ' mad=', num(mad),
          ' iters=', n, ' allocs=', num(counted[0] / calls),
          ' bytes=', num(counted[1] / calls), ' samples=', all);
end;

procedure RunBench(const name: string; proc: TBenchProc);
begin
  if not inited then
    init;
  if (filter <> '') and (pos(filter, name) = 0) then
    exit;
  if listOnly then
  begin
    writeln('p3bench: bench ', name);
    exit;
  end;
  try
    measure(name, proc);
  except
    on e: Exception do
    begin
      failed := failed + 1;
      writeln('p3bench: fail ', name, ': ', e.Message);
    end;
  end;
  flush(output);
end;

function Finish: longint;
begin
  if failed > 0 then
    result := 1
  else
    result := 0;
end;

end.
