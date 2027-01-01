{ Slot maps (rtl/slotmap.pas): filling one, churning it (remove a random
  value, insert another), looking values up by key, asking for keys that went
  stale, and going through the values. The Rust port is bench/rust/slotmap,
  on the slotmap crate. }
{$H+}
program slotmapbench;
uses slotmap;

const
  N = 500000;       { values held }
  Churn = 4000000;  { removals, each followed by an insertion }
  Passes = 40;

type
  TItem = record
    A, B: Int64;
  end;
  TItems = specialize TSlotMap<TItem>;

{ The same generator in the Rust port. Its state is a local variable of Run, as
  it is one of main there: a global would be loaded and stored on each call. }
function Next(var Seed: Int64): Int64;
begin
  Seed := (Seed * 1103515245 + 12345) mod 2147483648;
  Result := Seed;
end;

function Item(a, b: Int64): TItem;
begin
  Result.A := a;
  Result.B := b;
end;

{ In a routine, so that the loops run on local variables, as those of the Rust
  port's main do. In the program's block they would be globals: Map[Key] can
  raise, so a global loop variable is stored on each way out, which keeps LLVM
  from simplifying the loop. }
procedure Run;
var
  Map: TItems;
  Keys, Dead: array of TSlotKey;
  V: TItem;
  I, J, P, Hits: Integer;
  Sum, Seed: Int64;
begin
  Seed := 42;
  Map := TItems.Create;
  SetLength(Keys, N);
  for I := 0 to N - 1 do
    Keys[I] := Map.Insert(Item(I, I * 3 mod 1000));
  WriteLn('filled ', Map.Count);

  { churn: the key of the removed value is kept in Dead, to be asked for }
  SetLength(Dead, Churn);
  Sum := 0;
  for I := 0 to Churn - 1 do
  begin
    J := Next(Seed) mod N;
    if not Map.TryRemove(Keys[J], V) then
      WriteLn('lost a value');
    Sum := Sum + V.A;
    Dead[I] := Keys[J];
    Keys[J] := Map.Insert(Item(I, Next(Seed) mod 1000));
  end;
  WriteLn('removed sum ', Sum, ' count ', Map.Count);

  { lookups by key }
  Sum := 0;
  for P := 1 to Passes do
    for I := 0 to N - 1 do
      Sum := Sum + Map[Keys[I]].B;
  WriteLn('lookup sum ', Sum);

  { stale keys: all of them are dead, though their slots live again }
  Hits := 0;
  for I := 0 to Churn - 1 do
    if Map.Contains(Dead[I]) then
      Hits := Hits + 1;
  WriteLn('stale hits ', Hits);

  { the values in slot order }
  Sum := 0;
  for P := 1 to Passes do
    for V in Map do
      Sum := Sum + V.A;
  WriteLn('iterate sum ', Sum);
  Map.Free;
end;

begin
  Run;
end.
