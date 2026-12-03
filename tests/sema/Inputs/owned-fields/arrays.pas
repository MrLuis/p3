program arrays;
type
  TC = class end;
  TArr = array[1..2] of TC;
  TP = class
    D: array of TC owned;
    S: array[1..2] of Integer owned;
    DD: array of array of TC owned;
    DI: array of Integer owned;
    SD: array[1..2] of array of TC owned;
    A: TArr owned;
    G: array[1..2, 1..2] of TC owned;
    procedure M(var C: TC);
    procedure N(var C: array of TC);
    procedure Bad;
  end;

procedure TP.M(var C: TC);
begin
end;

procedure TP.N(var C: array of TC);
begin
end;

procedure TP.Bad;
var
  L: TC owned;
  Q: TC;
  Pt: Pointer;
  Copy: TArr;
begin
  D[0].Free;
  SetLength(D, 3);
  D := nil;
  N(D);
  Pt := @D;
  A[1].Free;
  M(A[2]);
  Pt := @A[1];
  Pt := @A;
  L := A[1];
  A[2] := A[1];
  Q := A[1];
  L := move A[1];
  A[2] := move G[1, 2];
  Q := move A[2];
  Copy := A;
  A := Copy;
  G[1] := G[2];
end;

begin
end.
