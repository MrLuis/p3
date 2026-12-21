// The bug: Inc reads the variable before the call changes it
program callincbug;
var G: Integer;
function Ten: Integer;
  modifies G;
  ensures (G = 10) and (Result = 1);
begin
  G := 10;
  Ten := 1;
end;
procedure CallInc;
  requires G = 0;
  ensures G = 11;
begin
  Inc(G, Ten);
end;
begin
end.
