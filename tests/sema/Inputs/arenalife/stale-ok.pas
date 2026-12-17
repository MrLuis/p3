program arenastaleok;
{ What the invalidation check accepts. }
uses arena;

type
  PNode = ^TNode;
  TNode = record V: Integer; Next: PNode; end;

procedure Note(borrowed A: TArena); invalidates A;
begin
  A.Reset;
end;

procedure Fresh;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  A.Reset;
  N := specialize ArenaNew<PNode>(A);
  WriteLn(N^.V);
end;

procedure Other;
var A, B: TArena owned; N: PNode;
begin
  A := TArena.Create;
  B := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  B.Reset;
  WriteLn(N^.V);
end;

procedure PerIteration;
var A: TArena owned; N: PNode; I: Integer;
begin
  A := TArena.Create;
  for I := 1 to 3 do
  begin
    A.Reset;
    N := specialize ArenaNew<PNode>(A);
    WriteLn(N^.V);
  end;
end;

procedure ResetLast(borrowed A: TArena); invalidates A;
var N: PNode;
begin
  N := specialize ArenaNew<PNode>(A);
  N^.V := 1;
  A.Reset;
end;

procedure Caller;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Note(A);
  N := nil;
  ResetLast(A);
end;

procedure Unrelated;
var A: TArena owned; P: PNode; I: Integer;
begin
  A := TArena.Create;
  New(P);
  A.Reset;
  P^.V := 1;
  Dispose(P);
  for I := 1 to 3 do
  begin
    A.Reset;
    New(P);
    P^.V := I;
    Dispose(P);
  end;
end;

procedure Escape;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  A.Reset;
  unsafe
    WriteLn(N^.V);
  end;
end;

begin
end.
