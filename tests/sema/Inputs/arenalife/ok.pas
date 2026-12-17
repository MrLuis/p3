program arenalifeok;
uses arena;
type
  PInt = ^Integer;
  PNode = ^TNode;
  TNode = record
    V: Integer;
    Next: PNode;
  end;

{ the caller keeps the arena: its blocks may be returned, if the function says so }
function Make(borrowed A: TArena): PNode; views A;
begin
  Result := specialize ArenaNew<PNode>(A);
  Result^.V := 1;
end;

function MakeTwo(borrowed A: TArena): PNode; views A;
var
  N: PNode;
begin
  N := specialize ArenaNew<PNode>(A);
  Result := N;
end;

function Raw(borrowed A: TArena): Pointer; views A;
begin
  Result := A.Alloc(16);
end;

procedure Use;
var
  A: TArena owned;
  N, M: PNode;
  P: PInt;
begin
  A := TArena.Create;
  N := Make(A);
  M := specialize ArenaNew<PNode>(A);
  M^.Next := N;
  P := @M^.V;
  P^ := 7;
  A.Reset;
  N := specialize ArenaNew<PNode>(A);
  WriteLn(N^.V);
end;

{ a block of the heap is freed as ever, and unsafe is the way out }
procedure Heap;
var
  N: PNode;
  A: TArena owned;
begin
  New(N);
  Dispose(N);
  A := TArena.Create;
  unsafe
    N := specialize ArenaNew<PNode>(A);
    Dispose(N);
  end;
end;

begin
  Use;
  Heap;
end.
