unit c;
interface
function Nine(x: integer): integer;
implementation
uses a;
function Nine(x: integer): integer;
begin
  Nine := Twice(x) * 4 + 1;
end;
end.
