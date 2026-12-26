unit state;
{ a threadvar of an interface, one of an implementation }
interface
type
  TPoint = record
    X, Y: integer;
  end;
threadvar
  Depth, Other: integer;
  Name: ansistring;
var
  Total: integer;
threadvar
  Where: TPoint;
function Next: integer;
implementation
threadvar
  Count: integer;
  Squares: array[1..4] of integer;
function Next: integer;
begin
  Count := Count + 1;
  Squares[Count] := Count * Count;
  Result := Squares[Count];
end;
end.
