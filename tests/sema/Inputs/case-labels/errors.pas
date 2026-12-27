program errors;
type
  TShape = union
    Circle(R: longint);
    Point;
  end;
var
  S: TShape;
  N, V: longint;
  C: char;
function F: longint; begin F := 1; end;
begin
  case N of
    Ord('x'): ;
    F(): ;
    V + 1: ;
    120: ;
    Chr(65): ;
    Circle(V): ;
    (2)..(1): ;
  end;
  case C of
    Ord('x'): ;
    Chr(65)..Chr(70): ;
    'B': ;
  end;
  case S of
    Circle(1): ;
    Circle(): ;
    Ord('x'): ;
    1 + 2: ;
    Point: ;
  end;
end.
