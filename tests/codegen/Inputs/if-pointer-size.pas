program ifpointersize;
type
  P = ^Integer;
begin
{$if SizeOf(Pointer) = 4}
  writeln('if: four');
{$else}
  writeln('if: eight');
{$endif}
{$if (SizeOf(PChar) = SizeOf(AnsiString)) and (SizeOf(PtrInt) = 8)}
  writeln('others');
{$endif}
  if SizeOf(P) = 4 then
    writeln('sizeof: four')
  else
    writeln('sizeof: eight');
end.
