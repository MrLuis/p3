{ [AlwaysInline] expands every direct call to a routine. }
program alwaysinlineattribute;
{$modeswitch advancedrecords}
type
  TBox = record
    n: longint;
    [AlwaysInline]
    procedure Add(m: longint);
  end;

procedure TBox.Add(m: longint);
begin
  n := n + m;
end;

[AlwaysInline]
function Quick(n: longint): longint;
begin
  Quick := n * 3;
end;

[AlwaysInline]
function Marked(n: longint): longint; inline;
begin
  Marked := n * 2;
end;

[AlwaysInline]
generic function Same<T>(const a: T): T;
begin
  Result := a;
end;

{ (LLVM would not expand it without being told: it is large and called often) }
[AlwaysInline]
function Big(n: longint): longint;
var
  i: longint;
begin
  Result := n;
  for i := 1 to n do
  begin
    writeln('a', Result);
    writeln('b', Result * 3);
    writeln('c', Result * 5);
    Result := Result * 7 mod 1001 + i;
  end;
end;

{ A call to itself stays a call; and so does one round a circle of two. }
[AlwaysInline]
function Down(n: longint): longint;
begin
  if n <= 0 then Exit(0);
  Result := Down(n - 1) + 2;
end;

function Even(n: longint): boolean; forward;

[AlwaysInline]
function Odd2(n: longint): boolean;
begin
  if n = 0 then Exit(false);
  Result := Even(n - 1);
end;

[AlwaysInline]
function Even(n: longint): boolean;
begin
  if n = 0 then Exit(true);
  Result := Odd2(n - 1);
end;

[AlwaysInline]
function Sum(const a: array of longint): longint;
var
  i: longint;
begin
  Result := 0;
  for i := 0 to High(a) do
    Result := Result + a[i];
end;

var
  b: TBox;
  v: array[0..3] of longint = (1, 2, 3, 4);
begin
  b.n := 1;
  b.Add(4);
  writeln(Quick(1) + Marked(2) + specialize Same<longint>(5) + b.n);
  writeln(Big(1) + Big(2) + Big(3));
  writeln(Down(10), ' ', Even(10), ' ', Odd2(4), ' ', Sum(v));
end.
