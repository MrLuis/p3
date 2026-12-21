// The bug: the callee may change the characters
program strvar;
{$H+}
procedure Change(var s: string);
  ensures Length(s) = old(Length(s));
begin
  if s <> '' then s[1] := 'z';
end;

procedure StrVar;
var s: string;
begin
  s := 'ab';
  Change(s);
  Assert(s[1] = 'a');
end;

begin
end.
