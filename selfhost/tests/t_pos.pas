program t_pos;
{$H+}
{ pcpos test: positions in UTF-8 and UTF-16, and file URIs. }

uses pcsys, pcutil, pcpos;

procedure check(ok: boolean; const what: string);
begin
  if ok then
    sysWrite(sysOut, 'ok   ' + what + #10)
  else
    sysWrite(sysOut, 'FAIL ' + what + #10);
end;

function pos2(const t: string; offset: longint; utf16: boolean): string;
var
  p: TPosition;
  s: string;
begin
  s := t;
  p := positionAt(PCharArray(@s[1]), length(s), offset, utf16);
  pos2 := intToStr(p.line) + ':' + intToStr(p.character);
end;

function off(const t: string; line, ch: longint; utf16: boolean): longint;
var
  p: TPosition;
  s: string;
begin
  s := t;
  p.line := line;
  p.character := ch;
  off := offsetAt(PCharArray(@s[1]), length(s), p, utf16);
end;

var
  t, path: string;
begin
  sysInit;
  t := 'ab' + #10 + 'c' + #$C3#$A9 + 'd' + #$F0#$9F#$98#$80 + 'e' + #13#10 + 'x';
  { bytes: a0 b1 LF2 | c3 e-acute 4-5, d6, emoji 7-10, e11, CR12 LF13 | x14 }
  check(pos2(t, 0, false) = '0:0', 'start');
  check(pos2(t, 3, false) = '1:0', 'after a line feed');
  check(pos2(t, 6, false) = '1:3', 'utf-8: after e-acute');
  check(pos2(t, 6, true) = '1:2', 'utf-16: after e-acute');
  check(pos2(t, 11, false) = '1:8', 'utf-8: after the emoji');
  check(pos2(t, 11, true) = '1:5', 'utf-16: after the emoji (two units)');
  check(pos2(t, 5, false) = '1:1', 'inside a sequence: its start');
  check(pos2(t, 13, false) = '1:9', 'a CR before LF stays on its line');
  check(pos2(t, 99, false) = '2:1', 'past the end');
  check(off(t, 1, 2, true) = 6, 'offset of 1:2 (utf-16)');
  check(off(t, 1, 5, true) = 11, 'offset after the emoji (utf-16)');
  check(off(t, 1, 99, false) = 12, 'past the end of a line: its end');
  check(off(t, 9, 0, false) = length(t), 'past the last line: the end');
  check(uriToPath('file:///a/b%20c.pas', path) and (path = '/a/b c.pas'), 'uri to path');
  check(uriToPath('file:///C:/x/y.pas', path) and (path = 'C:/x/y.pas'), 'a drive path');
  check(uriToPath('file://localhost/a', path) and (path = '/a'), 'localhost');
  check(not uriToPath('file://host/a', path), 'another host');
  check(not uriToPath('http://x/a', path), 'not a file uri');
  check(pathToUri('/a/b c.pas') = 'file:///a/b%20c.pas', 'path to uri');
  check(pathToUri('C:\x\y.pas') = 'file:///C:/x/y.pas', 'a Windows path to uri');
  sysFlush;
end.
