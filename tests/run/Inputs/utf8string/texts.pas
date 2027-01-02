unit texts;

interface

type
  TText = type AnsiString(65001);
  TTexts = array of UTF8String;
  PText = ^TText;

const
  Nothing: RawByteString = '-';

function Both(const A: UTF8String; const B: RawByteString): UTF8String;
procedure Kind(const S: UTF8String); overload;
procedure Kind(const S: RawByteString); overload;
procedure Kind(const S: AnsiString); overload;
procedure Grow(var S: UTF8String; By: TText = '+');

implementation

function Both(const A: UTF8String; const B: RawByteString): UTF8String;
begin
  Both := A + B;
end;

procedure Kind(const S: UTF8String);
begin
  WriteLn('utf8 ', S);
end;

procedure Kind(const S: RawByteString);
begin
  WriteLn('raw ', S);
end;

procedure Kind(const S: AnsiString);
begin
  WriteLn('ansi ', S);
end;

procedure Grow(var S: UTF8String; By: TText);
begin
  S := S + By;
end;

end.
