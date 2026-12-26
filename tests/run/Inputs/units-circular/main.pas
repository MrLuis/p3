program main;
uses ua;
var
  A: TA;
begin
  A := TA.Create;
  A.V := 5;
  writeln(A.Both, ' ', FA(4));
  A.Free;
end.
