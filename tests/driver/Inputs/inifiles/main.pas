{ Unit inifiles: TIniFile and TMemIniFile - reading, writing, what saving
  keeps, the options, typed values and errors.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: rm -rf %t.dir
  RUN: %t %t.dir | diff - %S/inifiles-ini.expected
  RUN: %p3 --mode=delphi -O2 %s -o %t.fast
  RUN: rm -rf %t.dir
  RUN: %t.fast %t.dir | diff - %S/inifiles-ini.expected
}
program initest;
{$H+}
uses sysutils, classes, inifiles;

const
  NL = #10;

var
  Dir, Path: string;
  List: TStringList;

procedure Save(const Text: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(Path, fmCreate);
  F.WriteBuffer(Text[1], Length(Text));
  F.Free;
end;

procedure Dump;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  L.LoadFromFile(Path);
  for I := 0 to L.Count - 1 do
    WriteLn('| ', L[I]);
  L.Free;
end;

procedure Show(const Title: string; L: TStrings);
var
  I: Integer;
begin
  Write(Title, ':');
  for I := 0 to L.Count - 1 do
    Write(' [', L[I], ']');
  WriteLn;
end;

var
  Ini: TIniFile;
  Mem: TMemIniFile;
  Base: TCustomIniFile;
  Data, Back: TStringStream;
  D: TDateTime;
  I: Integer;
begin
  Dir := ParamStr(1);
  List := TStringList.Create;

  { a file that is not there, in a directory that is not there }
  Path := Dir + '/sub/new.ini';
  Ini := TIniFile.Create(Path);
  WriteLn(Ini.ReadString('s', 'k', 'default'), ' ', FileExists(Path));
  Ini.WriteString('s', 'k', 'v');
  Dump;  { written at once }
  Ini.Free;

  Save(#$EF#$BB#$BF + '; the app' + NL + 'orphan=1' + NL + NL +
       '[Server]' + #13#10 + '  Host =  "example.org"  ' + NL + 'port=80' + NL +
       'PORT=81' + NL + 'empty=' + NL + 'a line' + NL + NL +
       '; about paths' + NL + '[paths]' + NL + 'home=/tmp;x # y' + NL +
       '[server]' + NL + 'port=90' + NL);
  Mem := TMemIniFile.Create(Path);
  Mem.ReadSections(List);
  Show('sections', List);
  Mem.ReadSection('server', List);
  Show('keys', List);
  Mem.ReadSectionValues('SERVER', List);
  Show('values', List);
  Mem.ReadSectionRaw('server', List);
  Show('raw', List);
  WriteLn(Mem.ReadString('server', 'host', ''), ' ', Mem.ReadInteger('server', 'port', 0),
          ' ', Mem.SectionExists('paths'), ' ', Mem.SectionExists('none'),
          ' ', Mem.ValueExists('server', 'empty'), ' ', Mem.ValueExists('server', 'a line'),
          ' [', Mem.ReadString('server', 'empty', 'd'), '] ', Mem.ReadString('', 'orphan', 'd'));
  Mem.WriteString('server', ' port ', '8080');
  Mem.WriteString('server', 'user', 'me');
  Mem.WriteString('new', 'k', ' spaced ');
  Mem.DeleteKey('server', 'empty');
  Mem.DeleteKey('server', 'nothing');
  Mem.UpdateFile;
  Dump;
  Mem.EraseSection('server');
  Mem.ReadSections(List);
  Show('erased', List);
  Mem.Clear;
  Mem.GetStrings(List);
  WriteLn(List.Count);
  List.Clear;
  List.Add('[z]');
  List.Add('q=''x''');
  Mem.SetStrings(List);
  WriteLn(Mem.ReadString('z', 'q', ''));
  Mem.Free;  { saves }
  Dump;

  { TIniFile drops quotes; the options }
  Ini := TIniFile.Create(Path);
  WriteLn(Ini.ReadString('z', 'q', ''));
  Ini.Free;
  Save('[A]' + NL + '; c' + NL + 'junk' + NL + 'K=one \' + NL + 'two' + NL);
  Mem := TMemIniFile.Create(Path, [ifoStripComments, ifoStripInvalid,
                                   ifoEscapeLineFeeds, ifoCaseSensitive]);
  Mem.GetStrings(List);
  Show('options', List);
  WriteLn(Mem.ReadString('A', 'K', 'no'), ' ', Mem.ReadString('a', 'K', 'no'), ' ',
          Mem.ReadString('A', 'k', 'no'));
  Mem.CaseSensitive := False;
  WriteLn(Mem.ReadString('a', 'k', 'no'));
  Mem.Free;

  { typed values, through the base class }
  Save(NL);
  Base := TIniFile.Create(Path);
  D := EncodeDate(2026, 3, 5) + EncodeTime(13, 4, 5, 0);
  Base.WriteInteger('t', 'int', -5);
  Base.WriteInt64('t', 'big', 123456789012);
  Base.WriteBool('t', 'yes', True);
  Base.WriteBool('t', 'no', False);
  Base.WriteFloat('t', 'float', 1.5);
  Base.WriteDate('t', 'date', D);
  Base.WriteTime('t', 'time', D);
  Base.WriteDateTime('t', 'stamp', D);
  Data := TStringStream.Create('Hi!');
  Base.WriteBinaryStream('t', 'bytes', Data);
  Data.Free;
  Dump;
  WriteLn(Base.ReadInteger('t', 'int', 0), ' ', Base.ReadInt64('t', 'big', 0), ' ',
          Base.ReadBool('t', 'yes', False), ' ', Base.ReadBool('t', 'no', True), ' ',
          Base.ReadFloat('t', 'float', 0):0:2);
  WriteLn(FormatDateTime('yyyy-mm-dd hh:nn:ss', Base.ReadDateTime('t', 'stamp', 0)), ' ',
          FormatDateTime('d/m/yyyy', Base.ReadDate('t', 'date', 0)), ' ',
          FormatDateTime('h:nn', Base.ReadTime('t', 'time', 0)));
  Back := TStringStream.Create('');
  WriteLn(Base.ReadBinaryStream('t', 'bytes', Back), ' ', Back.DataString);
  Back.Free;
  Base.WriteString('t', 'hex', '0x1F');
  Base.WriteString('t', 'dollar', '$20');
  Base.WriteString('t', 'word', 'true');
  Base.WriteString('t', 'bad', '2026-02-30');
  WriteLn(Base.ReadInteger('t', 'hex', 0), ' ', Base.ReadInteger('t', 'dollar', 0), ' ',
          Base.ReadInteger('t', 'word', 7), ' ', Base.ReadBool('t', 'word', True), ' ',
          Base.ReadBool('t', 'missing', True), ' ', Base.ReadDate('t', 'bad', 0):0:0);
  Base.SetBoolStrings(True, ['true', 'yes']);
  Base.SetBoolStrings(False, ['false']);
  WriteLn(Base.ReadBool('t', 'word', False));

  { what cannot be written }
  try
    Base.WriteString('t', 'k', 'a' + NL + '[evil]');
  except
    on E: EIniFileException do WriteLn(E.Message);
  end;
  try
    Base.WriteString('t', 'a=b', 'c');
  except
    on E: EIniFileException do WriteLn(E.Message);
  end;
  Base.Free;

  { enough sections and keys to be looked up by hash }
  Mem := TMemIniFile.Create('');
  for I := 1 to 100 do
  begin
    Mem.WriteString('S' + IntToStr(I), 'k', IntToStr(I));
    Mem.WriteString('big', 'Key' + IntToStr(I), IntToStr(I));
  end;
  Mem.WriteString('s50', 'K', 'fifty');
  Mem.DeleteKey('big', 'key10');
  Mem.EraseSection('s20');
  WriteLn(Mem.ReadString('S50', 'k', '-'), ' ', Mem.ReadString('BIG', 'KEY99', '-'), ' ',
          Mem.ReadString('big', 'key10', '-'), ' ', Mem.ReadString('S20', 'k', '-'), ' ',
          Mem.ReadString('S100', 'k', '-'), ' ', Mem.ValueExists('big', 'key11'), ' ',
          Mem.SectionExists('s21'), ' ', Mem.SectionExists('s101'));
  Mem.CaseSensitive := True;
  WriteLn(Mem.ReadString('big', 'KEY99', '-'), ' ', Mem.ReadString('big', 'Key99', '-'));
  Mem.Free;
  List.Free;
end.
