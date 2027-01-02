program turbo;

uses Small.Limits;

type
  TRange = Small.Limits.Lo..Small.Limits.Hi;
  TNext = Small.Limits.Lo + 1..Small.Limits.Hi + 1;
  PNumber = ^Small.Limits.TNumber;

var
  a: array[Small.Limits.Lo..Small.Limits.Hi] of char;
  n: integer;
  p: PNumber;

begin
  n := high(a) - 1;
  p := @n;
  writeln(low(TRange), ' ', high(TNext), ' ', p^);
end.
