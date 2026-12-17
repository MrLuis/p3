program arenaescape;
{ A pointer into an arena stays in locals and in blocks of its own arena. }
uses arena;

type
  PNode = ^TNode;
  TNode = record V: Integer; Next: PNode; end;
  PText = ^TText;
  TText = record S: AnsiString; end;
  TGet = reference to function: Integer;
  THolder = class
    P: PNode;
  end;

var
  Global: PNode;

procedure Plain(N: PNode);
begin
  WriteLn(N^.V);
end;

procedure ToGlobal;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Global := N;
end;

procedure ToField(H: THolder);
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  H.P := N;
end;

procedure ToVarParam(var Out: PNode);
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Out := N;
end;

procedure PassUnborrowed;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Plain(N);
end;

procedure Closure;
var A: TArena owned; N: PNode;
    F: TGet;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  F := function: Integer => N^.V;
end;

procedure TwoArenas;
var A, B: TArena owned; X, Y: PNode;
begin
  A := TArena.Create;
  B := TArena.Create;
  X := specialize ArenaNew<PNode>(A);
  Y := specialize ArenaNew<PNode>(B);
  X^.Next := Y;
end;

procedure IntoHeap;
var A: TArena owned; N, H: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  New(H);
  H^.Next := N;
end;

procedure Raw;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := A.Alloc(SizeOf(TNode));
  N := PNode(A.Alloc(SizeOf(TNode)));
end;

procedure Managed;
var A: TArena owned; T: PText;
begin
  A := TArena.Create;
  T := specialize ArenaNew<PText>(A);
end;

begin
end.
