{ Classes: TStream, TMemoryStream, TFileStream and TStringStream, and
  TStrings.LoadFromStream/SaveToStream. Output identical to Free Pascal
  3.2.2's (fpc -Mobjfpc -Sh). Run in its own directory: it creates files.
  RUN: rm -rf %t && mkdir -p %t && %p3 --mode=objfpc %s -o %t/a
  RUN: cd %t && ./a > out && diff %S/rtl-streams.expected out
  RUN: %p3 --mode=objfpc -O2 %s -o %t/a2
  RUN: cd %t && ./a2 > out2 && diff %S/rtl-streams.expected out2
  RUN: %p3 --mode=objfpc -fseparate-units %s -o %t/a3
  RUN: cd %t && ./a3 > out3 && diff %S/rtl-streams.expected out3
}
program rtlstreams;
{$mode objfpc}{$H+}
uses sysutils, classes;

{ the characters of t, written at the stream's position: how many }
function Put(s: TStream; t: string): longint;
begin
  Result := s.Write(t[1], length(t));
end;

procedure State(const what: string; s: TStream);
begin
  writeln(what, ': pos=', s.Position, ' size=', s.Size);
end;

function Bytes(s: TStream): string;
var
  old: int64;
  b: byte;
begin
  old := s.Position;
  s.Position := 0;
  Result := '';
  while s.Read(b, 1) = 1 do
    if (b >= 32) and (b < 127) then
      Result := Result + chr(b)
    else
      Result := Result + '.';
  s.Position := old;
end;

procedure Common(s: TStream);
var
  buf: array[0..15] of char;
  t: string;
  n: longint;
  l: longint;
  i: int64;
begin
  State('empty', s);
  writeln('write ', Put(s, 'hello world'));
  State('written', s);
  writeln('seek begin ', s.Seek(0, soFromBeginning));
  fillchar(buf, sizeof(buf), '#');
  writeln('read ', s.Read(buf, 5), ' ', buf[0], buf[4], buf[5]);
  writeln('seek current ', s.Seek(1, soFromCurrent));
  writeln('read past end ', s.Read(buf, 16), ' ', buf[0]);
  writeln('seek end ', s.Seek(-5, soFromEnd));
  writeln('seek origin ', s.Seek(int64(2), soBeginning), ' ', s.Seek(int64(2), soCurrent));
  s.Position := 6;
  Put(s, 'WORLD!!');
  State('overwrote', s);
  writeln(Bytes(s));
  s.Position := s.Size + 3;
  State('past end', s);
  writeln('read there ', s.Read(buf, 4));
  Put(s, 'x');
  State('wrote past end', s);
  s.Size := 5;
  State('shrunk', s);
  writeln(Bytes(s));
  s.Size := 0;
  State('cleared', s);

  s.WriteByte(65);
  s.WriteWord($4342);
  s.WriteDWord($47464544);
  s.WriteQWord(QWord($4F4E4D4C4B4A4948));
  s.WriteAnsiString('ansi');
  writeln(Bytes(s));
  s.Position := 0;
  writeln(s.ReadByte, ' ', s.ReadWord, ' ', s.ReadDWord, ' ', s.ReadQWord);
  { TStringStream.WriteAnsiString writes no length, so nothing to read back }
  if s is TStringStream then
    s.Position := s.Size
  else
  begin
    t := s.ReadAnsiString;
    writeln(t, ' ', length(t));
  end;

  l := 123456789;
  s.WriteBuffer(l, sizeof(l));
  i := -5;
  s.WriteBuffer(i, sizeof(i));
  s.Position := s.Position - sizeof(l) - sizeof(i);
  l := 0;
  i := 0;
  s.ReadBuffer(l, sizeof(l));
  s.ReadBuffer(i, sizeof(i));
  writeln(l, ' ', i);
  try
    s.ReadBuffer(l, sizeof(l));
    writeln('no error');
  except
    on e: EReadError do
      writeln('EReadError: ', e.Message);
  end;
  n := s.Read(buf, 0);
  writeln('read nothing ', n, ' wrote nothing ', s.Write(buf, 0));
end;

procedure Memory;
var
  m, c: TMemoryStream;
  p: PChar;
begin
  writeln('-- memory');
  m := TMemoryStream.Create;
  Common(m);
  m.Clear;
  State('Clear', m);
  Put(m, 'abcdef');
  p := PChar(m.Memory);
  writeln('Memory ', p[0], p[5]);
  p[0] := 'A';
  writeln(Bytes(m));
  m.SaveToFile('mem.bin');
  c := TMemoryStream.Create;
  Put(c, 'previous contents');
  c.LoadFromFile('mem.bin');
  State('LoadFromFile', c);
  writeln(Bytes(c));
  c.Position := 3;
  c.LoadFromStream(m);
  State('LoadFromStream', c);
  writeln('CopyFrom all ', c.CopyFrom(m, 0));
  writeln(Bytes(c));
  m.Position := 2;
  writeln('CopyFrom 3 ', c.CopyFrom(m, 3));
  writeln(Bytes(c));
  State('source', m);
  try
    c.CopyFrom(m, 100);
    writeln('no error');
  except
    on e: EReadError do
      writeln('EReadError');
  end;
  m.SetSize(200000);
  State('grown', m);
  c.Clear;
  c.CopyFrom(m, 0);
  State('big copy', c);
  m.Free;
  c.Free;
end;

procedure Files;
var
  f: TFileStream;
  m: TMemoryStream;
  b: byte;
begin
  writeln('-- file');
  f := TFileStream.Create('data.bin', fmCreate);
  writeln('name ', f.FileName);
  Common(f);
  f.Size := 0;
  f.Position := 0;
  Put(f, 'persisted');
  f.Free;
  f := TFileStream.Create('data.bin', fmOpenRead or fmShareDenyNone);
  State('reopened', f);
  writeln(Bytes(f));
  writeln('write to read-only <= 0: ', Put(f, 'no') <= 0);
  writeln(Bytes(f));
  f.Free;
  f := TFileStream.Create('data.bin', fmOpenReadWrite);
  f.Position := 0;
  f.ReadBuffer(b, 1);
  f.WriteBuffer(b, 1);
  f.ReadBuffer(b, 1);
  writeln('read, write, read: ', chr(b));
  writeln(Bytes(f));
  f.Free;
  f := TFileStream.Create('data.bin', fmOpenWrite);
  Put(f, 'PE');
  f.Free;
  m := TMemoryStream.Create;
  m.LoadFromFile('data.bin');
  writeln(Bytes(m));
  m.Free;
  f := TFileStream.Create('data.bin', fmCreate);
  State('fmCreate truncates', f);
  f.Free;
  try
    f := TFileStream.Create('missing.bin', fmOpenRead);
    writeln('no error');
  except
    on e: EFOpenError do
      writeln('EFOpenError');
  end;
  try
    f := TFileStream.Create('no/such/dir.bin', fmCreate);
    writeln('no error');
  except
    on e: EFCreateError do
      writeln('EFCreateError');
  end;
end;

procedure Strs;
var
  s: TStringStream;
  m: TMemoryStream;
  list: TStringList;
begin
  writeln('-- string');
  s := TStringStream.Create('');
  Common(s);
  s.Free;
  s := TStringStream.Create('initial text');
  State('created', s);
  writeln(s.DataString);
  writeln('ReadString [', s.ReadString(7), ']');
  State('after', s);
  writeln('ReadString [', s.ReadString(100), ']');
  s.Position := 0;
  s.WriteString('INIT');
  writeln(s.DataString);
  State('after', s);
  s.Position := s.Size;
  s.WriteString(' more');
  writeln(s.DataString);
  s.Free;

  list := TStringList.Create;
  list.Add('one');
  list.Add('two');
  s := TStringStream.Create('');
  list.SaveToStream(s);
  writeln('saved ', s.Size - 2 * length(LineEnding), ' ', s.Position = s.Size);
  s.Free;
  s := TStringStream.Create('skip' + #10 + 'a' + #13#10 + 'b' + #13 + 'c');
  s.Position := 5;
  list.LoadFromStream(s);
  writeln(list.Count, ' ', list.CommaText);
  State('loaded', s);
  s.Free;
  m := TMemoryStream.Create;
  list.SaveToStream(m);
  m.Position := 0;
  list.Clear;
  list.LoadFromStream(m);
  writeln(list.Count, ' ', list.CommaText);
  m.Free;
  list.Free;
end;

begin
  Memory;
  Files;
  Strs;
end.
