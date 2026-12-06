program app;
begin
{$IFDEF RELEASE}
  writeln('release');
{$ELSE}
  {$IFDEF EXTRA}
  writeln('dev, extra');
  {$ELSE}
  writeln('dev');
  {$ENDIF}
{$ENDIF}
{$IFDEF BASE}
  writeln('base');
{$ENDIF}
end.
