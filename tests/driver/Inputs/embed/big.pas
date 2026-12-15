program big;
{$H+}
const Bytes = Embed('big.bin');
      Text: AnsiString = Embed('big.bin');
begin
  writeln(SizeOf(Bytes), ' ', Bytes[High(Bytes)], ' ', Length(Text), ' ', Ord(Text[Length(Text)]));
end.
