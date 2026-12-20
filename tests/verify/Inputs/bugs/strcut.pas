// The bug: three characters do not fit in two
program strcut;
procedure StrCut;
var k: string[2];
begin
  k := 'abc';
  Assert(Length(k) = 3);
end;

begin
end.
