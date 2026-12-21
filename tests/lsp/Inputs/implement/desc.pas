program desc;

uses ushapes;

type
  TDot = class(TShape)
  protected
    procedure Changed(Kind: longint); override;
  public
    function Area: double; override;
    function Perimeter: double; override;
  end;

procedure TDot.Changed(Kind: longint);
begin
end;

function TDot.Area: double;
begin
  Result := 0;
end;

function TDot.Perimeter: double;
begin
  Result := 0;
end;

begin
  TDot.Create.Free;
end.
