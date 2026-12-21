{ Range ends at its last value even when that is High(Integer) or
  Low(Integer): it used to raise EIntOverflow stepping past it.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/seqrange-maxint.expected
}
program seqrangemaxint;
uses sequences;
var
  I, N: Integer;
begin
  for I in Range(High(Integer) - 2, High(Integer)) do
    writeln(I);
  for I in Range(Low(Integer), Low(Integer)) do
    writeln(I);
  N := 0;
  for I in Range(5, 4) do
    Inc(N);
  for I in Range(High(Integer), Low(Integer)) do
    Inc(N);
  writeln(N);
  for I in Range(-1, 1) do
    writeln(I);
end.
