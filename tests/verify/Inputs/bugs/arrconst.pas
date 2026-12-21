// The bug: a is g, which changes under it
program arrconst;
type TArr = array[1..2] of Integer;
var g: TArr;

procedure ArrConst(const a: TArr);
  modifies g;
  ensures a[1] = old(a[1]);
begin
  g[1] := g[2];
end;

procedure ArrConstCall;
  modifies g;
begin
  ArrConst(g);
end;

begin
end.
