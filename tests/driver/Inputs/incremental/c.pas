unit c;
interface
function Nine(x: integer): integer;
implementation
uses a, d;
function Nine(x: integer): integer;
begin
  Nine := Twice(x) * 4 + One;
end;
end.
