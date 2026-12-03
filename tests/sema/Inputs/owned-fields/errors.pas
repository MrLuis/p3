program errors;
type
  TC = class end;
  TP = class
    N: Integer owned;
    O: TC owned;
    P: TC owned;
    procedure M(var C: TC);
    procedure Bad;
  end;

procedure TP.M(var C: TC);
begin
end;

procedure TP.Bad;
var
  L: TC owned;
  Q: TC;
  Pt: Pointer;
begin
  O.Free;
  Self.O.Destroy;
  M(O);
  Pt := @O;
  L := O;
  P := O;
  Q := O;
  L := move O;
  P := move Self.O;
  Q := move Q;
end;

begin
end.
