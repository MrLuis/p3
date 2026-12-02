program readonlyerrors;

{$modeswitch advancedrecords}

type
  TPoint = record readonly
    X, Y: Integer;
  end;
  TNamed = record readonly
    Tags: array of string;
  end;
  TOuter = record
    P: TPoint;
    N: Integer;
  end;
  TPlain = record
    A: Integer;
  end;
  TVec = record readonly
    X: Integer;
    procedure Bump;
    constructor Create(ax: Integer);
  end;

procedure Touch(var n: Integer);
begin
  n := 0;
end;

procedure TVec.Bump;
begin
  X := X + 1;
end;

constructor TVec.Create(ax: Integer);
begin
  X := ax;
end;

var
  p: TPoint;
  o: TOuter;
  pa: array[1..2] of TPoint;
  pl: TPlain;
  i: Integer;
  pp: ^TPoint;
  nm: TNamed;

begin
  p.X := 1;
  Inc(p.Y);
  Touch(p.X);
  with p do
    X := 2;
  o.P.X := 3;
  o.N := 4;
  o.P := p;
  pa[1].Y := 5;
  pa[1] := pa[1] with (Y: 5);
  p := p with (Z: 1);
  p := p with (X: 1; X: 2);
  p := p with (X: 'ab');
  i := i with (X: 1);
  pl := pl with (A: 1);
  pp^.X := 1;
  SetLength(nm.Tags, 0);
end.
