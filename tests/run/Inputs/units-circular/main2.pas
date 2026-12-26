program main2;
uses ub, ua;
var
  A: TA;
begin
  A := TB.Create;
  A.V := 5;
  writeln(A.Both, ' ', FB(4));
  A.Free;
end.
