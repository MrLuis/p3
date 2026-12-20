// The bug: the copy keeps its character
program strshared;
{$H+}
procedure StrShared;
var s, t: string;
begin
  s := 'ab';
  t := s;
  t[1] := 'z';
  Assert(s[1] = 'z');
end;

begin
end.
