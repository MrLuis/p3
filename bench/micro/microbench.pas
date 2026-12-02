program microbench;
{ Small routines of the unit library (Tier D of localdocs/todo.md): ns per
  call, best of several runs. Compare two builds of the units with
  run.sh (the working tree against another commit).

    microbench [SECONDS] }
{$H+}
uses sysutils, strutils, classes, math, nethttp, json;

function c_clock: Int64; cdecl; external 'c' name 'clock';

type
  TOp = procedure;

var
  Budget: Double = 0.3;
  SinkI: Int64;
  SinkD: Double;
  Data: array of Double;
  DataI: array of Integer;
  List: TList;
  SL, SLBig: TStringList;
  Names: TStringList;
  Path, Html, Floaty, JText: string;

function Now: Double;
begin
  Result := c_clock / 1000000;
end;

procedure Measure(const Name: string; Op: TOp; Reps: Integer);
var
  Start, T, Best: Double;
  Runs, I: Integer;
begin
  Best := 1e9;
  Runs := 0;
  Start := Now;
  repeat
    T := Now;
    for I := 1 to Reps do
      Op();
    T := (Now - T) / Reps;
    if T < Best then
      Best := T;
    Inc(Runs);
  until (Now - Start > Budget) and (Runs >= 3);
  WriteLn(Format('  %-28s %10.1f ns', [Name, Best * 1e9]));
end;

procedure MinMaxInt;
var I: Integer;
begin
  for I := 1 to 1000 do
    SinkI := SinkI + Min(I, 500) + Max(I, 500);
end;
procedure MinMaxDbl;
var I: Integer;
begin
  for I := 1 to 1000 do
    SinkD := SinkD + Min(I * 0.5, 250.0) + Max(I * 0.5, 250.0);
end;
procedure IntPow;
var I: Integer;
begin
  for I := 1 to 100 do
    SinkD := SinkD + IntPower(1.0001, I);
end;
procedure InfCheck;
var I: Integer;
begin
  for I := 1 to 1000 do
    if IsInfinite(I * 1.5) then Inc(SinkI);
end;
procedure SumDbl; begin SinkD := SinkD + Sum(Data); end;
procedure SumI; begin SinkI := SinkI + SumInt(DataI); end;
procedure MinVal; begin SinkD := SinkD + MinValue(Data) + MaxValue(Data); end;

procedure TryFloat;
var V: Double;
begin
  if TryStrToFloat(Floaty, V) then SinkD := SinkD + V;
end;
procedure LastDelim; begin SinkI := SinkI + LastDelimiter('/\', Path); end;
procedure ChangeExt; begin SinkI := SinkI + Length(ChangeFileExt(Path, '.bak')); end;
procedure ForceDir; begin if ForceDirectories('.') then Inc(SinkI); end;
procedure UpperShort; begin SinkI := SinkI + Length(UpperCase('hello world')); end;

procedure AddObj;
var L: TStringList; I: Integer;
begin
  L := TStringList.Create;
  for I := 1 to 100 do
    L.AddObject('item', nil);
  SinkI := SinkI + L.Count;
  L.Free;
end;
procedure AddStr;
var L: TStringList;
begin
  L := TStringList.Create;
  L.AddStrings(SL);
  SinkI := SinkI + L.Count;
  L.Free;
end;
procedure AddStrBig;
var L: TStringList;
begin
  L := TStringList.Create;
  L.AddStrings(SLBig);
  SinkI := SinkI + L.Count;
  L.Free;
end;
procedure IdxName; begin SinkI := SinkI + Names.IndexOfName('key90'); end;
procedure ListRemove;
var I: Integer;
begin
  for I := 1 to 1000 do List.Add(nil);
  for I := 1 to 1000 do List.Delete(List.Count - 1);
end;
procedure ListInsertFront;
var I: Integer;
begin
  for I := 1 to 200 do List.Insert(0, nil);
  for I := 1 to 200 do List.Delete(0);
end;

procedure JsonSkip;
var R: TJsonReader;
begin
  R := TJsonReader.Create(JText);
  R.Read;
  R.Read;
  R.Skip;
  SinkI := SinkI + R.Position;
end;

procedure FormatInts; begin SinkI := SinkI + Length(Format('%d:%d:%s', [123, 4567, 'abc'])); end;
procedure FormatFloat1; begin SinkI := SinkI + Length(Format('%.2f', [3.14159])); end;
procedure HtmlEsc; begin SinkI := SinkI + Length(HttpHtmlEscape(Html)); end;
procedure ContentT; begin SinkI := SinkI + Length(HttpContentType('/site/static/app.js')); end;
procedure SafeP; begin if HttpSafePath('/site/static/css/app.css') then Inc(SinkI); end;

var
  I: Integer;
begin
  if ParamCount > 0 then
    Budget := StrToFloat(ParamStr(1));
  SetLength(Data, 1000);
  SetLength(DataI, 1000);
  for I := 0 to 999 do
  begin
    Data[I] := I * 0.25;
    DataI[I] := I;
  end;
  List := TList.Create;
  SL := TStringList.Create;
  for I := 1 to 200 do SL.Add('line ' + IntToStr(I));
  SLBig := TStringList.Create;
  for I := 1 to 5000 do SLBig.Add('line ' + IntToStr(I));
  Names := TStringList.Create;
  for I := 1 to 100 do Names.Add('key' + IntToStr(I) + '=value' + IntToStr(I));
  Path := '/home/user/projects/p3/rtl/sysutils.pas';
  Floaty := '  -1234.5678e2 ';
  JText := '[{"a":[1,2,3],"b":"x","c":{"d":null}},{"e":1}]';
  Html := '<a href="x?a=1&b=2">Tom & Jerry''s</a> <b>bold</b> and more text here';
  WriteLn('math (per 1000 / 100 calls)');
  Measure('Min+Max int64 x1000', MinMaxInt, 2000);
  Measure('Min+Max double x1000', MinMaxDbl, 2000);
  Measure('IntPower x100', IntPow, 5000);
  Measure('IsInfinite x1000', InfCheck, 2000);
  Measure('Sum double, 1000', SumDbl, 5000);
  Measure('SumInt, 1000', SumI, 5000);
  Measure('MinValue+MaxValue, 1000', MinVal, 5000);
  WriteLn('sysutils');
  Measure('TryStrToFloat', TryFloat, 20000);
  Measure('LastDelimiter', LastDelim, 100000);
  Measure('ChangeFileExt', ChangeExt, 100000);
  Measure('ForceDirectories(.)', ForceDir, 20000);
  Measure('UpperCase short', UpperShort, 100000);
  WriteLn('classes');
  Measure('AddObject x100', AddObj, 2000);
  Measure('AddStrings 200', AddStr, 2000);
  Measure('AddStrings 5000', AddStrBig, 100);
  Measure('IndexOfName (100 names)', IdxName, 20000);
  Measure('TList add+delete x1000', ListRemove, 500);
  Measure('TList insert/delete 0 x200', ListInsertFront, 500);
  WriteLn('json');
  Measure('Skip a small object', JsonSkip, 50000);
  WriteLn('format and http');
  Measure('Format %d:%d:%s', FormatInts, 100000);
  Measure('Format %.2f', FormatFloat1, 100000);
  Measure('HttpHtmlEscape', HtmlEsc, 20000);
  Measure('HttpContentType', ContentT, 100000);
  Measure('HttpSafePath', SafeP, 100000);
  if SinkI + SinkD = 0.5 then WriteLn('never');
end.
