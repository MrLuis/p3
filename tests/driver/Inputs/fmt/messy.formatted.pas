{$mode objfpc}{$H+}
unit messy;

interface

uses SysUtils,
  Classes;

type
  TShape = class(TObject)
  private
    FSides: Integer;
  public
    procedure Draw(const Color: string; var Count: Integer);
    class operator :=(const S: string): TShape;
    property Sides: Integer read FSides write FSides;
  end;
  TPoint = record
    case Kind: Integer of
      0: (X, Y: Double);
      1: (Angle: Double);
  end;
  TList<T> = class
  end;
  TBox = TList<TList<Integer>>;
  TProc = procedure(X: Integer) of object;

function Area(Sides: Integer): Integer; overload;
procedure Report; cdecl;
  external 'libreport';

implementation

const Pi = 3.14;
  Big = 1.5e+10;
var a, b: Integer;  // two counters
  s: string;

procedure TShape.Draw(const Color: string; var Count: Integer);
var i: Integer;
  procedure Helper;
  begin
    inc(Count)
  end;
begin
{$IFDEF DEBUG}
  writeln('debug');
{$ENDIF}
  for i := 1 to 10 do
    if i mod 2 = 0 then
      Helper
    else
    if i > 5 then
    begin
      writeln(i:3, ' ', Pi:0:2); Count := -Count + 1
    end;

  case Count of
    0, 1:
      Helper;
    2: begin Helper; Helper end;
  else
    Helper
  end;
  repeat
    dec(Count)
  until Count <= 0;
  try
    a := b * (a + b) - (-1);
    if (a < b) and (b > a) then writeln('lt');
    s := 'it''s'#13#10'ok';
  finally
    Count := 0;
  end;
  unsafe
  a := PInteger(@b)^;
  end;
  asm
   mov  eax,   1
   ret
  end;
end;

(* a block
     comment *)
function Area(Sides: Integer): Integer;
begin
  Result := Sides * Sides
end;

procedure Report;
begin
end;
end.
