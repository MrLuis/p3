unit fa;
interface
type
  TC = class
    class constructor Create;
    class destructor Destroy;
  end;
  TNums = array of integer;
var
  Names: ansistring;
implementation
class constructor TC.Create;
begin
  writeln('ctor');
end;
class destructor TC.Destroy;
begin
  writeln('dtor');
end;
function Sum(const A: TNums): integer;
var
  X: integer;
begin
  Result := 0;
  for X in A do
    Result := Result + X;
end;
initialization
  Names := 'a';
  writeln('init a');
  if Length(Names) = 1 then
    exit;
  writeln('not reached');
finalization
  { its own variables, a handler, Exit }
  var N := Sum([1, 2, 3]);
  try
    raise Exception.Create('caught');
  except
    on E: Exception do
      writeln('fini a ', N, ' ', E.Message, ' ', Names);
  end;
  if N = 6 then
    exit;
  writeln('not reached');
end.
