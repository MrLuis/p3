{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's generic collections: TList<T>, TQueue<T>, TStack<T>,
  TDictionary<K, V>, and THashSet<T>.

    var Map := specialize TDictionary<string, Integer>.Create;
    Map.AddOrSetValue('one', 1);
    Map.AddOrSetValue('two', 2);
    for var P in Map do
      WriteLn(P.Key, '=', P.Value);

  TDictionary and THashSet use open addressing with linear probing and
  tombstones. Keys with a built-in hash (integer kinds, Char, Boolean,
  Double, string, Pointer) get O(1) average lookup; any other type falls
  back to linear scan using '='.

  Collections are not safe to share between threads without a lock.
  Needs --mode=objfpc. }
unit generics.collections;

{$H+}
{$modeswitch advancedrecords}

interface

{$IFNDEF P3_OBJFPC}
uses generics_collections_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

type
  ECollectionError = class(Exception);
  EKeyNotFound = class(ECollectionError);

  generic TGCArray<T> = array of T;

  generic TPair<K, V> = record
    Key: K;
    Value: V;
  end;

  generic TPairArray<K, V> = array of specialize TPair<K, V>;

  { ---- TList<T> ---- }

  generic TListEnum<T> = record
    Items: specialize TGCArray<T>;
    Count, Pos: Integer;
    function MoveNext: Boolean;
    function GetCurrent: T;
    property Current: T read GetCurrent;
  end;

  generic TList<T> = class
  private
    FItems: specialize TGCArray<T>;
    FCount: Integer;
    FBlank: T;
    procedure Grow(MinCap: Integer);
    function GetCapacity: Integer;
    procedure SetCapacity(NewCap: Integer);
    function GetItem(Index: Integer): T;
    procedure SetItem(Index: Integer; const Value: T);
  public
    constructor Create(Capacity: Integer = 0);
    function Add(const Item: T): Integer;
    procedure AddRange(const Items: array of T);
    procedure Insert(Index: Integer; const Item: T);
    procedure Delete(Index: Integer);
    function Remove(const Item: T): Integer;
    function Extract(Index: Integer): T;
    function IndexOf(const Item: T): Integer;
    function Contains(const Item: T): Boolean;
    procedure Clear;
    procedure TrimExcess;
    function First: T;
    function Last: T;
    function ToArray: specialize TGCArray<T>;
    function GetEnumerator: specialize TListEnum<T>;
    property Count: Integer read FCount;
    property Capacity: Integer read GetCapacity write SetCapacity;
    property Items[Index: Integer]: T read GetItem write SetItem; default;
  end;

  { ---- TQueue<T> ---- }

  generic TQueueEnum<T> = record
    Items: specialize TGCArray<T>;
    Head, Count, Pos: Integer;
    function MoveNext: Boolean;
    function GetCurrent: T;
    property Current: T read GetCurrent;
  end;

  generic TQueue<T> = class
  private
    FItems: specialize TGCArray<T>;
    FHead, FTail, FCount: Integer;
    FBlank: T;
    procedure Grow(MinCap: Integer);
    function GetCapacity: Integer;
  public
    constructor Create(Capacity: Integer = 0);
    procedure Enqueue(const Item: T);
    function Dequeue: T;
    function TryDequeue(out Item: T): Boolean;
    function Peek: T;
    function TryPeek(out Item: T): Boolean;
    procedure Clear;
    function ToArray: specialize TGCArray<T>;
    function GetEnumerator: specialize TQueueEnum<T>;
    property Count: Integer read FCount;
    property Capacity: Integer read GetCapacity;
  end;

  { ---- TStack<T> ---- }

  generic TStackEnum<T> = record
    Items: specialize TGCArray<T>;
    Pos: Integer;
    function MoveNext: Boolean;
    function GetCurrent: T;
    property Current: T read GetCurrent;
  end;

  generic TStack<T> = class
  private
    FItems: specialize TGCArray<T>;
    FCount: Integer;
    FBlank: T;
    procedure Grow(MinCap: Integer);
    function GetCapacity: Integer;
  public
    constructor Create(Capacity: Integer = 0);
    procedure Push(const Item: T);
    function Pop: T;
    function TryPop(out Item: T): Boolean;
    function Peek: T;
    function TryPeek(out Item: T): Boolean;
    procedure Clear;
    function ToArray: specialize TGCArray<T>;
    function GetEnumerator: specialize TStackEnum<T>;
    property Count: Integer read FCount;
    property Capacity: Integer read GetCapacity;
  end;

  { ---- TDictionary<K, V> ---- }

  generic TDictEnum<K, V> = record
    States: array of Byte;
    Keys: specialize TGCArray<K>;
    Values: specialize TGCArray<V>;
    Pos: Integer;
    function MoveNext: Boolean;
    function GetCurrent: specialize TPair<K, V>;
    property Current: specialize TPair<K, V> read GetCurrent;
  end;

  generic TDictionary<K, V> = class
  private
    FStates: array of Byte; { 0 = empty, 1 = occupied, 2 = tombstone }
    FHashes: array of Cardinal;
    FKeys: specialize TGCArray<K>;
    FValues: specialize TGCArray<V>;
    FCount, FUsed: Integer;
    FBlankK: K;
    FBlankV: V;
    procedure Rehash(NewCap: Integer);
    function FindSlot(const Key: K; H: Cardinal; Hashed: Boolean;
                      out InsertAt: Integer): Integer;
    function GetItem(const Key: K): V;
    procedure SetItem(const Key: K; const Value: V);
  public
    constructor Create(Capacity: Integer = 0);
    procedure Add(const Key: K; const Value: V);
    procedure AddOrSetValue(const Key: K; const Value: V);
    function Remove(const Key: K): Boolean;
    function ContainsKey(const Key: K): Boolean;
    function TryGetValue(const Key: K; out Value: V): Boolean;
    procedure Clear;
    function Keys: specialize TGCArray<K>;
    function Values: specialize TGCArray<V>;
    function ToArray: specialize TPairArray<K, V>;
    function GetEnumerator: specialize TDictEnum<K, V>;
    property Count: Integer read FCount;
    property Items[const Key: K]: V read GetItem write SetItem; default;
  end;

  { ---- THashSet<T> ---- }

  generic THashSetEnum<T> = record
    States: array of Byte;
    Items: specialize TGCArray<T>;
    Pos: Integer;
    function MoveNext: Boolean;
    function GetCurrent: T;
    property Current: T read GetCurrent;
  end;

  generic THashSet<T> = class
  private
    FStates: array of Byte; { 0 = empty, 1 = occupied, 2 = tombstone }
    FHashes: array of Cardinal;
    FItems: specialize TGCArray<T>;
    FCount, FUsed: Integer;
    FBlank: T;
    procedure Rehash(NewCap: Integer);
    function FindSlot(const Item: T; H: Cardinal; Hashed: Boolean;
                      out InsertAt: Integer): Integer;
  public
    constructor Create(Capacity: Integer = 0);
    function Add(const Item: T): Boolean;
    function Remove(const Item: T): Boolean;
    function Contains(const Item: T): Boolean;
    procedure Clear;
    function ToArray: specialize TGCArray<T>;
    function GetEnumerator: specialize THashSetEnum<T>;
    property Count: Integer read FCount;
  end;

{ Hashing helpers (public because the generic classes call them). }
function GCKeyHash(const X: Int64; out H: Cardinal): Boolean; overload;
function GCKeyHash(const X: QWord; out H: Cardinal): Boolean; overload;
function GCKeyHash(const X: Char; out H: Cardinal): Boolean; overload;
function GCKeyHash(const X: Boolean; out H: Cardinal): Boolean; overload;
function GCKeyHash(const X: Pointer; out H: Cardinal): Boolean; overload;
function GCKeyHash(const X: Double; out H: Cardinal): Boolean; overload;
function GCKeyHash(const X: string; out H: Cardinal): Boolean; overload;
function GCKeyHash(const X; out H: Cardinal): Boolean; overload;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

const
  SlotEmpty = 0;
  SlotFull = 1;
  SlotDeleted = 2;

{$Q-}{$R-}
function GCMix64(V: QWord): Cardinal;
begin
  V := (V xor (V shr 30)) * $BF58476D1CE4E5B9;
  V := (V xor (V shr 27)) * $94D049BB133111EB;
  V := V xor (V shr 31);
  Result := Cardinal(V and $FFFFFFFF);
end;

function GCKeyHash(const X: Int64; out H: Cardinal): Boolean; overload;
begin
  H := GCMix64(QWord(X));
  Result := True;
end;

function GCKeyHash(const X: QWord; out H: Cardinal): Boolean; overload;
begin
  H := GCMix64(X);
  Result := True;
end;

function GCKeyHash(const X: Char; out H: Cardinal): Boolean; overload;
begin
  H := GCMix64(Ord(X));
  Result := True;
end;

function GCKeyHash(const X: Boolean; out H: Cardinal): Boolean; overload;
begin
  H := GCMix64(Ord(X));
  Result := True;
end;

function GCKeyHash(const X: Pointer; out H: Cardinal): Boolean; overload;
begin
  H := GCMix64(PointerAddress(X));
  Result := True;
end;

function GCKeyHash(const X: Double; out H: Cardinal): Boolean; overload;
var
  Bits: QWord;
begin
  if X = 0 then
    Bits := 0
  else
    Bits := DoubleToBits(X);
  H := GCMix64(Bits);
  Result := True;
end;

function GCKeyHash(const X: string; out H: Cardinal): Boolean; overload;
var
  I: Integer;
  V: Cardinal;
begin
  V := 2166136261;
  for I := 1 to Length(X) do
    V := (V xor Cardinal(Ord(X[I]))) * 16777619;
  H := GCMix64(V);
  Result := True;
end;

function GCKeyHash(const X; out H: Cardinal): Boolean; overload;
begin
  H := 0;
  Result := False;
end;
{$Q+}{$R+}

function NextPow2(N: Integer): Integer;
begin
  Result := 16;
  while (Result < N) and (Result <= (High(Integer) div 2)) do
    Result := Result * 2;
end;

{ ---- TListEnum<T> ---- }

function TListEnum.MoveNext: Boolean;
begin
  Inc(Pos);
  Result := Pos < Count;
end;

function TListEnum.GetCurrent: T;
begin
  Result := Items[Pos];
end;

{ ---- TList<T> ---- }

constructor TList.Create(Capacity: Integer);
begin
  inherited Create;
  FCount := 0;
  if Capacity > 0 then
    SetLength(FItems, Capacity);
end;

procedure TList.Grow(MinCap: Integer);
var
  NewCap: Integer;
begin
  if MinCap <= Length(FItems) then
    exit;
  if Length(FItems) = 0 then
    NewCap := 8
  else if Length(FItems) > High(Integer) div 2 then
    NewCap := High(Integer)
  else
    NewCap := Length(FItems) * 2;
  if NewCap < MinCap then
    NewCap := MinCap;
  SetLength(FItems, NewCap);
end;

function TList.GetCapacity: Integer;
begin
  Result := Length(FItems);
end;

procedure TList.SetCapacity(NewCap: Integer);
begin
  if NewCap < FCount then
    raise ECollectionError.Create('TList capacity cannot be less than Count');
  if NewCap <> Length(FItems) then
    SetLength(FItems, NewCap);
end;

function TList.GetItem(Index: Integer): T;
begin
  if (Index < 0) or (Index >= FCount) then
    raise ECollectionError.Create('TList index out of bounds');
  Result := FItems[Index];
end;

procedure TList.SetItem(Index: Integer; const Value: T);
begin
  if (Index < 0) or (Index >= FCount) then
    raise ECollectionError.Create('TList index out of bounds');
  FItems[Index] := Value;
end;

function TList.Add(const Item: T): Integer;
begin
  if FCount = Length(FItems) then
    Grow(FCount + 1);
  FItems[FCount] := Item;
  Result := FCount;
  Inc(FCount);
end;

procedure TList.AddRange(const Items: array of T);
var
  I: Integer;
begin
  if Length(Items) = 0 then
    exit;
  Grow(FCount + Length(Items));
  for I := 0 to High(Items) do
  begin
    FItems[FCount] := Items[I];
    Inc(FCount);
  end;
end;

procedure TList.Insert(Index: Integer; const Item: T);
var
  I: Integer;
begin
  if (Index < 0) or (Index > FCount) then
    raise ECollectionError.Create('TList index out of bounds');
  if FCount = Length(FItems) then
    Grow(FCount + 1);
  for I := FCount downto Index + 1 do
    FItems[I] := FItems[I - 1];
  FItems[Index] := Item;
  Inc(FCount);
end;

procedure TList.Delete(Index: Integer);
var
  I: Integer;
begin
  if (Index < 0) or (Index >= FCount) then
    raise ECollectionError.Create('TList index out of bounds');
  Dec(FCount);
  for I := Index to FCount - 1 do
    FItems[I] := FItems[I + 1];
  FItems[FCount] := FBlank;
end;

function TList.Remove(const Item: T): Integer;
begin
  Result := IndexOf(Item);
  if Result >= 0 then
    Delete(Result);
end;

function TList.Extract(Index: Integer): T;
begin
  if (Index < 0) or (Index >= FCount) then
    raise ECollectionError.Create('TList index out of bounds');
  Result := FItems[Index];
  Delete(Index);
end;

function TList.IndexOf(const Item: T): Integer;
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    if FItems[I] = Item then
      exit(I);
  Result := -1;
end;

function TList.Contains(const Item: T): Boolean;
begin
  Result := IndexOf(Item) >= 0;
end;

procedure TList.Clear;
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    FItems[I] := FBlank;
  FCount := 0;
end;

procedure TList.TrimExcess;
begin
  SetLength(FItems, FCount);
end;

function TList.First: T;
begin
  if FCount = 0 then
    raise ECollectionError.Create('TList is empty');
  Result := FItems[0];
end;

function TList.Last: T;
begin
  if FCount = 0 then
    raise ECollectionError.Create('TList is empty');
  Result := FItems[FCount - 1];
end;

function TList.ToArray: specialize TGCArray<T>;
var
  I: Integer;
begin
  SetLength(Result, FCount);
  for I := 0 to FCount - 1 do
    Result[I] := FItems[I];
end;

function TList.GetEnumerator: specialize TListEnum<T>;
begin
  Result.Items := FItems;
  Result.Count := FCount;
  Result.Pos := -1;
end;

{ ---- TQueueEnum<T> ---- }

function TQueueEnum.MoveNext: Boolean;
begin
  Inc(Pos);
  Result := Pos < Count;
end;

function TQueueEnum.GetCurrent: T;
begin
  Result := Items[(Head + Pos) mod Length(Items)];
end;

{ ---- TQueue<T> ---- }

constructor TQueue.Create(Capacity: Integer);
begin
  inherited Create;
  FHead := 0;
  FTail := 0;
  FCount := 0;
  if Capacity > 0 then
    SetLength(FItems, Capacity);
end;

procedure TQueue.Grow(MinCap: Integer);
var
  OldCap, NewCap, I: Integer;
  NewItems: specialize TGCArray<T>;
begin
  OldCap := Length(FItems);
  if MinCap <= OldCap then
    exit;
  if OldCap = 0 then
    NewCap := 8
  else if OldCap > High(Integer) div 2 then
    NewCap := High(Integer)
  else
    NewCap := OldCap * 2;
  if NewCap < MinCap then
    NewCap := MinCap;
  SetLength(NewItems, NewCap);
  for I := 0 to FCount - 1 do
    NewItems[I] := FItems[(FHead + I) mod OldCap];
  FItems := NewItems;
  FHead := 0;
  FTail := FCount;
end;

function TQueue.GetCapacity: Integer;
begin
  Result := Length(FItems);
end;

procedure TQueue.Enqueue(const Item: T);
begin
  if FCount = Length(FItems) then
    Grow(FCount + 1);
  FItems[FTail] := Item;
  FTail := (FTail + 1) mod Length(FItems);
  Inc(FCount);
end;

function TQueue.Dequeue: T;
begin
  if FCount = 0 then
    raise ECollectionError.Create('TQueue is empty');
  Result := FItems[FHead];
  FItems[FHead] := FBlank;
  FHead := (FHead + 1) mod Length(FItems);
  Dec(FCount);
end;

function TQueue.TryDequeue(out Item: T): Boolean;
begin
  if FCount = 0 then
  begin
    Item := FBlank;
    exit(False);
  end;
  Item := Dequeue;
  Result := True;
end;

function TQueue.Peek: T;
begin
  if FCount = 0 then
    raise ECollectionError.Create('TQueue is empty');
  Result := FItems[FHead];
end;

function TQueue.TryPeek(out Item: T): Boolean;
begin
  if FCount = 0 then
  begin
    Item := FBlank;
    exit(False);
  end;
  Item := FItems[FHead];
  Result := True;
end;

procedure TQueue.Clear;
var
  I, Cap: Integer;
begin
  Cap := Length(FItems);
  for I := 0 to FCount - 1 do
    FItems[(FHead + I) mod Cap] := FBlank;
  FHead := 0;
  FTail := 0;
  FCount := 0;
end;

function TQueue.ToArray: specialize TGCArray<T>;
var
  I, Cap: Integer;
begin
  SetLength(Result, FCount);
  Cap := Length(FItems);
  for I := 0 to FCount - 1 do
    Result[I] := FItems[(FHead + I) mod Cap];
end;

function TQueue.GetEnumerator: specialize TQueueEnum<T>;
begin
  Result.Items := FItems;
  Result.Head := FHead;
  Result.Count := FCount;
  Result.Pos := -1;
end;

{ ---- TStackEnum<T> ---- }

function TStackEnum.MoveNext: Boolean;
begin
  Dec(Pos);
  Result := Pos >= 0;
end;

function TStackEnum.GetCurrent: T;
begin
  Result := Items[Pos];
end;

{ ---- TStack<T> ---- }

constructor TStack.Create(Capacity: Integer);
begin
  inherited Create;
  FCount := 0;
  if Capacity > 0 then
    SetLength(FItems, Capacity);
end;

procedure TStack.Grow(MinCap: Integer);
var
  NewCap: Integer;
begin
  if MinCap <= Length(FItems) then
    exit;
  if Length(FItems) = 0 then
    NewCap := 8
  else if Length(FItems) > High(Integer) div 2 then
    NewCap := High(Integer)
  else
    NewCap := Length(FItems) * 2;
  if NewCap < MinCap then
    NewCap := MinCap;
  SetLength(FItems, NewCap);
end;

function TStack.GetCapacity: Integer;
begin
  Result := Length(FItems);
end;

procedure TStack.Push(const Item: T);
begin
  if FCount = Length(FItems) then
    Grow(FCount + 1);
  FItems[FCount] := Item;
  Inc(FCount);
end;

function TStack.Pop: T;
begin
  if FCount = 0 then
    raise ECollectionError.Create('TStack is empty');
  Dec(FCount);
  Result := FItems[FCount];
  FItems[FCount] := FBlank;
end;

function TStack.TryPop(out Item: T): Boolean;
begin
  if FCount = 0 then
  begin
    Item := FBlank;
    exit(False);
  end;
  Item := Pop;
  Result := True;
end;

function TStack.Peek: T;
begin
  if FCount = 0 then
    raise ECollectionError.Create('TStack is empty');
  Result := FItems[FCount - 1];
end;

function TStack.TryPeek(out Item: T): Boolean;
begin
  if FCount = 0 then
  begin
    Item := FBlank;
    exit(False);
  end;
  Item := FItems[FCount - 1];
  Result := True;
end;

procedure TStack.Clear;
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    FItems[I] := FBlank;
  FCount := 0;
end;

function TStack.ToArray: specialize TGCArray<T>;
var
  I: Integer;
begin
  SetLength(Result, FCount);
  for I := 0 to FCount - 1 do
    Result[I] := FItems[FCount - 1 - I];
end;

function TStack.GetEnumerator: specialize TStackEnum<T>;
begin
  Result.Items := FItems;
  Result.Pos := FCount;
end;

{ ---- TDictEnum<K, V> ---- }

function TDictEnum.MoveNext: Boolean;
begin
  Inc(Pos);
  while (Pos < Length(States)) and (States[Pos] <> SlotFull) do
    Inc(Pos);
  Result := Pos < Length(States);
end;

function TDictEnum.GetCurrent: specialize TPair<K, V>;
begin
  Result.Key := Keys[Pos];
  Result.Value := Values[Pos];
end;

{ ---- TDictionary<K, V> ---- }

constructor TDictionary.Create(Capacity: Integer);
begin
  inherited Create;
  FCount := 0;
  FUsed := 0;
  if Capacity > 0 then
    Rehash(NextPow2(Capacity * 2));
end;

procedure TDictionary.Rehash(NewCap: Integer);
var
  OldStates: array of Byte;
  OldHashes: array of Cardinal;
  OldKeys: specialize TGCArray<K>;
  OldValues: specialize TGCArray<V>;
  I, Slot, Mask: Integer;
  H: Cardinal;
  Hashed: Boolean;
begin
  OldStates := FStates;
  OldHashes := FHashes;
  OldKeys := FKeys;
  OldValues := FValues;

  FStates := nil;
  FHashes := nil;
  FKeys := nil;
  FValues := nil;
  SetLength(FStates, NewCap);
  SetLength(FHashes, NewCap);
  SetLength(FKeys, NewCap);
  SetLength(FValues, NewCap);
  FCount := 0;
  FUsed := 0;
  Mask := NewCap - 1;

  for I := 0 to High(OldStates) do
  begin
    if OldStates[I] <> SlotFull then
      continue;
    H := OldHashes[I];
    Hashed := GCKeyHash(OldKeys[I], H);
    if Hashed then
    begin
      Slot := Integer(H and Cardinal(Mask));
      while FStates[Slot] = SlotFull do
        Slot := (Slot + 1) and Mask;
    end
    else
    begin
      Slot := FCount;
      while FStates[Slot] = SlotFull do
        Slot := (Slot + 1) and Mask;
    end;
    FStates[Slot] := SlotFull;
    FHashes[Slot] := H;
    FKeys[Slot] := OldKeys[I];
    FValues[Slot] := OldValues[I];
    Inc(FCount);
    Inc(FUsed);
  end;
end;

function TDictionary.FindSlot(const Key: K; H: Cardinal; Hashed: Boolean;
                              out InsertAt: Integer): Integer;
var
  Cap, Mask, Slot, FirstDeleted, I: Integer;
begin
  InsertAt := -1;
  Cap := Length(FStates);
  if Cap = 0 then
    exit(-1);
  if Hashed then
  begin
    Mask := Cap - 1;
    Slot := Integer(H and Cardinal(Mask));
    FirstDeleted := -1;
    for I := 0 to Cap - 1 do
    begin
      if FStates[Slot] = SlotEmpty then
      begin
        if FirstDeleted >= 0 then
          InsertAt := FirstDeleted
        else
          InsertAt := Slot;
        exit(-1);
      end
      else if FStates[Slot] = SlotFull then
      begin
        if (FHashes[Slot] = H) and (FKeys[Slot] = Key) then
          exit(Slot);
      end
      else if FirstDeleted < 0 then
        FirstDeleted := Slot;
      Slot := (Slot + 1) and Mask;
    end;
    InsertAt := FirstDeleted;
    Result := -1;
  end
  else
  begin
    FirstDeleted := -1;
    for Slot := 0 to Cap - 1 do
    begin
      if FStates[Slot] = SlotFull then
      begin
        if FKeys[Slot] = Key then
          exit(Slot);
      end
      else if FirstDeleted < 0 then
        FirstDeleted := Slot;
    end;
    InsertAt := FirstDeleted;
    Result := -1;
  end;
end;

procedure TDictionary.Add(const Key: K; const Value: V);
var
  H: Cardinal;
  Hashed: Boolean;
  Idx, InsertAt: Integer;
begin
  Hashed := GCKeyHash(Key, H);
  if (Length(FStates) = 0) or (2 * (FUsed + 1) > Length(FStates)) then
  begin
    if Length(FStates) = 0 then
      Rehash(16)
    else if 2 * (FCount + 1) > Length(FStates) then
      Rehash(Length(FStates) * 2)
    else
      Rehash(Length(FStates));
  end;
  Idx := FindSlot(Key, H, Hashed, InsertAt);
  if Idx >= 0 then
    raise ECollectionError.Create('TDictionary duplicate key');
  if FStates[InsertAt] = SlotEmpty then
    Inc(FUsed);
  FStates[InsertAt] := SlotFull;
  FHashes[InsertAt] := H;
  FKeys[InsertAt] := Key;
  FValues[InsertAt] := Value;
  Inc(FCount);
end;

procedure TDictionary.AddOrSetValue(const Key: K; const Value: V);
var
  H: Cardinal;
  Hashed: Boolean;
  Idx, InsertAt: Integer;
begin
  Hashed := GCKeyHash(Key, H);
  if (Length(FStates) = 0) or (2 * (FUsed + 1) > Length(FStates)) then
  begin
    if Length(FStates) = 0 then
      Rehash(16)
    else if 2 * (FCount + 1) > Length(FStates) then
      Rehash(Length(FStates) * 2)
    else
      Rehash(Length(FStates));
  end;
  Idx := FindSlot(Key, H, Hashed, InsertAt);
  if Idx >= 0 then
  begin
    FValues[Idx] := Value;
    exit;
  end;
  if FStates[InsertAt] = SlotEmpty then
    Inc(FUsed);
  FStates[InsertAt] := SlotFull;
  FHashes[InsertAt] := H;
  FKeys[InsertAt] := Key;
  FValues[InsertAt] := Value;
  Inc(FCount);
end;

function TDictionary.Remove(const Key: K): Boolean;
var
  H: Cardinal;
  Hashed: Boolean;
  Idx, InsertAt: Integer;
begin
  Hashed := GCKeyHash(Key, H);
  Idx := FindSlot(Key, H, Hashed, InsertAt);
  if Idx < 0 then
    exit(False);
  FStates[Idx] := SlotDeleted;
  FKeys[Idx] := FBlankK;
  FValues[Idx] := FBlankV;
  Dec(FCount);
  Result := True;
end;

function TDictionary.ContainsKey(const Key: K): Boolean;
var
  H: Cardinal;
  Hashed: Boolean;
  InsertAt: Integer;
begin
  Hashed := GCKeyHash(Key, H);
  Result := FindSlot(Key, H, Hashed, InsertAt) >= 0;
end;

function TDictionary.TryGetValue(const Key: K; out Value: V): Boolean;
var
  H: Cardinal;
  Hashed: Boolean;
  Idx, InsertAt: Integer;
begin
  Hashed := GCKeyHash(Key, H);
  Idx := FindSlot(Key, H, Hashed, InsertAt);
  if Idx < 0 then
  begin
    Value := FBlankV;
    exit(False);
  end;
  Value := FValues[Idx];
  Result := True;
end;

function TDictionary.GetItem(const Key: K): V;
begin
  if not TryGetValue(Key, Result) then
    raise EKeyNotFound.Create('TDictionary key not found');
end;

procedure TDictionary.SetItem(const Key: K; const Value: V);
begin
  AddOrSetValue(Key, Value);
end;

procedure TDictionary.Clear;
var
  I: Integer;
begin
  for I := 0 to High(FStates) do
  begin
    FStates[I] := SlotEmpty;
    FHashes[I] := 0;
    FKeys[I] := FBlankK;
    FValues[I] := FBlankV;
  end;
  FCount := 0;
  FUsed := 0;
end;

function TDictionary.Keys: specialize TGCArray<K>;
var
  I, N: Integer;
begin
  SetLength(Result, FCount);
  N := 0;
  for I := 0 to High(FStates) do
    if FStates[I] = SlotFull then
    begin
      Result[N] := FKeys[I];
      Inc(N);
    end;
end;

function TDictionary.Values: specialize TGCArray<V>;
var
  I, N: Integer;
begin
  SetLength(Result, FCount);
  N := 0;
  for I := 0 to High(FStates) do
    if FStates[I] = SlotFull then
    begin
      Result[N] := FValues[I];
      Inc(N);
    end;
end;

function TDictionary.ToArray: specialize TPairArray<K, V>;
var
  I, N: Integer;
begin
  SetLength(Result, FCount);
  N := 0;
  for I := 0 to High(FStates) do
    if FStates[I] = SlotFull then
    begin
      Result[N].Key := FKeys[I];
      Result[N].Value := FValues[I];
      Inc(N);
    end;
end;

function TDictionary.GetEnumerator: specialize TDictEnum<K, V>;
begin
  Result.States := FStates;
  Result.Keys := FKeys;
  Result.Values := FValues;
  Result.Pos := -1;
end;

{ ---- THashSetEnum<T> ---- }

function THashSetEnum.MoveNext: Boolean;
begin
  Inc(Pos);
  while (Pos < Length(States)) and (States[Pos] <> SlotFull) do
    Inc(Pos);
  Result := Pos < Length(States);
end;

function THashSetEnum.GetCurrent: T;
begin
  Result := Items[Pos];
end;

{ ---- THashSet<T> ---- }

constructor THashSet.Create(Capacity: Integer);
begin
  inherited Create;
  FCount := 0;
  FUsed := 0;
  if Capacity > 0 then
    Rehash(NextPow2(Capacity * 2));
end;

procedure THashSet.Rehash(NewCap: Integer);
var
  OldStates: array of Byte;
  OldHashes: array of Cardinal;
  OldItems: specialize TGCArray<T>;
  I, Slot, Mask: Integer;
  H: Cardinal;
  Hashed: Boolean;
begin
  OldStates := FStates;
  OldHashes := FHashes;
  OldItems := FItems;

  FStates := nil;
  FHashes := nil;
  FItems := nil;
  SetLength(FStates, NewCap);
  SetLength(FHashes, NewCap);
  SetLength(FItems, NewCap);
  FCount := 0;
  FUsed := 0;
  Mask := NewCap - 1;

  for I := 0 to High(OldStates) do
  begin
    if OldStates[I] <> SlotFull then
      continue;
    H := OldHashes[I];
    Hashed := GCKeyHash(OldItems[I], H);
    if Hashed then
    begin
      Slot := Integer(H and Cardinal(Mask));
      while FStates[Slot] = SlotFull do
        Slot := (Slot + 1) and Mask;
    end
    else
    begin
      Slot := FCount;
      while FStates[Slot] = SlotFull do
        Slot := (Slot + 1) and Mask;
    end;
    FStates[Slot] := SlotFull;
    FHashes[Slot] := H;
    FItems[Slot] := OldItems[I];
    Inc(FCount);
    Inc(FUsed);
  end;
end;

function THashSet.FindSlot(const Item: T; H: Cardinal; Hashed: Boolean;
                           out InsertAt: Integer): Integer;
var
  Cap, Mask, Slot, FirstDeleted, I: Integer;
begin
  InsertAt := -1;
  Cap := Length(FStates);
  if Cap = 0 then
    exit(-1);
  if Hashed then
  begin
    Mask := Cap - 1;
    Slot := Integer(H and Cardinal(Mask));
    FirstDeleted := -1;
    for I := 0 to Cap - 1 do
    begin
      if FStates[Slot] = SlotEmpty then
      begin
        if FirstDeleted >= 0 then
          InsertAt := FirstDeleted
        else
          InsertAt := Slot;
        exit(-1);
      end
      else if FStates[Slot] = SlotFull then
      begin
        if (FHashes[Slot] = H) and (FItems[Slot] = Item) then
          exit(Slot);
      end
      else if FirstDeleted < 0 then
        FirstDeleted := Slot;
      Slot := (Slot + 1) and Mask;
    end;
    InsertAt := FirstDeleted;
    Result := -1;
  end
  else
  begin
    FirstDeleted := -1;
    for Slot := 0 to Cap - 1 do
    begin
      if FStates[Slot] = SlotFull then
      begin
        if FItems[Slot] = Item then
          exit(Slot);
      end
      else if FirstDeleted < 0 then
        FirstDeleted := Slot;
    end;
    InsertAt := FirstDeleted;
    Result := -1;
  end;
end;

function THashSet.Add(const Item: T): Boolean;
var
  H: Cardinal;
  Hashed: Boolean;
  Idx, InsertAt: Integer;
begin
  Hashed := GCKeyHash(Item, H);
  if (Length(FStates) = 0) or (2 * (FUsed + 1) > Length(FStates)) then
  begin
    if Length(FStates) = 0 then
      Rehash(16)
    else if 2 * (FCount + 1) > Length(FStates) then
      Rehash(Length(FStates) * 2)
    else
      Rehash(Length(FStates));
  end;
  Idx := FindSlot(Item, H, Hashed, InsertAt);
  if Idx >= 0 then
    exit(False);
  if FStates[InsertAt] = SlotEmpty then
    Inc(FUsed);
  FStates[InsertAt] := SlotFull;
  FHashes[InsertAt] := H;
  FItems[InsertAt] := Item;
  Inc(FCount);
  Result := True;
end;

function THashSet.Remove(const Item: T): Boolean;
var
  H: Cardinal;
  Hashed: Boolean;
  Idx, InsertAt: Integer;
begin
  Hashed := GCKeyHash(Item, H);
  Idx := FindSlot(Item, H, Hashed, InsertAt);
  if Idx < 0 then
    exit(False);
  FStates[Idx] := SlotDeleted;
  FItems[Idx] := FBlank;
  Dec(FCount);
  Result := True;
end;

function THashSet.Contains(const Item: T): Boolean;
var
  H: Cardinal;
  Hashed: Boolean;
  InsertAt: Integer;
begin
  Hashed := GCKeyHash(Item, H);
  Result := FindSlot(Item, H, Hashed, InsertAt) >= 0;
end;

procedure THashSet.Clear;
var
  I: Integer;
begin
  for I := 0 to High(FStates) do
  begin
    FStates[I] := SlotEmpty;
    FHashes[I] := 0;
    FItems[I] := FBlank;
  end;
  FCount := 0;
  FUsed := 0;
end;

function THashSet.ToArray: specialize TGCArray<T>;
var
  I, N: Integer;
begin
  SetLength(Result, FCount);
  N := 0;
  for I := 0 to High(FStates) do
    if FStates[I] = SlotFull then
    begin
      Result[N] := FItems[I];
      Inc(N);
    end;
end;

function THashSet.GetEnumerator: specialize THashSetEnum<T>;
begin
  Result.States := FStates;
  Result.Items := FItems;
  Result.Pos := -1;
end;

{$ENDIF}

end.
