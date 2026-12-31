unit samenameunit;

interface

function unitTwice(x: integer): integer;
function unitHalf(x: integer): integer;

implementation

type
  TFn = function(x: integer): integer;
  TCFn = function(x: integer): integer; cdecl;

function twice(x: integer): integer;
begin
  twice := x + x + 1;
end;

function half(x: integer): integer; cdecl;
begin
  half := x div 2 + 1;
end;

function unitTwice(x: integer): integer;
var
  f: TFn;
begin
  f := @twice;
  unitTwice := f(x);
end;

function unitHalf(x: integer): integer;
var
  c: TCFn;
begin
  c := @half;
  unitHalf := c(x);
end;

end.
