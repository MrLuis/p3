unit calc;
interface
function Add(a, b: longint): longint;
function Divide(a, b: longint): longint;
implementation
function Add(a, b: longint): longint;
begin
  Add := a + b;
end;
function Divide(a, b: longint): longint;
begin
  Divide := a div b;
end;
end.
