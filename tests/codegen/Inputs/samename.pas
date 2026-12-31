{ The program and a unit have private routines of the same name, and both are
  used as values: their thunks are named after the functions, whose names
  differ in the output. }
program samename;
uses samenameunit;

type
  TFn = function(x: integer): integer;
  TCFn = function(x: integer): integer; cdecl;

function twice(x: integer): integer;
begin
  twice := 2 * x;
end;

function half(x: integer): integer; cdecl;
begin
  half := x div 2;
end;

var
  f: TFn;
  c: TCFn;
begin
  f := @twice;
  c := @half;
  writeln(f(21), ' ', c(20), ' ', unitTwice(21), ' ', unitHalf(20));
end.
