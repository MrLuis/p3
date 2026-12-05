program VectorReduceAsm;
{ Whole-vector reductions on data only known at run time: any and all lanes
  of a byte compare, the sum of bytes (psadbw where there is one), of 4
  integers and of 4 singles. }
type
  TB16 = vector[16] of Byte;
  TI4 = vector[4] of LongInt;
  TF4 = vector[4] of Single;

function AnyEq(p: pointer; c: Byte): boolean;
begin
  AnyEq := VectorAny(VectorLoad(TB16, p) = c);
end;

function AllEq(p: pointer; c: Byte): boolean;
begin
  AllEq := VectorAll(VectorLoad(TB16, p) = c);
end;

function SumB(p: pointer): int64;
begin
  SumB := VectorSum(VectorLoad(TB16, p));
end;

function SumI(p: pointer): int64;
begin
  SumI := VectorSum(VectorLoad(TI4, p));
end;

function SumF(p: pointer): Single;
begin
  SumF := VectorSum(VectorLoad(TF4, p));
end;

var
  buf: array[0..63] of Byte;
  i: longint;
begin
  for i := 0 to 63 do
    buf[i] := Byte(i * ParamCount + 1);
  writeln(AnyEq(@buf, Byte(ParamCount)), ' ', AllEq(@buf, Byte(ParamCount)), ' ',
          SumB(@buf), ' ', SumI(@buf[16]), ' ', SumF(@buf[32]));
end.
