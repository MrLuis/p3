program errors;
{$H+}
var Page: integer;
type
  T1252 = type AnsiString(1252);
  TBig = type AnsiString(65536);
  TNegative = type AnsiString(-1);
  TText = type string('x');
  TNotConst = type AnsiString(Page);
  TGood = type AnsiString(CP_UTF8);
  TTakesAnsi = procedure(const S: AnsiString);
var
  A: AnsiString;
  U: UTF8String;
  R: RawByteString;
  Q: TTakesAnsi;
  LA: array of AnsiString;
  LU: array of UTF8String;

procedure VarAnsi(var S: AnsiString); begin end;
procedure VarRaw(var S: RawByteString); begin end;
procedure TakesUTF8(const S: UTF8String); begin end;

procedure Two(const S: AnsiString); overload; begin end;
procedure Two(const S: UTF8String); overload; begin end;
procedure Two(const S: TGood); overload; begin end;

begin
  VarAnsi(U);
  VarAnsi(R);
  VarRaw(A);
  VarRaw(U);
  Two('literal');
  Two(R);
  Q := @TakesUTF8;
  LA := LU;
  U := 1;
  A := U * 2;
end.
