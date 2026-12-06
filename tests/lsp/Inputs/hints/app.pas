program app;
{$modeswitch advancedrecords}
type
  TFn = function(x: integer): integer;
  TCelsius = record
    V: double;
    class operator :=(x: double): TCelsius;
  end;
class operator TCelsius.:=(x: double): TCelsius;
begin
  Result.V := x;
end;
var
  f: TFn;
  t: TCelsius;
begin
  var n := 40 + 2;
  var s := 'text';
  var typed: integer := 1;
  f := function(x) => x + n;
  t := 36.6;
  writeln(n, s, typed, f(1), t.V:0:1);
end.
