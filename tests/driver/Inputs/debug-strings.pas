program debugstrings;
type
  TMat = array of array of double;
var
  s: ansistring;
  a: array of integer;
  m: TMat;
begin
  s := 'x';
  setlength(a, 2);
  setlength(m, 1);
  writeln(s, length(a), length(m));
end.
