unit points;

{$I proj.inc}

interface

type
  TPoint = record
  private
    FX: longint;
  public
    const Scale = 10;
    constructor Create(x: longint);
    function Scaled: longint;
    class operator Add(const a, b: TPoint): TPoint;
    property X: longint read FX write FX;
  end;

  TIntHelper = record helper for longint
    function Twice: longint;
  end;

var
  Title: string;

implementation

constructor TPoint.Create(x: longint);
begin
  FX := x;
end;

function TPoint.Scaled: longint;
begin
  Result := FX * Scale;
end;

class operator TPoint.Add(const a, b: TPoint): TPoint;
begin
  Result.FX := a.FX + b.FX;
end;

function TIntHelper.Twice: longint;
begin
  Result := Self * 2;
end;

end.
