// The bug: the same, downwards
program decbytebug;
{$Q-}
function DecByte(b: Byte): Integer;
var k: Byte;
begin
  k := b;
  Dec(k, 2);
  DecByte := k;
end;
begin
end.
