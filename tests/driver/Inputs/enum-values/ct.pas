{ Compiletime constants of enumerations with numbers: by name (the first with
  its number), or as a cast if the number is no value's. }
program ct;
type
  TK = (kA = -5, kB = 7, kC, kD = 7);
{$scopedenums on}
  TS = (One = 1, Four = 4);
{$scopedenums off}
  TR = record
    K, L: TK;
    S: TS;
    N: longint;
  end;
  TArr = array[0..2] of TK;
function Make: TR; compiletime;
begin
  Result.K := kC;
  Result.L := kD;
  Result.S := TS.Four;
  Result.N := 3;
end;
function Arr: TArr; compiletime;
begin
  Result[0] := kA;
  Result[1] := kC;
  Result[2] := TK(3);
end;
const
  R = Make;
  A = Arr;
begin
  writeln(R.K, ' ', R.L, ' ', Ord(R.L), ' ', R.S, ' ', R.N);
  writeln(A[0], ' ', A[1], ' ', Ord(A[2]));
end.
