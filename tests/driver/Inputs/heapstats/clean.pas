{$heapstats report}
program clean;
uses sysutils;
type TNode = class(TObject) x: longint; end;
var p: pointer; n: TNode;
begin
  n := TNode.Create;
  unsafe
    GetMem(p, 500);
    FreeMem(p);
  end;
  n.Free;
  writeln('done');
end.
