{$mode objfpc}{$H+}
program ptrcache;
{$pointermath checked}
{ Checked pointer operations remember, for each thread, the blocks they found
  (see alloc_find in runtime/io.c). What a free, a shrink or another thread's
  free does must not be hidden by it: the access that was fine is now an error. }
uses sysutils, threading;
type PInts = ^longint;
var p, keep: PInts; k: longint; s: int64;

function FreeIt: async int64;
begin
  unsafe FreeMem(p); end;
  p := nil;
  Result := 0;
end;

function Fill: async int64;
var i: longint;
begin
  for i := 0 to 15 do p[i] := i;
  Result := 0;
end;

begin
  unsafe GetMem(p, 64); end;
  for k := 0 to 15 do p[k] := k;       { found, remembered }
  for k := 0 to 15 do s := s + p[k];   { served from memory }
  writeln('sum ', s);
  if ParamStr(1) = 'free' then begin
    unsafe FreeMem(p); end;            { p is dangling: the address is not a block }
    writeln('freed');
    writeln(p[1]);
  end else if ParamStr(1) = 'shrink' then begin
    unsafe ReallocMem(p, 8); end;
    writeln('shrunk');
    writeln(p[1]);
    writeln(p[10]);
  end else if ParamStr(1) = 'thread' then begin
    keep := p;
    Wait(Pool.Run(Fill));              { another thread finds and remembers it too }
    s := Wait(Pool.Run(FreeIt));
    writeln('freed by another thread');
    p := keep;
    writeln(p[1]);
  end else begin
    unsafe ReallocMem(p, 128); end;    { grown: more of it is reachable }
    p[31] := 1;
    writeln('grown ', p[31]);
    unsafe FreeMem(p); end;
  end;
end.
