{ [NoInline] keeps calls to a routine from being expanded. }
program noinlineattribute;

[NoInline]
function Slow(n: longint): longint;
begin
  Slow := n + 1;
end;

[NoInline]
function Marked(n: longint): longint; inline;
begin
  Marked := n * 2;
end;

function Fast(n: longint): longint;
begin
  Fast := n - 1;
end;

begin
  writeln(Slow(1) + Marked(2) + Fast(3));
end.
