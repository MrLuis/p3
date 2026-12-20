unit sizebench;
{$H+}
interface
uses benchmarking;
procedure Sum(n: Integer);
implementation
[Bench(10, 1000)]
procedure Sum(n: Integer);
var
  i, s: Integer;
begin
  s := 0;
  for i := 1 to n do
    s := s + Opaque(Int64(i));
  Keep(s);
end;
end.
