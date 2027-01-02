program tp;
type
  TText = type AnsiString(CP_UTF8);
var
  U: UTF8String;
  R: RawByteString;
  S: string;
procedure Grow(var X: TText);
begin
  X := X + '!';
end;
begin
  S := 'tp';
  U := S;
  Grow(U);
  R := U;
  WriteLn(R, ' ', Length(R));
end.
