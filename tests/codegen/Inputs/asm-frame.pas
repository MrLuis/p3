program asmframe;
type
  TV = vector[8] of Single;
var
  G: TV;
function F(N: Integer): Integer;
var
  V: TV;
  X, I: Integer;
begin
  X := N;
  for I := 1 to 8 do V[I] := I;
  G := V + V;
  asm
    pushf
    movl $5, X
    popf
  end [];
  F := X + Trunc(V[3]);
end;
begin
  writeln(F(10));
end.
