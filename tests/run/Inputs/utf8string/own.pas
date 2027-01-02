program own(output);
const
  CP_UTF8 = 9;
type
  UTF8String = integer;
  RawByteString = char;
var
  U: UTF8String;
  R: RawByteString;
  CP_ACP: integer;
begin
  U := CP_UTF8;
  R := 'r';
  CP_ACP := U + 1;
  writeln(U : 1, ' ', R, ' ', CP_ACP : 1)
end.
