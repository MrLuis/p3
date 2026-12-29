unit shapes;
{$H+}
{$modeswitch advancedrecords}
interface
uses json;
type
  [Json]
  TPoint = partial record
    X: Integer;
    {$ifdef BIG}
    Y, Z: Integer;
    Name: string;
    {$endif}
  end;
function Fact: Integer; compiletime;
const
  F = Fact;
implementation
function Fact: Integer;
var i, r: Integer;
begin
  r := {$ifdef BIG} 2 {$else} 1 {$endif};
  for i := 2 to 6 do r := r * i;
  Fact := r;
end;
end.
