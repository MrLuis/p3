// The bug: the callee changes a global
program callglobalbug;
var G: Integer;
procedure Reset;
begin
  G := 0;
end;
procedure CallGlobal;
  requires G = 5;
  ensures G = 5;
begin
  Reset;
end;
begin
end.
