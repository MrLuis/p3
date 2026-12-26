unit fb;
{ a finalization part without an initialization part }
interface
uses fa;
implementation
finalization
  writeln('fini b');
  Names := Names + 'b';
end.
