program records;
type
  TC = class end;
  TPair = record
    A: TC owned;
    N: Integer owned;
  end;
  TOuter = record
    P: TPair;
    Kids: array[1..2] of TC owned;
  end;
  TPlain = record
    X: Integer;
  end;
  TList = array of TOuter;

function Make: TPair;
begin
end;

procedure ByValue(P: TPair);
begin
end;

procedure ByVar(var P: TPair);
begin
  P.A.Free;
end;

procedure ByConst(const P: TPair);
begin
end;

var
  P, Q: TPair;
  O: TOuter;

procedure Use;
var
  C: TC owned;
begin
  Q := P;
  O.P := P;
  C := P.A;
  C := move P.A;
  C := move O.P.A;
  C := move O.Kids[1];
  P.A.Free;
  O.Kids := O.Kids;
end;

begin
  Use;
end.
