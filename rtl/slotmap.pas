{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's SlotMap: a collection that hands out a key (a handle) for each value
  put in, and checks it when the value is asked for again. Removing a value
  does not leave its key pointing at whatever takes its place: the key of a
  removed value stays dead, even when its slot is used again.

    var Enemies := specialize TSlotMap<TEnemy>.Create;
    var Boss := Enemies.Insert(NewEnemy('boss'));
    Enemies.Remove(Boss);
    Enemies.Contains(Boss);             // False: no dangling handle
    var Next := Enemies.Insert(...);    // reuses the slot, not the key

  Insert, Remove and lookup by key take constant time, and nothing moves
  when values come and go, so a key (or a Ref pointer) outlives the
  insertions and removals of other values: the slots are kept in chunks of a
  fixed size, and a map that grows adds chunks and leaves the others where
  they are: half as many slots again, a quarter from 256 on. Slots of removed
  values are reused, last removed first; the iteration (for-in, Keys) goes
  over the slots in order and skips the empty ones.

  A key is an index and a generation. A slot's generation is odd while it
  holds a value and even while it is empty, and goes up with every insertion
  and removal, so a key only matches the value it was made for. A slot whose
  generation has no room to go up again (after 2 billion reuses) is retired,
  not reused (it keeps the even generation SlotRetired, which no empty slot
  that is still in use has). The key of no value, SlotKeyNone, is never valid. A key is
  valid only in the map that made it: the map does not know another's.

  A map is not safe to share between threads without a lock. Needs
  --mode=objfpc. }
unit slotmap;

{$H+}
{$modeswitch advancedrecords}

interface

{$IFNDEF P3_OBJFPC}
uses slotmap_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

type
  { A key that no value (anymore) has. }
  ESlotKey = class(Exception);

  { The handle of a value in a TSlotMap. Plain data: copy it, compare it,
    keep it in records and arrays. }
  TSlotKey = record
    Index: Integer;
    Generation: Cardinal;
  end;
  TSlotKeys = array of TSlotKey;

  { A slot: its value, the generation (odd: it holds a value; even: it is
    empty) and, when empty, the next empty slot (+ 1; 0: none). One record, so
    the three are in one place of memory. }
  generic TSlot<T> = record
    Value: T;
    Gen: Cardinal;
    Next: Integer;
  end;

  generic TSlotPtr<T> = ^T;

  { for V in Map do ...: the values, in slot order. It goes over the slots
    used when it begins: removing values in the loop is fine (one not reached
    yet is not given), but a value inserted in it may or may not be given, and
    the map must not be cleared. Keys is the copy to go through when in
    doubt. }
  generic TSlotEnum<T> = record
    First: array of specialize TSlot<T>;  { these two keep the chunks alive }
    Blocks: array of array of specialize TSlot<T>;
    Chunks: array of specialize TSlotPtr<specialize TSlot<T>>;
    Used, Pos: Integer;
    function MoveNext: Boolean;
    function GetCurrent: T;
    property Current: T read GetCurrent;
  end;

  generic TSlotMap<T> = class
  private
    { slot I is FChunks[I shr SlotShift][I and SlotMask]: a chunk is
      SlotChunk slots side by side in a block, which has room for one chunk
      or for many and is never resized. The first block has a field of its
      own, so that a map with a few values has no list of blocks }
    FFirst: array of specialize TSlot<T>;
    FBlocks: array of array of specialize TSlot<T>;
    FChunks: array of specialize TSlotPtr<specialize TSlot<T>>;
    { the first empty slot (+ 1; 0: none), the slots used, the values held }
    FFree, FUsed, FCount: Integer;
    FBlank: T;
    function Live(const Key: TSlotKey): Boolean;
    procedure Grow(MinCap: Integer);
    function GetItem(const Key: TSlotKey): T;
    procedure SetItem(const Key: TSlotKey; const Value: T);
  public
    { Room for Capacity values before the map has to grow. }
    constructor Create(Capacity: Integer = 0);
    { The key of the value, which is now in the map. }
    function Insert(const Value: T): TSlotKey;
    { Take a value out: False if the key has none (it was removed, or is
      not from this map). }
    function Remove(const Key: TSlotKey): Boolean;
    function TryRemove(const Key: TSlotKey; out Value: T): Boolean;
    function Contains(const Key: TSlotKey): Boolean;
    { The value of a key: False (and a default Value) if it has none. }
    function TryGet(const Key: TSlotKey; out Value: T): Boolean;
    { Map[Key]: raises ESlotKey for a key that has no value. }
    property Items[const Key: TSlotKey]: T read GetItem write SetItem; default;
    { A pointer to the value inside the map, to change it where it is (a
      record's field, say): nil for a key without a value. It stays valid
      until that value is removed or the map is cleared, even when other
      values are added. }
    function Ref(const Key: TSlotKey): specialize TSlotPtr<T>;
    { Remove every value (their keys all become dead) and keep the room. }
    procedure Clear;
    { The keys of the values, in slot order: a copy, so the map may change
      while it is gone through. }
    function Keys: TSlotKeys;
    function GetEnumerator: specialize TSlotEnum<T>;
    property Count: Integer read FCount;
    { The values the map has room for without growing. }
    function Capacity: Integer;
  end;

const
  SlotKeyNone: TSlotKey = (Index: 0; Generation: 0);

{ A key is a plain record: these are for the comparisons. }
function SlotKeyEq(const A, B: TSlotKey): Boolean;
function SlotKeyIsNone(const K: TSlotKey): Boolean;
{ For logs: 'index:generation', or 'none'. }
function SlotKeyStr(const K: TSlotKey): string;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

const
  { The slots of a chunk (a power of two). A map that holds anything has at
    least one chunk, so a larger one costs every small map memory. }
  SlotShift = 3;
  SlotChunk = 1 shl SlotShift;
  SlotMask = SlotChunk - 1;
  { the chunks from which a map grows by a quarter, not by half }
  SlotLarge = 32;
  { the generation of a slot that is never used again }
  SlotRetired = Cardinal($FFFFFFFE);

function SlotKeyEq(const A, B: TSlotKey): Boolean;
begin
  Result := (A.Index = B.Index) and (A.Generation = B.Generation);
end;

function SlotKeyIsNone(const K: TSlotKey): Boolean;
begin
  Result := K.Generation = 0;
end;

function SlotKeyStr(const K: TSlotKey): string;
begin
  if K.Generation = 0 then
    Result := 'none'
  else
    Result := IntToStr(K.Index) + ':' + IntToStr(K.Generation);
end;

{ The failure of Map[Key], out of its way: the routine has no string to build
  and no exception to raise on its way to the value. }
procedure NoValue(const Key: TSlotKey);
begin
  raise ESlotKey.Create('slot map: no value for key ' + SlotKeyStr(Key));
end;

constructor TSlotMap.Create(Capacity: Integer);
begin
  if Capacity > 0 then
    Grow(Capacity);
end;

{ Out of line: SetLength, expanded in Insert, made it too big to be expanded
  in its callers. Only the lists of blocks and chunks are reallocated: the
  blocks, and so the slots, stay where they are. A block is half of the slots
  there are, a quarter from 256 on, and at least one chunk: filling a map is
  then not mostly allocating. }
[NoInline]
procedure TSlotMap.Grow(MinCap: Integer);
var
  Old, More, Extra, Slots, I: Integer;
  Block: specialize TSlotPtr<specialize TSlot<T>>;
begin
  Old := Length(FChunks);
  if MinCap <= Old * SlotChunk then
    exit;
  More := (MinCap - 1) div SlotChunk + 1 - Old;
  Extra := Old div 4;
  if Old < SlotLarge then
    Extra := Old div 2;
  { (never more than MaxInt slots because of the extra ones) }
  if Extra > MaxInt div SlotChunk - Old then
    Extra := MaxInt div SlotChunk - Old;
  if Extra > More then
    More := Extra;
  { (this is where a map of more than MaxInt slots is stopped) }
  Slots := (Old + More) * SlotChunk;
  unsafe
    if Old = 0 then
    begin
      SetLength(FFirst, Slots);
      Block := @FFirst[0];
    end
    else
    begin
      I := Length(FBlocks);
      SetLength(FBlocks, I + 1);
      SetLength(FBlocks[I], More * SlotChunk);
      Block := @FBlocks[I][0];
    end;
    SetLength(FChunks, Old + More);
    for I := 0 to More - 1 do
      FChunks[Old + I] := @Block[I * SlotChunk];
  end;
end;

function TSlotMap.Capacity: Integer;
begin
  Result := Length(FChunks) * SlotChunk;
end;

{ The routines below run without range and overflow checks: the invariants of
  the map make them dead.
  - Each index is proved in range here, not by the check: a key is used only
    after Live (an index within 0..FUsed - 1), FUsed never goes over the
    slots of the chunks (Insert grows them first), a free-list link is a slot
    used, and the enumerator's Used goes with the chunks it holds.
  - Grow counts the slots with its checks on, so no map has more than MaxInt
    of them: FUsed + 1 and FCount + 1 (FCount is at most FUsed) do not wrap.
    A generation goes up from an even number below SlotRetired (Insert), or
    from an odd one (Remove), and a slot that reaches SlotRetired is never
    used again, so none goes over $FFFFFFFE.
  Without the overflow checks Insert is small enough to be expanded in its
  callers, which is most of what they cost. }
{$push}
{$R-,Q-}

{ A key is live when its slot is in range and holds the value of its
  generation (the key's is odd, or it is none: then it matches no slot).
  One compare for the range: FUsed is never negative, and a negative index is,
  as a Cardinal, larger than any FUsed. }
function TSlotMap.Live(const Key: TSlotKey): Boolean;
begin
  unsafe
    Result := (Cardinal(Key.Index) < Cardinal(FUsed)) and
              (FChunks[Key.Index shr SlotShift][Key.Index and SlotMask].Gen =
               Key.Generation) and
              ((Key.Generation and 1) = 1);
  end;
end;

function TSlotMap.Insert(const Value: T): TSlotKey; inline;
var
  I: Integer;
begin
  if FFree <> 0 then
  begin
    I := FFree - 1;
    unsafe
      FFree := FChunks[I shr SlotShift][I and SlotMask].Next;
    end;
  end
  else
  begin
    { the slots used fill whole chunks, or the next one is there already }
    if FUsed and SlotMask = 0 then
      Grow(FUsed + 1);
    I := FUsed;
    FUsed := FUsed + 1;
  end;
  unsafe
    var S: specialize TSlotPtr<specialize TSlot<T>> := @FChunks[I shr SlotShift][I and SlotMask];
    S^.Gen := S^.Gen + 1;
    S^.Value := Value;
    Result.Generation := S^.Gen;
  end;
  FCount := FCount + 1;
  Result.Index := I;
end;

function TSlotMap.TryRemove(const Key: TSlotKey; out Value: T): Boolean;
var
  I: Integer;
begin
  if not Live(Key) then
  begin
    Value := FBlank;
    exit(False);
  end;
  I := Key.Index;
  unsafe
    var S: specialize TSlotPtr<specialize TSlot<T>> := @FChunks[I shr SlotShift][I and SlotMask];
    Value := S^.Value;
    S^.Value := FBlank;
    { odd to even; the slot is retired when that is the last even one }
    S^.Gen := S^.Gen + 1;
    if S^.Gen <> SlotRetired then
    begin
      S^.Next := FFree;
      FFree := I + 1;
    end;
  end;
  FCount := FCount - 1;
  Result := True;
end;

function TSlotMap.Remove(const Key: TSlotKey): Boolean;
var
  Old: T;
begin
  Result := TryRemove(Key, Old);
end;

function TSlotMap.Contains(const Key: TSlotKey): Boolean;
begin
  Result := Live(Key);
end;

function TSlotMap.TryGet(const Key: TSlotKey; out Value: T): Boolean;
begin
  if Live(Key) then
  begin
    unsafe
      Value := FChunks[Key.Index shr SlotShift][Key.Index and SlotMask].Value;
    end;
    Result := True;
  end
  else
  begin
    Value := FBlank;
    Result := False;
  end;
end;

function TSlotMap.GetItem(const Key: TSlotKey): T;
begin
  if not Live(Key) then
    NoValue(Key);
  unsafe
    Result := FChunks[Key.Index shr SlotShift][Key.Index and SlotMask].Value;
  end;
end;

procedure TSlotMap.SetItem(const Key: TSlotKey; const Value: T);
begin
  if not Live(Key) then
    NoValue(Key);
  unsafe
    FChunks[Key.Index shr SlotShift][Key.Index and SlotMask].Value := Value;
  end;
end;

function TSlotMap.Ref(const Key: TSlotKey): specialize TSlotPtr<T>;
begin
  if not Live(Key) then
    exit(nil);
  unsafe
    Result := @FChunks[Key.Index shr SlotShift][Key.Index and SlotMask].Value;
  end;
end;

procedure TSlotMap.Clear;
var
  I: Integer;
begin
  { every value goes: its slot is empty (even generation) and reusable }
  FFree := 0;
  for I := FUsed - 1 downto 0 do
  begin
    unsafe
      var S: specialize TSlotPtr<specialize TSlot<T>> := @FChunks[I shr SlotShift][I and SlotMask];
      if (S^.Gen and 1) = 1 then
      begin
        S^.Value := FBlank;
        S^.Gen := S^.Gen + 1;
      end;
      if S^.Gen <> SlotRetired then
      begin
        S^.Next := FFree;
        FFree := I + 1;
      end;
    end;
  end;
  FCount := 0;
end;

function TSlotMap.Keys: TSlotKeys;
var
  I, N: Integer;
begin
  Result := nil;
  SetLength(Result, FCount);
  N := 0;
  for I := 0 to FUsed - 1 do
    unsafe
      var S: specialize TSlotPtr<specialize TSlot<T>> := @FChunks[I shr SlotShift][I and SlotMask];
      if (S^.Gen and 1) = 1 then
      begin
        Result[N].Index := I;
        Result[N].Generation := S^.Gen;
        N := N + 1;
      end;
    end;
end;

function TSlotMap.GetEnumerator: specialize TSlotEnum<T>;
begin
  Result.First := FFirst;
  Result.Blocks := FBlocks;
  Result.Chunks := FChunks;
  Result.Used := FUsed;
  Result.Pos := -1;
end;

function TSlotEnum.MoveNext: Boolean;
begin
  Pos := Pos + 1;
  while Pos < Used do
  begin
    unsafe
      if (Chunks[Pos shr SlotShift][Pos and SlotMask].Gen and 1) = 1 then
        exit(True);
    end;
    Pos := Pos + 1;
  end;
  Result := False;
end;

function TSlotEnum.GetCurrent: T;
begin
  unsafe
    Result := Chunks[Pos shr SlotShift][Pos and SlotMask].Value;
  end;
end;

{$pop}

{$ENDIF}

end.
