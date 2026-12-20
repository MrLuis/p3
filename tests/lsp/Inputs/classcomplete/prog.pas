program prog;
type
  TBase = class
    procedure Run; virtual; abstract;
  end;

  TFoo = class(TBase)
  private
    FX: integer;
  public
    procedure Bar(A: integer; const S: string);
    function Baz: integer; virtual;
    procedure Run; override;
    constructor Create;
    class function Make(X: integer = 3; Y: string = 'a;b'): TFoo; static;
    procedure Over(A: integer); overload;
    procedure Over(S: string); overload;
    property X: integer read FX;
  end;

procedure TFoo.Bar(A: integer; const S: string);
var
  R: record P, Q: integer end;
  procedure Inner;
  begin
    case A of
      1: writeln(S);
    end;
  end;
begin
  R.P := 1;
  writeln(R.P);
  Inner;
end;

procedure TFoo.Over(S: string);
begin
end;

procedure TFoo.Extra(var Q: integer);
begin
  Q := 1;
end;

var
  F: TFoo;
begin
  F := TFoo.Make;
  F.Free;
end.
