unit geometry;

interface

type
  TColor = (cRed, cGreen, cBlue);
  TShape = class
    Color: TColor;
    function Area: double; virtual;
  end;

const
  Unit_ = 1.0;

var
  Shapes, Spare: longint;

function Square(X: double): double;

implementation

function TShape.Area: double;
begin
  Result := 0;
end;

function Square(X: double): double;
begin
  Result := X * X;
end;

end.
