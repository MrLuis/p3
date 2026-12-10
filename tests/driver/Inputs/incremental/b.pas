unit b;
interface
uses a;
function Four(x: integer): integer;
implementation
function Four(x: integer): integer;
begin
  Four := Twice(Twice(x));
end;
end.
