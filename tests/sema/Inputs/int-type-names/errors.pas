program errors;
const
  A: Int8 = 200;
  B: UInt8 = -1;
  C: Int16 = 40000;
  D: UInt16 = 65536;
  E: Int32 = 2147483648;
  F: UInt32 = -1;
type
  TWide = array[UInt32] of Char;
var
  I: Int8;
  J: Int64;

procedure R(X: LongInt); overload;
begin
end;

procedure R(X: Int32); overload;
begin
end;

procedure Q(var X: Int32);
begin
end;

begin
  I := 'x';
  Q(I);
  Q(J);
  case I of
    128: ;
  end;
  J := Int23(I);
end.
