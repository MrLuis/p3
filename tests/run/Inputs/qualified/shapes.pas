unit shapes;
{$H+}
interface
const
  Sides = 4;
type
  TBox = record
    W, H: longint;
  end;
var
  Count: longint;
function Area(const b: TBox): longint;
procedure Bump;
function Twice(n: longint): longint;
implementation
function Area(const b: TBox): longint;
begin
  Area := b.W * b.H;
end;
procedure Bump;
begin
  Count := shapes.Count + 1; { the unit's own name qualifies too }
end;
function Twice(n: longint): longint;
begin
  Twice := n * 2;
end;
end.
