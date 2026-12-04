program Errors;
var
  s: single;
  d: double;
procedure Bump(var x: single);
begin
  x := x + 1;
end;
procedure Fill(out x: single);
begin
  x := 0;
end;
begin
  Bump(d);
  Fill(d);
  s := 'a';
  writeln(s, d);
end.
