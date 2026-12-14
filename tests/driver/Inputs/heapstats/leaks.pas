{$heapstats debug}
program leaks;
uses sysutils;
type TNode = class(TObject) x: longint; end;
var a, b, c: pointer; n, m: TNode;
begin
  n := TNode.Create;
  unsafe
    GetMem(a, 100);
    GetMem(b, 200);
    GetMem(c, 300);
    FreeMem(b);
  end;
  m := TNode.Create;
  m.Free;
  writeln('done');
end.
