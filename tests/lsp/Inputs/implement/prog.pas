program prog;

uses ushapes;

type
  TCircle = class(TShape)
  private
    R: double;
  public
    function Area: double; override;
  end;

  TLabel = class(TInterfacedObject, IDrawable)
    Text: string;
  end;

function TCircle.Area: double;
begin
  Area := 3.14 * R * R;
end;

var
  c: TCircle;
begin
  c := TCircle.Create;
  c.Free;
end.
