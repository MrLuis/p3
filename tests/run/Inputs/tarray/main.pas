program main;
uses sequences, lists;
var
  A: TArray<ansistring>;
  N: specialize TArray<integer>;
begin
  A := Names;
  Add(A, 'three');
  writeln(Length(A), ' ', A[2]);
  N := [3, 1, 2];
  writeln(Length(N));
end.
