unit ua;
{ UB's interface uses this unit, and this implementation uses UB. }
interface
type
  TA = class
    V: integer;
    function Both: integer; virtual;
  end;
var
  Log: integer = 0;
function FA(N: integer): integer;
implementation
uses ub, uc;
function TA.Both: integer;
var
  B: TB;
begin
  B := TB.Create;
  Result := V + FB(1) + B.Extra;
  B.Free;
end;
function FA(N: integer): integer;
begin
  if N = 0 then
    Result := 0
  else
    Result := 1 + FB(N - 1);
end;
{$if declared(TB) and declared(FC)}
initialization
  Log := Log + 1;
  writeln('init ua ', Log, ' ', FC);
{$endif}
end.
