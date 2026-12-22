program arenasamecall;
{ A call that may reset an arena is not given a pointer into it: the routine
  could use the pointer after the reset. }
uses arena;

type
  PNode = ^TNode;
  TNode = record V: Integer; end;

procedure Both(borrowed A: TArena; borrowed N: PNode); invalidates A;
begin
  A.Reset;
end;

procedure Other(borrowed A: TArena; borrowed N: PNode); invalidates A;
begin
  A.Reset;
end;

procedure Passes(borrowed A: TArena; borrowed N: PNode); invalidates A;
begin
  Both(A, N);
end;

procedure SameArena;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Both(A, N);
end;

procedure OtherArena;
var A, B: TArena owned; N: PNode;
begin
  A := TArena.Create;
  B := TArena.Create;
  N := specialize ArenaNew<PNode>(B);
  Other(A, N);
  WriteLn(N^.V);
end;

procedure NoPointer;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Other(A, nil);
end;

begin
  SameArena;
  OtherArena;
  NoPointer;
end.
