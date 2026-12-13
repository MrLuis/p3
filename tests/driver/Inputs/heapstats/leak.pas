{$heapstats report}
program leak;
uses sysutils;
type TNode = class(TObject) x: longint; end;
var p: pointer; n: TNode;
begin
  n := TNode.Create;
  n.Free;
  unsafe
    GetMem(p, 500);
  end;
  writeln('done');
end.
