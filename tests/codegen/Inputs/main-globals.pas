{ The main block's variables around a constructor that may raise, and
  around a try: see main-globals.test. }
program mainglobals;
uses SysUtils;

type
  TBox = class
    Items: array of Integer;
    constructor Create(N: Integer);
  end;

constructor TBox.Create(N: Integer);
begin
  if N > 1000 then
    raise Exception.Create('too large: ' + IntToStr(N));
  SetLength(Items, N);
end;

[NoInline]
function Step(X: Int64): Int64;
begin
  if X = -5 then
    raise Exception.Create('step ' + IntToStr(X));
  Step := X * 3 + 1;
end;

var
  Box: TBox;
  I: Integer;
  Total: Int64;
{$IFDEF WITHTRY}
  Inside, Before: Int64;
{$ENDIF}

begin
  Total := 0;
{$IFDEF WITHTRY}
  Before := 0;
  for I := 0 to ParamCount + 100 do
    Before := (Before + Step(Before xor I)) and $FFFF;
  WriteLn(Before);
  try
    Box := TBox.Create(ParamCount + 3);
    Inside := 0;
    for I := 0 to ParamCount + 100 do
    begin
      Inside := (Inside + Step(Inside xor I)) and $FFFF;
      Total := Total + Inside;
    end;
    WriteLn(Inside);
    Box.Free;
  except
    WriteLn('failed');
  end;
{$ELSE}
  Box := TBox.Create(ParamCount + 3);
  for I := 0 to ParamCount + 100 do
    Total := (Total + Step(Total xor I)) and $FFFF;
  WriteLn(Length(Box.Items));
  Box.Free;
{$ENDIF}
  WriteLn(Total);
end.
