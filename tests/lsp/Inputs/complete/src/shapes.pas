unit shapes;
interface

type
  TColor = (Red, Green, Blue);

  /// A point on the plane.
  TPoint = record
    X, Y: integer;
  end;
  PPoint = ^TPoint;

  // The base of all shapes.
  TShape = class
  private
    FName: string;
  public
    constructor Create(const AName: string);
    function Area: double; virtual;
    property Name: string read FName;
  end;

{ Adds two numbers. }
function Add(a, b: integer): integer;

implementation

constructor TShape.Create(const AName: string);
begin
  FName := AName;
end;

function TShape.Area: double;
begin
  Result := 0;
end;

function Add(a, b: integer): integer;
begin
  Result := a + b;
end;

end.
