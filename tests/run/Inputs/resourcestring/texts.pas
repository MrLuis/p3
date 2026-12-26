unit texts;
interface
const
  Prefix = 'Pre';
resourcestring
  SHello = 'Hello, %s' + '!';
  SBoth = Prefix + ' ' + 'post';
  SX = 'x';
procedure Tell;
implementation
resourcestring
  SPrivate = 'it''s private';
procedure Tell;
begin
  writeln(SPrivate);
end;
end.
