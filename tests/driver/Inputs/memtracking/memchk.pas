unit memchk;
{$H+}
interface
type PInt = ^Integer;
procedure Check(const what: string; p: PInt);
implementation
{$pointermath checked}
procedure Check(const what: string; p: PInt);
var q: PInt;
begin
  q := p + 2;
  WriteLn(what, ': recorded');
end;
end.
