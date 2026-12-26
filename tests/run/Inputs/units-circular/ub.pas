unit ub;
interface
uses ua;
type
  TB = class(TA)
    function Both: integer; override;
    function Extra: integer;
  end;
function FB(N: integer): integer;
implementation
function TB.Both: integer;
begin
  Result := inherited Both * 2;
end;
function TB.Extra: integer;
begin
  Result := 100;
end;
function FB(N: integer): integer;
begin
  if N = 0 then
    Result := 0
  else
    Result := 10 + FA(N - 1);
end;
initialization
  Log := Log + 1;
  writeln('init ub ', Log);
end.
