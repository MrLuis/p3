program prog;

type
  TPoint = record
    x, y: longint;
  end;
  PPoint = ^TPoint;
  TShape = class
    origin: TPoint;
    name: string;
    procedure Show;
  end;

var
  pts: array[1..3] of TPoint;
  i, x: longint;
  p: PPoint;
  s: TShape;

procedure TShape.Show;
begin
  with origin do
    writeln(name, x, y);
end;

function Make: TShape;
begin
  Make := TShape.Create;
end;

begin
  x := 7;
  i := 2;
  with pts[i] do
  begin
    x := 1;
    y := x + 1
  end;
  p := @pts[3];
  with p^ do y := 5;
  s := TShape.Create;
  with s, origin do
  begin
    name := 'a';
    x := 2;
    Show;
  end;
  with Make do
    writeln(name);
  with pts[i] do
  begin
    i := 1;
    x := 3;
  end;
  writeln(x, pts[2].x, pts[2].y, pts[3].y);
end.
