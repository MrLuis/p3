program vec;
{$modeswitch advancedrecords}
type
  IShape = interface
    procedure Draw;
  end;

  TVec = record
    X: integer;
    class operator +(A, B: TVec): TVec;
    procedure Show; inline;
  end;

var
  V: TVec;
begin
  V.X := 1;
  V.Show;
end.
