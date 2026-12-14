{$heapstats debug}
program fine;
uses sysutils, classes;
type TNode = class(TObject) x: longint; end;
var p: pointer; c: PChar; i: longint; n: TNode; L: TStringList; st: TFPCHeapStatus;
begin
  unsafe
    GetMem(p, 10);
    c := PChar(p);
    for i := 0 to 9 do c[i] := chr(65 + i);
    ReallocMem(p, 1000);
    c := PChar(p);
    for i := 0 to 9 do write(c[i]);
    writeln(' ', c[10] = #0, ' ', MemSize(p));
    ReallocMem(p, 5);
    c := PChar(p);
    writeln(c[0], c[4]);
    ReallocMem(p, 0);
    writeln(p = nil);
  end;
  n := TNode.Create; n.Free;
  L := TStringList.Create;
  for i := 1 to 500 do L.Add(IntToStr(i));
  writeln(L.Count, ' ', L[499]);
  L.Free;
  st := GetFPCHeapStatus;
  writeln(st.CurrHeapUsed);
end.
