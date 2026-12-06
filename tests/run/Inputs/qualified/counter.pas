unit counter;
{$H+}
interface
var
  Count: longint;
function Twice(n: longint): longint;
implementation
function Twice(n: longint): longint;
begin
  Twice := n + n + 100;
end;
end.
