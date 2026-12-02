{ Value-semantic records (SH6): readonly records and the with copy expression.
  A readonly record's fields are set at construction (an initializer, a
  constructor) and by with, which gives a changed copy; a with copy is a new
  value (the old one is read first, nothing aliases).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/records-with.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/records-with.expected
  RUN: %p3 --mode=objfpc -g %s -o %t.g
  RUN: %t.g | diff - %S/records-with.expected
}
program recordsWith;

{$modeswitch advancedrecords}

type
  TPoint = record readonly
    X, Y: Integer;
  end;
  TPerson = record readonly
    Name: string;
    Age: Integer;
  end;
  TVec = record readonly
    X, Y: Integer;
    constructor Create(ax, ay: Integer);
    function Len2: Integer;
    function Moved(dx: Integer): TVec;
  end;
  TBox = record { not readonly: with works on any record }
    W, H: Integer;
  end;

const
  Origin: TPoint = (X: 0; Y: 0);
  Nobody: TPerson = (Name: ''; Age: 0);

var
  p1, p2, p3: TPoint;
  who, older: TPerson;
  v: TVec;
  b: TBox;
  pts: array[1..3] of TPoint;
  i: Integer;

constructor TVec.Create(ax, ay: Integer);
begin
  X := ax;
  Y := ay;
end;

function TVec.Len2: Integer;
begin
  Result := X * X + Y * Y;
end;

function TVec.Moved(dx: Integer): TVec;
begin
  Result := Self with (X: X + dx);
end;

function Shift(const p: TPoint): TPoint;
begin
  Result := p with (X: p.X + 1);
end;

procedure Show(p: TPoint);
begin
  WriteLn('(', p.X, ',', p.Y, ')');
end;

begin
  p1 := Origin with (X: 3);
  WriteLn(p1.X, ' ', p1.Y);
  p2 := p1 with (Y: 4);
  WriteLn(p1.X, ' ', p1.Y, ' ', p2.X, ' ', p2.Y);
  p3 := p2 with (X: p1.X + 10; Y: p2.Y * 2);
  WriteLn(p3.X, ' ', p3.Y);
  p3 := p3 with (X: 1) with (Y: 2);
  WriteLn(p3.X, ' ', p3.Y);
  { the values see the old p2: the fields swap }
  p2 := p2 with (X: p2.Y, Y: p2.X);
  WriteLn(p2.X, ' ', p2.Y);

  { managed fields }
  who := Nobody with (Name: 'Ann'; Age: 30);
  older := who with (Age: who.Age + 1);
  WriteLn(who.Name, ' ', who.Age, ' ', older.Name, ' ', older.Age);
  older := older with (Name: older.Name + '!');
  WriteLn(who.Name, ' ', older.Name);

  { constructor, and a method that copies Self }
  v := TVec.Create(3, 4);
  WriteLn(v.Len2);
  v := v.Moved(2);
  WriteLn(v.X, ' ', v.Y);

  { any record, and selecting from a copy }
  b.W := 1;
  b.H := 2;
  WriteLn((b with (H: 9)).H, ' ', b.H);

  { array elements, arguments, results }
  for i := 1 to 3 do
    pts[i] := Origin with (X: i; Y: i * i);
  WriteLn(pts[2].X, ' ', pts[3].Y);
  pts[2] := pts[2] with (Y: 0);
  WriteLn(pts[2].Y);
  Show(p1 with (X: 7));
  Show(Shift(p2));
end.
