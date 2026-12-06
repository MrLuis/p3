program rec;
type
  TPair = record
    A: integer;
    function Sum: integer;
  end;
function TPair.Sum: integer;
begin
  Result := A;
end;
var
  pair: TPair;
begin
  writeln(pair.Sum);
end.
