{$heapstats debug}
program freedintf;
uses sysutils;
type
  IGreeter = interface
    function Greet: string;
  end;
  TGreeter = class(TInterfacedObject, IGreeter)
    function Greet: string;
  end;
function TGreeter.Greet: string; begin Greet := 'hello'; end;
var o: TGreeter; i, j: IGreeter;
begin
  o := TGreeter.Create;
  i := o;
  writeln(i.Greet);
  o.Free;
  writeln('freed behind the interface');
  j := i;
  writeln('not reached');
end.
