unit finres;
{ A record with a Finalize operator, and global variables of it: finalized
  when the program ends, after the program's own. }
{$modeswitch advancedrecords}
interface
type
  TRes = record
    id: integer;
    name: string;
    constructor Create(i: integer);
    class operator Finalize(var r: TRes);
  end;
  generic TGuard<T> = record
    value: T;
    class operator Finalize(var g: specialize TGuard<T>);
  end;
function Make(i: integer): TRes;
var UnitRes: TRes;
implementation
var Hidden: array[0..1] of TRes;
constructor TRes.Create(i: integer);
begin
  id := i;
  name := 'ctor';
end;
class operator TRes.Finalize(var r: TRes);
begin
  writeln('  fin ', r.id, ' ', r.name);
end;
class operator TGuard.Finalize(var g: specialize TGuard<T>);
begin
  writeln('  guard ', g.value);
end;
function Make(i: integer): TRes;
begin
  Result.id := i;
  Result.name := 'made';
end;
initialization
  UnitRes.id := 500;
  Hidden[0].id := 501;
  Hidden[1].id := 502;
end.
