program main;
var
  counter: integer;
  other: integer;
begin
  counter := 1;
  other := 2;
{$ifdef NOPE}
  counter := counter + 1;
{$endif}
  writeln(counter, other);
end.
