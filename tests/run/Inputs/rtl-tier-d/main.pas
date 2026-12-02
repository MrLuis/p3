program rtlTierD;
{$H+}
uses sysutils, classes, nethttp, json;

var
  Changes, Changings: Integer;

type
  THandler = class
    procedure OnChange(Sender: TObject);
    procedure OnChanging(Sender: TObject);
  end;

procedure THandler.OnChange(Sender: TObject);
begin
  Inc(Changes);
end;

procedure THandler.OnChanging(Sender: TObject);
begin
  Inc(Changings);
end;

procedure Try1(const S: string);
var
  V: Double;
begin
  if TryStrToFloat(S, V) then
    WriteLn('[', S, '] ', FloatToStr(V))
  else
    WriteLn('[', S, '] no');
end;

procedure Deep(N: Integer);
var
  S: string;
  I: Integer;
  R: TJsonReader;
begin
  S := '';
  for I := 1 to N do S := S + '[';
  for I := 1 to N do S := S + ']';
  S := '{"a":' + S + ',"b":7}';
  R := TJsonReader.Create(S);
  R.Read;           { begin object }
  R.Read;           { key a }
  R.Skip;           { the nested arrays }
  R.Read;
  WriteLn(N, ' ', R.Token = jtKey);
end;

var
  L, M: TStringList;
  H: THandler;
  I, Idx: Integer;
  O1, O2: TObject;
begin
  Try1('1.5');
  Try1('  -1234.5678e2 ');
  Try1('+7');
  Try1('');
  Try1('   ');
  Try1('-');
  Try1('1.2.3');
  Try1('inf');
  Try1('-Inf');
  Try1('+INF');
  Try1('nan');
  Try1('NaN');
  Try1('-nan');
  Try1('infinity');
  Try1('in');
  Try1('nana');
  Try1('0x1p3');
  Try1('1e');
  Try1('12abc');
  WriteLn(LastDelimiter('/\', '/home/user\file.pas'));
  WriteLn(LastDelimiter('/\', 'file.pas'));
  WriteLn(LastDelimiter('', 'file.pas'));
  WriteLn(LastDelimiter('/', ''));
  WriteLn(LastDelimiter('/', '/'));
  WriteLn(LastDelimiter('ab', 'xxxa'));
  WriteLn(LastDelimiter('ab', 'bxxx'));
  WriteLn(HttpHtmlEscape(''));
  WriteLn(HttpHtmlEscape('plain text'));
  WriteLn(HttpHtmlEscape('<a href="x?a=1&b=2">Tom & Jerry''s</a>'));
  WriteLn(HttpHtmlEscape('&&<<>>""'''''));
  WriteLn(HttpHtmlEscape('a'#9'b<'));
  WriteLn(Length(HttpHtmlEscape('<>')));
  H := THandler.Create;
  L := TStringList.Create;
  L.OnChange := @H.OnChange;
  L.OnChanging := @H.OnChanging;
  O1 := TObject.Create;
  O2 := TObject.Create;
  Idx := L.AddObject('one', O1);
  WriteLn(Idx, ' ', Changes, ' ', Changings, ' ', L.Objects[0] = O1);
  Idx := L.AddObject('two', O2);
  WriteLn(Idx, ' ', Changes, ' ', Changings, ' ', L.Objects[1] = O2);
  L.Add('three');
  WriteLn(Changes, ' ', Changings, ' ', L.Objects[2] = nil);
  L.Sorted := True;
  L.Duplicates := dupIgnore;
  Changes := 0;
  Idx := L.AddObject('one', O2);
  WriteLn('dup ignored: ', Changes, ' ', L.Count, ' ', L.Objects[L.IndexOf('one')] = O1);
  Idx := L.AddObject('aaa', O2);
  WriteLn(Idx, ' ', L.Strings[0], ' ', L.Objects[0] = O2);
  L.Duplicates := dupError;
  try
    L.AddObject('two', nil);
    WriteLn('no error');
  except
    on E: Exception do WriteLn('error: ', E.ClassName);
  end;
  M := TStringList.Create;
  M.Add('x');
  M.AddStrings(L);
  WriteLn(M.Count, ' ', M[0], ' ', M[1], ' ', M.Objects[1] = O2);
  M.AddStrings(['p', 'q', 'r']);
  WriteLn(M.Count, ' ', M[M.Count - 1]);
  M.AddStrings(M);
  WriteLn(M.Count);
  M.Clear;
  M.AddStrings([]);
  WriteLn(M.Count);
  for I := 1 to 100 do
    M.AddObject('k' + IntToStr(I), nil);
  WriteLn(M.Count, ' ', M.IndexOf('k77'));
  Deep(1);
  Deep(63);
  Deep(64);
  Deep(65);
  Deep(66);
  Deep(200);
  Deep(500);
end.
