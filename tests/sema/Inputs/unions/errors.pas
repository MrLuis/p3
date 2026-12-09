program errors;
type
  TShape = union
    Circle(R: Double);
    Rect(W, H: Double);
    Point;
  end;
  generic TBox<T> = union
    Full(V: T);
    Empty;
  end;
var
  S: TShape;
  N: integer;
begin
  S := Circle(1.0, 2.0);
  S := Rect(1);
  S := Point(3);
  N := case S of
    Circle(r): 1;
    Rect(w, h): 2;
  end;
  case S of
    Circle(r): N := 1;
  end;
  case S of
    Square(x): N := 1;
    Circle(a, b): N := 2;
    Circle(r), Rect(w, h): N := 3;
    else N := 0;
  end;
  case S of
    Circle(r) when N: N := 1;
    else N := 0;
  end;
  N := case S of Circle(_) when N > 0: 1; Rect: 2; Point: 3 end;
  writeln(Full(3));
  S := Full(1);
end.
