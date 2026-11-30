{ Found by utils/selfhost-fuzz.py; frontend.test checks that both compilers
  say the same of an async routine and an iterator named without the
  arguments they need, and of a procedure used as a value. }
program barenames;
procedure Later(n: integer): async;
begin
end;
function Items(n: integer): iterator integer;
begin
  yield n;
end;
procedure Plain(n: integer);
begin
end;
var
  x: integer;
begin
  writeln(Later);
  writeln(Items);
  x := Plain;
end.
