// The bug: {$Q-} alone does not let a Byte wrap: the range check is left
program incbytebug;
{$Q-}
procedure IncByte(var b: Byte);
begin
  Inc(b);
end;
begin
end.
