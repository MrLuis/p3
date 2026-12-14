{$heapstats debug}
program freedcall;
uses sysutils;
type
  TBase = class(TObject)
    function Name: string; virtual;
  end;
  TDerived = class(TBase)
    function Name: string; override;
  end;
function TBase.Name: string; begin Name := 'base'; end;
function TDerived.Name: string; begin Name := 'derived'; end;
var o: TBase;
begin
  o := TDerived.Create;
  writeln(o.Name);
  o.Free;
  writeln(o is TBase, ' ', o is TDerived);
  writeln(o.Name);
  writeln('not reached');
end.
