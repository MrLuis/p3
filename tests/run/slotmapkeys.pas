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
  P := M.Ref(B);
  for I := 1 to 1000 do
    M.Insert(Item('x' + IntToStr(I), I));
  writeln(M.Count, ' ', M[B].Name, ' ', M[B].HP);
  { the value did not move: the old pointer still reaches it }
  P^.HP := 42;
  writeln(P = M.Ref(B), ' ', M[B].HP);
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

{ a map of many chunks: lookup, removal, reuse, iteration and Clear across
  them, and a loop that makes the map grow }
procedure Chunks;
var
  M: specialize TSlotMap<Integer>;
  K: array[0..999] of TSlotKey;
  I, V, Sum, Seen: Integer;
begin
  M := specialize TSlotMap<Integer>.Create(100);
  writeln(M.Capacity >= 100);
  for I := 0 to 999 do
    K[I] := M.Insert(I);
  for I := 0 to 999 do
    if I mod 2 = 1 then
      M.Remove(K[I]);
  Sum := 0;
  for V in M do
    Sum := Sum + V;
  writeln(M.Count, ' ', Sum, ' ', Length(M.Keys));
  for I := 0 to 499 do
    M.Insert(1);
  Sum := 0;
  for I := 0 to 999 do
    if I mod 2 = 0 then
      Sum := Sum + M[K[I]];
  writeln(M.Count, ' ', Sum);
  Seen := 0;
  for V in M do
  begin
    Seen := Seen + 1;
    if Seen <= 500 then
      M.Insert(0);
  end;
  writeln(Seen, ' ', M.Count);
  M.Clear;
  writeln(M.Count, ' ', M.Contains(K[0]), ' ', M.Contains(K[998]));
  M.Free;
end;

{ Keys that are not the map's: every way in refuses them (the routines index
  the slots unchecked, behind Live). The generations are odd, as a live
  slot's, so only the index tells. }
procedure Strays;
type
  TInts = specialize TSlotMap<Integer>;
  PInt = specialize TSlotPtr<Integer>;
var
  M, Big: TInts;
  K: array[0..4] of TSlotKey;
  Far: TSlotKey;
  I, Refused: Integer;
  V: Integer;
  P: PInt;
begin
  M := TInts.Create;
  Big := TInts.Create;
  for I := 1 to 3 do
    M.Insert(I);
  for I := 1 to 50 do
    Far := Big.Insert(I);
  { the slot after the last one used, a negative index, a huge one, none that
    would wrap around, and the key of a map with more slots }
  K[0].Index := 3;
  K[1].Index := -1;
  K[2].Index := MaxInt;
  K[3].Index := Low(Integer);
  K[4] := Far;
  for I := 0 to 3 do
    K[I].Generation := 1;
  Refused := 0;
  for I := 0 to 4 do
  begin
    if M.Contains(K[I]) then
      Refused := Refused + 100;
    if M.TryGet(K[I], V) then
      Refused := Refused + 100;
    if M.Remove(K[I]) then
      Refused := Refused + 100;
    if M.TryRemove(K[I], V) then
      Refused := Refused + 100;
    P := M.Ref(K[I]);
    if P <> nil then
      Refused := Refused + 100;
    try
      V := M[K[I]];
      Refused := Refused + 100;
    except
      on ESlotKey do Refused := Refused + 1;
    end;
    try
      M[K[I]] := 7;
      Refused := Refused + 100;
    except
      on ESlotKey do Refused := Refused + 1;
    end;
  end;
  { each of the five keys was refused by the two Items[] accesses only }
  writeln('strays ', Refused, ' count ', M.Count);
  writeln(M[M.Keys[0]], M[M.Keys[1]], M[M.Keys[2]]);
  M.Free;
  Big.Free;
end;

{ Growing exactly when the slots run out, whatever room the map began with:
  each value is put in where the one before may have filled the last slot. }
procedure Edges;
var
  M: specialize TSlotMap<Integer>;
  K: array[0..69] of TSlotKey;
  Room, I, J, Wrong: Integer;
begin
  Wrong := 0;
  for Room := 0 to 34 do
  begin
    M := specialize TSlotMap<Integer>.Create(Room);
    if M.Capacity < Room then
      Wrong := Wrong + 1;
    for I := 0 to High(K) do
    begin
      K[I] := M.Insert(I * 7);
      if (M.Count <> I + 1) or (M.Capacity <= I) then
        Wrong := Wrong + 1;
      for J := 0 to I do
        if M[K[J]] <> J * 7 then
          Wrong := Wrong + 1;
    end;
    { emptied and filled again in the slots it has }
    M.Clear;
    J := M.Capacity;
    for I := 0 to High(K) do
      K[I] := M.Insert(I);
    if (M.Capacity <> J) or (M[K[0]] <> 0) or (M[K[High(K)]] <> High(K)) then
      Wrong := Wrong + 1;
    M.Free;
  end;
  writeln('edges ', Wrong);
end;

{ A map without values has no slot for any key, not even the first. }
procedure Empty;
var
  M: specialize TSlotMap<Integer>;
  K: TSlotKey;
  Room, I, Found: Integer;
begin
  Found := 0;
  for Room := 0 to 1 do
  begin
    M := specialize TSlotMap<Integer>.Create(Room);
    for I := 0 to 3 do
    begin
      case I of
        0: K.Index := 0;
        1: K.Index := -1;
        2: K.Index := MaxInt;
        3: K.Index := Low(Integer);
      end;
      K.Generation := 1;
      if M.Contains(K) or M.Remove(K) or (M.Ref(K) <> nil) then
        Found := Found + 1;
    end;
    M.Free;
  end;
  writeln('empty ', Found);
end;

{ A map grows by blocks of many chunks: few times, by no more than half (a
  quarter from 256 slots on) or one chunk, and what is in it stays where it is,
  in the loops that began before it grew too. }
procedure Blocks;
var
  M: specialize TSlotMap<string>;
  K: array of TSlotKey;
  P: array of specialize TSlotPtr<string>;
  I, Grown, Cap, Wrong, Seen: Integer;
  V: string;
  Late: array[1..64] of string;
begin
  M := specialize TSlotMap<string>.Create;
  SetLength(K, 5000);
  SetLength(P, 5000);
  Grown := 0;
  Wrong := 0;
  Cap := 0;
  for I := 0 to High(K) do
  begin
    K[I] := M.Insert('v' + IntToStr(I));
    P[I] := M.Ref(K[I]);
    if M.Capacity <> Cap then
    begin
      Grown := Grown + 1;
      if (M.Capacity < Cap + 8) or
         ((M.Capacity > Cap + 8) and
          (((Cap >= 256) and (M.Capacity > Cap + Cap div 4)) or
           (M.Capacity > Cap + Cap div 2))) then
        Wrong := Wrong + 1;
      Cap := M.Capacity;
    end;
  end;
  writeln('blocks: few ', Grown < 30, ' wrong ', Wrong);
  for I := 0 to High(K) do
    if (M.Ref(K[I]) <> P[I]) or (P[I]^ <> 'v' + IntToStr(I)) then
      Wrong := Wrong + 1;
  { the loop has the slots there were, though the map grows under it }
  Seen := 0;
  for V in M do
  begin
    if V <> 'v' + IntToStr(Seen) then
      Wrong := Wrong + 1;
    Seen := Seen + 1;
    M.Insert('late');
  end;
  writeln('seen ', Seen, ' of ', M.Count, ' wrong ', Wrong);
  M.Clear;
  Cap := M.Capacity;
  for I := 1 to Cap do
    M.Insert('w');
  writeln('full again ', M.Capacity = Cap, ' ', M.Count = Cap);
  M.Insert('one more');
  writeln('and more ', M.Capacity > Cap);
  M.Free;
  { freeing the map in a loop over it: the loop keeps the slots }
  for Cap := 0 to 1 do
  begin
    M := specialize TSlotMap<string>.Create;
    for I := 0 to 7 + Cap * 2000 do
      M.Insert('v' + IntToStr(I));
    Seen := 0;
    for V in M do
    begin
      if V <> 'v' + IntToStr(Seen) then
        Wrong := Wrong + 1;
      if Seen = 0 then
      begin
        M.Free;
        { (something else in the memory that was the map's, if it was freed) }
        for I := 0 to High(K) do
          K[I].Index := -1;
        SetLength(P, 0);
        SetLength(P, 5000 + Cap);
        for I := 1 to 64 do
        begin
          Late[I] := 'x';
          while Length(Late[I]) < 30 * I do
            Late[I] := Late[I] + 'x';
        end;
      end;
      Seen := Seen + 1;
    end;
    writeln('freed in the loop: ', Seen, ' wrong ', Wrong);
  end;
  { room asked for is one block, exactly as large as needed }
  M := specialize TSlotMap<string>.Create(1000);
  writeln('room ', M.Capacity);
  M.Free;
end;

begin
  Basics;
  Reuse;
  Refs;
  Iteration;
  Strings;
  Chunks;
  Strays;
  Edges;
  Empty;
  Blocks;
  writeln('done');
end.
