unit ushapes;

interface

type
  INamed = interface ['{7B1C0001-0000-0000-0000-000000000001}']
    function Name: string;
  end;

  IDrawable = interface(INamed) ['{7B1C0001-0000-0000-0000-000000000002}']
    procedure Draw(Scale: double; const Caption: string = '');
  end;

  TShape = class
  protected
    procedure Changed(Kind: longint); virtual;
  public
    function Area: double; virtual; abstract;
    function Perimeter: double; virtual; abstract;
    function Describe(Width, Digits: longint): string; virtual;
    procedure Reset;
  end;

implementation

procedure TShape.Changed(Kind: longint);
begin
end;

function TShape.Describe(Width, Digits: longint): string;
begin
  Describe := '';
end;

procedure TShape.Reset;
begin
end;

end.
