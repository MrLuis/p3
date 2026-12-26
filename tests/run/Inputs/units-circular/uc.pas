unit uc;
{ only UA's implementation uses this one }
interface
function FC: integer;
implementation
uses ua;
var
  C: integer;
function FC: integer;
begin
  Result := C;
end;
initialization
  Log := Log + 1;
  C := 7;
  writeln('init uc ', Log, ' ', FA(3));
end.
