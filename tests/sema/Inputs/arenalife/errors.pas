program arenalifeerrors;
{ Under --safe=verified a pointer into an arena is tied to it: it is not
  freed on its own, and it is not returned out of its arena's life. }
uses arena;
type
  PInt = ^Integer;
  PNode = ^TNode;
  TNode = record
    V: Integer;
  end;

var
  Global: TArena;

function Local1: PNode;
var
  A: TArena owned;
begin
  A := TArena.Create;
  Result := specialize ArenaNew<PNode>(A);
end;

function Local2: PNode;
var
  A: TArena owned;
  N, M: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  M := N;
  exit(M);
end;

function Local3: PNode;
var
  A: TArena owned;
begin
  A := TArena.Create;
  Result := PNode(A.Alloc(SizeOf(TNode)));
end;

function Local4: PInt;
var
  A: TArena owned;
  N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Result := @N^.V;
end;

function Kept(borrowed A: TArena): PNode;
begin
  Result := specialize ArenaNew<PNode>(A);
end;

procedure Frees(borrowed A: TArena);
var
  N: PNode;
begin
  N := specialize ArenaNew<PNode>(A);
  Dispose(N);
  FreeMem(N);
  ReallocMem(N, 8);
end;

procedure Untracked(A: TArena);
var
  N: PNode;
begin
  N := specialize ArenaNew<PNode>(A);
  N := specialize ArenaNew<PNode>(Global);
  N := PNode(Global.Alloc(8));
end;

begin
end.
