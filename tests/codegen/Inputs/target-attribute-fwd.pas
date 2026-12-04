{ [Target('avx2')] written on the definition of a routine declared before:
  forward, and a method declared in its class. The routine has the feature
  all the same; one that repeats it has it once. }
program targetattributefwd;

type
  TCounter = class
    Total: longint;
    procedure Add(n: longint);
  end;

function Twice(n: longint): longint; forward;

[Target('avx2')]
function Twice(n: longint): longint;
begin
  Twice := n * 2;
end;

[Target('avx2,fma')]
procedure TCounter.Add(n: longint);
begin
  Total := Total + Twice(n);
end;

[Target('avx2')]
function Plain(n: longint): longint; forward;

[Target('avx2')]
function Plain(n: longint): longint;
begin
  Plain := n + 1;
end;

function Other(n: longint): longint;
begin
  Other := n - 1;
end;

var
  c: TCounter;
begin
  c := TCounter.Create;
  c.Add(Plain(Other(3)));
  writeln(c.Total);
end.
