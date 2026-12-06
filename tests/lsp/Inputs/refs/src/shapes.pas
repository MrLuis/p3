unit shapes;
interface

type
  TColor = (Red, Green, Blue);

  TShape = class
  private
    FName: string;
  public
    constructor Create(const AName: string);
    function Area: double; virtual;
    function Describe(Prefix: string): string;
    property Name: string read FName;
  end;

  TSquare = class(TShape)
  public
    Side: double;
    function Area: double; override;
  end;

function Twice(n: integer): integer;

implementation

constructor TShape.Create(const AName: string);
begin
  FName := AName;
end;

function TShape.Area: double;
begin
  Area := 0;
end;

function TShape.Describe(Prefix: string): string;
begin
  Describe := Prefix + FName;
end;

function TSquare.Area: double;
begin
  Area := Side * Side;
end;

function Twice(n: integer): integer;
begin
  Twice := n * 2;
end;

end.
