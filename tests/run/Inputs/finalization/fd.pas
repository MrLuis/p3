unit fd;
interface
implementation
initialization
  writeln('init d');
  if ParamCount = 0 then
    halt(5);
finalization
  writeln('fini d');
end.
