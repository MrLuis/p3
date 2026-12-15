{ Unit slotmap: keys that outlive their values without pointing at another.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/slotmapkeys.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/slotmapkeys.expected
}
{$H+}
program slotmapt;
uses SysUtils, slotmap;

type
  TItem = record
    Name: string;
    HP: Integer;
  end;
  TItems = specialize TSlotMap<TItem>;
  TPItem = specialize TSlotPtr<TItem>;

function Item(const N: string; H: Integer): TItem;
begin
  Result.Name := N;
  Result.HP := H;
end;

procedure Basics;
var
  M: specialize TSlotMap<string>;
  A, B, C, D: TSlotKey;
  S: string;
begin
  M := specialize TSlotMap<string>.Create;
  A := M.Insert('a');
  B := M.Insert('b');
  C := M.Insert('c');
  writeln(M.Count, ' ', SlotKeyStr(A), ' ', SlotKeyStr(B), ' ', SlotKeyStr(C));
  writeln(M[A], M[B], M[C]);
  { Remove: once, then the key is dead }
  writeln(M.Remove(B), ' ', M.Remove(B), ' ', M.Contains(B), ' ', M.Count);
  { the slot of B is reused, with another generation: B stays dead }
  D := M.Insert('d');
  writeln(SlotKeyStr(D), ' ', M.Contains(B), ' ', M.Contains(D), ' ', M[D]);
  writeln(SlotKeyEq(B, D), ' ', SlotKeyEq(D, D));
  { TryGet and TryRemove }
  writeln(M.TryGet(B, S), '[', S, '] ', M.TryGet(D, S), '[', S, ']');
  writeln(M.TryRemove(D, S), '[', S, '] ', M.TryRemove(D, S), '[', S, '] ', M.Count);
  { the none key and keys out of range match nothing }
  writeln(SlotKeyIsNone(SlotKeyNone), ' ', SlotKeyIsNone(A), ' ', SlotKeyStr(SlotKeyNone));
  writeln(M.Contains(SlotKeyNone), ' ', M.Remove(SlotKeyNone));
  D.Index := 100;
  writeln(M.Contains(D));
  D.Index := -1;
  writeln(M.Contains(D));
  { Items[] writes; a dead key raises }
  M[A] := 'A!';
  writeln(M[A]);
  try
    S := M[B];
    writeln('no error');
  except
    on E: ESlotKey do writeln('ESlotKey: ', E.Message);
  end;
  try
    M[B] := 'x';
    writeln('no error');
  except
    on E: ESlotKey do writeln('ESlotKey: ', E.Message);
  end;
  M.Free;
end;

{ the last removed slot is reused first; generations go up by two }
procedure Reuse;
var
  M: specialize TSlotMap<Integer>;
  K: array[0..3] of TSlotKey;
  I: Integer;
  X: TSlotKey;
begin
  M := specialize TSlotMap<Integer>.Create(2);
  for I := 0 to 3 do
    K[I] := M.Insert(I * 10);
  M.Remove(K[1]);
  M.Remove(K[3]);
  M.Remove(K[0]);
  for I := 1 to 3 do
  begin
    X := M.Insert(100 + I);
    writeln(SlotKeyStr(X), ' = ', M[X]);
  end;
  writeln(M.Count, ' ', M.Capacity >= 4);
  { the same slot again and again }
  X := M.Insert(0);
  for I := 1 to 3 do
  begin
    M.Remove(X);
    X := M.Insert(I);
    writeln(SlotKeyStr(X));
  end;
  M.Free;
end;

{ a pointer into the map changes the value where it is, and it survives
  the growth of the map }
procedure Refs;
var
  M: TItems;
  A, B: TSlotKey;
  P: TPItem;
  I: Integer;
begin
  M := TItems.Create;
  A := M.Insert(Item('hero', 10));
  P := M.Ref(A);
  P^.HP := P^.HP - 3;
  writeln(M[A].Name, ' ', M[A].HP);
  writeln(M.Ref(SlotKeyNone) = nil);
  M.Remove(A);
  writeln(M.Ref(A) = nil);
  B := M.Insert(Item('orc', 5));
  for I := 1 to 100 do
    M.Insert(Item('x' + IntToStr(I), I));
  writeln(M.Count, ' ', M[B].Name, ' ', M[B].HP);
  M.Free;
end;

procedure Iteration;
var
  M: TItems;
  K: array[0..4] of TSlotKey;
  Keys: TSlotKeys;
  V: TItem;
  Key: TSlotKey;
  I: Integer;
begin
  M := TItems.Create;
  for I := 0 to 4 do
    K[I] := M.Insert(Item('i' + IntToStr(I), I));
  M.Remove(K[1]);
  M.Remove(K[3]);
  for V in M do
    write(V.Name, ' ');
  writeln;
  Keys := M.Keys;
  writeln(Length(Keys));
  for Key in M.Keys do
    write(SlotKeyStr(Key), ' ');
  writeln;
  { removing while going through the copy of the keys }
  for Key in M.Keys do
    if M[Key].HP mod 2 = 0 then
      M.Remove(Key);
  for V in M do
    write(V.Name, ' ');
  writeln(M.Count);
  { a reused slot is given in its place }
  M.Insert(Item('new', 9));
  for V in M do
    write(V.Name, ' ');
  writeln;
  M.Clear;
  writeln(M.Count, ' ', M.Contains(K[0]), ' ', M.Contains(K[4]));
  for V in M do
    write('never');
  { after Clear it works again, in the same slots, with new generations }
  writeln(SlotKeyStr(M.Insert(Item('again', 1))), ' ', SlotKeyStr(M.Insert(Item('more', 2))));
  writeln(M.Contains(K[0]));
  M.Free;
end;

{ many managed values in and out: the strings are released, the rest stay }
procedure Strings;
var
  M: specialize TSlotMap<string>;
  K, Last: TSlotKey;
  S: string;
  I: Integer;
begin
  M := specialize TSlotMap<string>.Create;
  S := 'long string number ';
  for I := 1 to 1000 do
  begin
    K := M.Insert(S + IntToStr(I));
    if I mod 3 <> 0 then
      M.Remove(K)
    else
      Last := K;
  end;
  writeln(M.Count, ' ', M[Last], ' ', M.Capacity >= 333);
  M.Free;
end;

begin
  Basics;
  Reuse;
  Refs;
  Iteration;
  Strings;
  writeln('done');
end.
