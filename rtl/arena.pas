{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's arena: many small blocks taken from a few large ones and given back
  all at once.

    var A: TArena owned := TArena.Create;
    Node := specialize ArenaNew<PNode>(A);
    Buffer := A.Alloc(4096);  // raw bytes
    A.Reset;                  // every block is gone, the memory is kept

  Use ArenaNew for a typed block: it takes the size from the type. Alloc is
  for raw buffers; it returns a plain pointer, and nothing checks its size
  against the type it is assigned to. Both give zeroed memory. A block is
  never freed on its own: do not pass it to FreeMem, Dispose or ReallocMem.

  Under --safe=verified, outside unsafe, a pointer from an arena is tied to
  it (Alloc and ArenaNew say so with views): the arena must be a local owned
  variable or a borrowed parameter, a block is not freed on its own, and a
  pointer is not returned out of its arena's life. A function that returns
  one from a borrowed arena says so: function Make(borrowed A: TArena):
  PNode; views A.

  Reset and Free end the life of every block. Under --safe=verified a local
  pointer variable used afterwards, on any path or in a later iteration of
  a loop, is an error unless it was assigned again. A routine that resets
  an arena it was given says so: procedure Clear(borrowed A: TArena);
  invalidates A.

  A pointer into an arena stays in local variables and in blocks of its own
  arena: it is not stored in a global, a field, a var parameter, a block of
  another arena or a closure, and it is passed only to borrowed parameters.
  ArenaNew refuses a type that holds a string, dynamic array or interface,
  and a raw Alloc block is not given a type (outside unsafe). Not followed:
  a pointer a routine receives while it resets the arena, and one passed
  through a procedural value. To find such a use while testing, set Poison: Reset and
  Free then fill the blocks with ArenaPoison, so a stale read gives that
  pattern instead of the old value. It is no check: once the memory is handed
  out again, or the system has it back, a stale pointer reads something else.

  An arena does not finalize what is in its blocks. A string, dynamic array
  or interface kept in one is not released by Reset or Free: clear it first,
  or it leaks. Do not put in an arena a type that needs this unless you do.

  With $heapstats the program's report sees the arena's chunks, not the
  blocks inside them, so a write past the end of a block is not caught.

  An arena is not safe to share between threads without a lock. Needs
  --mode=objfpc. }
unit arena;

{$H+}
{$pointermath unchecked}

interface

{$IFNDEF P3_OBJFPC}
uses arena_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

const
  ArenaDefaultChunk = 64 * 1024;
  ArenaAlign = 16;
  { what Poison fills dead blocks with }
  ArenaPoison = $A5;

type
  EArena = class(Exception);

  PArenaByte = ^Byte;

  { The head of a chunk; its bytes follow it. }
  PArenaChunk = ^TArenaChunk;
  TArenaChunk = record
    Next: PArenaChunk;
    Size, Used: PtrUInt;
  end;

  TArena = class
  private
    { the chunks, in the order they are filled, and the one being filled;
      those after it are empty, left by a Reset }
    FFirst, FCur: PArenaChunk;
    FChunkSize, FUsed, FReserved: PtrUInt;
    FPoison: Boolean;
    function Fit(C: PArenaChunk; Size, Align: PtrUInt): Pointer;
    procedure AddChunk(MinSize: PtrUInt);
    procedure PoisonBlocks;
  public
    constructor Create(ChunkSize: PtrInt = ArenaDefaultChunk);
    destructor Destroy; override;
    { Size bytes, zeroed, at a multiple of Align (a power of two). A size of
      0 gives a block of one byte. }
    function Alloc(Size: PtrInt; Align: PtrInt = ArenaAlign): Pointer; views Self;
    { Forgets every block and keeps the chunks for the next ones. }
    procedure Reset; invalidates Self;
    { the bytes asked for since the last Reset }
    property Used: PtrUInt read FUsed;
    { the bytes the arena holds in its chunks }
    property Reserved: PtrUInt read FReserved;
    { for testing: Reset and Free overwrite the blocks (off by default; it
      costs a write of all that was used) }
    property Poison: Boolean read FPoison write FPoison;
  end;

{ A zeroed block in A for what the pointer type P points to:
  Node := specialize ArenaNew<PNode>(A). }
generic function ArenaNew<P>(borrowed A: TArena): P; views A;

implementation

const
  { a larger request is a mistake, and would overflow the sums below }
  MaxRequest = High(PtrInt) div 2;

constructor TArena.Create(ChunkSize: PtrInt);
begin
  inherited Create;
  if (ChunkSize <= 0) or (ChunkSize > MaxRequest) then
    raise EArena.Create('TArena: invalid chunk size');
  FChunkSize := ChunkSize;
end;

destructor TArena.Destroy;
var
  C, N: PArenaChunk;
begin
  if FPoison then
    PoisonBlocks;
  C := FFirst;
  while C <> nil do
  begin
    N := C^.Next;
    FreeMem(C);
    C := N;
  end;
  inherited Destroy;
end;

{ The next block of C, or nil if C has no room for it. }
function TArena.Fit(C: PArenaChunk; Size, Align: PtrUInt): Pointer;
var
  Next: PArenaByte;
  Pad: PtrUInt;
begin
  unsafe
    Next := PArenaByte(C) + SizeOf(TArenaChunk) + C^.Used;
    { the address of Next is its distance from nil }
    Pad := (Align - (PtrUInt(Next - PArenaByte(nil)) and (Align - 1)))
      and (Align - 1);
    if C^.Used + Pad + Size > C^.Size then
      Exit(nil);
    C^.Used := C^.Used + Pad + Size;
    Result := Next + Pad;
  end;
end;

{ A new chunk after the current one, which becomes the current one. }
procedure TArena.AddChunk(MinSize: PtrUInt);
var
  C: PArenaChunk;
  Size: PtrUInt;
begin
  Size := FChunkSize;
  if MinSize > Size then
    Size := MinSize;
  unsafe
    GetMem(C, SizeOf(TArenaChunk) + Size);
    C^.Size := Size;
    C^.Used := 0;
    if FCur = nil then
    begin
      C^.Next := nil;
      FFirst := C;
    end
    else
    begin
      C^.Next := FCur^.Next;
      FCur^.Next := C;
    end;
  end;
  FCur := C;
  FReserved := FReserved + Size;
end;

function TArena.Alloc(Size: PtrInt; Align: PtrInt): Pointer; views Self;
begin
  if (Size < 0) or (Size > MaxRequest) then
    raise EArena.Create('TArena.Alloc: invalid size');
  if (Align <= 0) or (Align > MaxRequest) or ((Align and (Align - 1)) <> 0) then
    raise EArena.Create('TArena.Alloc: the alignment is not a power of two');
  if Size = 0 then
    Size := 1;
  Result := nil;
  if FCur <> nil then
  begin
    Result := Fit(FCur, Size, Align);
    { an empty chunk kept by Reset; one too small stays for later requests }
    if (Result = nil) and (FCur^.Next <> nil) then
    begin
      FCur^.Next^.Used := 0;
      Result := Fit(FCur^.Next, Size, Align);
      if Result <> nil then
        FCur := FCur^.Next;
    end;
  end;
  if Result = nil then
  begin
    { room for the block wherever the alignment puts its start }
    AddChunk(Size + Align - 1);
    Result := Fit(FCur, Size, Align);
  end;
  unsafe
    FillChar(PArenaByte(Result)^, Size, 0);
  end;
  FUsed := FUsed + Size;
end;

{ Fills what is in use: the chunks up to the current one. Those after it hold
  no block, and their Used is out of date. }
procedure TArena.PoisonBlocks;
var
  C: PArenaChunk;
begin
  if FCur = nil then
    Exit;
  C := FFirst;
  while True do
  begin
    unsafe
      FillChar((PArenaByte(C) + SizeOf(TArenaChunk))^, C^.Used, ArenaPoison);
    end;
    if C = FCur then
      Break;
    C := C^.Next;
  end;
end;

procedure TArena.Reset; invalidates Self;
begin
  if FPoison then
    PoisonBlocks;
  FCur := FFirst;
  if FCur <> nil then
    FCur^.Used := 0;
  FUsed := 0;
end;

generic function ArenaNew<P>(borrowed A: TArena): P; views A;
begin
  unsafe
    Result := P(A.Alloc(SizeOf(Result^)));
  end;
end;

{$ENDIF}

end.
