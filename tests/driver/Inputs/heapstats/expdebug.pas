{$heapstats debug}
program expdebug;
uses sysutils;
type TNode = class(TObject) x: longint; end;
var a, b: pointer; n: TNode; mode: string;
begin
  mode := ParamStr(1);
  n := TNode.Create;
  unsafe
    GetMem(a, 100);
    GetMem(b, 300);
  end;
  if mode = 'all' then
    writeln(RegisterExpectedMemoryLeak(a), ' ', RegisterExpectedMemoryLeak(b), ' ',
            RegisterExpectedMemoryLeak(Pointer(n)))
  else if mode = 'some' then
    writeln(RegisterExpectedMemoryLeak(a))
  else if mode = 'freed' then begin
    writeln(RegisterExpectedMemoryLeak(a));
    unsafe FreeMem(a); end;
  end else if mode = 'unreg' then begin
    writeln(RegisterExpectedMemoryLeak(a), ' ', UnregisterExpectedMemoryLeak(a), ' ',
            UnregisterExpectedMemoryLeak(a));
  end else if mode = 'realloc' then begin
    writeln(RegisterExpectedMemoryLeak(a));
    unsafe ReallocMem(a, 20000); end;
    unsafe ReallocMem(b, 40000); end;
  end else if mode = 'bad' then
    writeln(RegisterExpectedMemoryLeak(nil), ' ', UnregisterExpectedMemoryLeak(nil), ' ',
            UnregisterExpectedMemoryLeak(a));
  if mode = 'bad' then
    writeln(RegisterExpectedMemoryLeak(@mode), ' ', RegisterExpectedMemoryLeak(Pointer(PChar(a) + 4)));
  writeln('done');
end.
