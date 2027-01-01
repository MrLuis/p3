program variantkind;
type
  TShape = union
    Circle(R: Double);
    Point;
  end;
var
  X: Circle;
begin
  Circle := 1;
  Point := 2;
  Circle;
  Circle.Draw;
end.
