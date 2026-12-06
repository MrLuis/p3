program app;

{ a comment
  over two lines }

{$region types}
type
  TPoint = record
    X, Y: integer;
  end;

  TShape = class
  private
    FName: string;
  public
    procedure Draw; virtual;
    class function Make: TShape;
  end;

  TShapeClass = class of TShape;
{$endregion}

{$ifdef DEBUG}
const Debug = true;
{$endif}

procedure TShape.Draw;
begin
  writeln('begin end');
end;

class function TShape.Make: TShape;
begin
  Result := TShape.Create;
end;

var
  i: integer;
begin
  repeat
    i := i + 1;
  until i > 3;
  case i of
    1: writeln('one');
    2: begin
         writeln('two');
         writeln('more');
       end;
  end;
  try
    i := 0;
  finally
    i := 1;
  end;
end.
