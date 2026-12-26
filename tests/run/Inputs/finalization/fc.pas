unit fc;
interface
uses fb;
var
  FailAtEnd: boolean = false;
implementation
initialization
  writeln('init c');
finalization
  writeln('fini c');
  if FailAtEnd then
    raise Exception.Create('in finalization');
end.
