program opnames;
{$modeswitch advancedrecords}
uses amounts;
type
  { the heading may have the one name and the body the other }
  TMixed = record
    V: longint;
    class operator Add(const A, B: TMixed): TMixed;
    class operator -(const A, B: TMixed): TMixed;
  end;
class operator TMixed.+(const A, B: TMixed): TMixed;
begin
  Result.V := A.V + B.V;
end;
class operator TMixed.Subtract(const A, B: TMixed): TMixed;
begin
  Result.V := A.V - B.V;
end;
var
  A, B: TAmount;
  F, T: TFlag;
  M: TMixed;
  N: longint;
begin
  A := 17;
  B := 5;
  N := A;
  writeln(N, ' ', string(A));
  writeln((A + B).V, ' ', (A - B).V, ' ', (A * B).V, ' ', (A / B):0:2, ' ',
          (A div B).V, ' ', (A mod B).V);
  writeln((-A).V, ' ', (+(-A)).V, ' ', (not A).V);
  writeln(A = B, ' ', A <> B, ' ', A < B, ' ', A > B, ' ', A <= B, ' ', A >= B);
  writeln((A and B).V, ' ', (A or B).V, ' ', (A xor B).V, ' ', (A shl 2).V, ' ',
          (A shr 1).V);
  T.B := true;
  F.B := false;
  writeln((T and F).B, ' ', (T or F).B, ' ', (T xor T).B);
  M.V := 3;
  writeln((M + M).V, ' ', (M - M).V);
end.
