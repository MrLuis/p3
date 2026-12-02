program withsyntax;

type
  TPoint = record readonly
    X, Y: Integer;
  end;

var
  p: TPoint;

begin
  p := p with ();
  p := p with (X);
end.
