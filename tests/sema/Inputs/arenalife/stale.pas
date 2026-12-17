program arenastale;
{ A pointer is not used after its arena was reset, freed or moved. }
uses arena;

type
  PNode = ^TNode;
  TNode = record V: Integer; end;
  TNoteProc = procedure(borrowed A: TArena);

procedure Note(borrowed A: TArena); invalidates A;
begin
  A.Reset;
end;

procedure Silent(borrowed A: TArena);
begin
  A.Reset;
end;

procedure Bad(P: PNode); invalidates P;
begin
end;

procedure Lost(P: PNode); invalidates Nope;
begin
end;

procedure AfterReset;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  A.Reset;
  WriteLn(N^.V);
end;

procedure AfterFree;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  A := nil;
  WriteLn(N^.V);
end;

procedure InBranch(Cond: Boolean);
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  if Cond then
    A.Reset;
  WriteLn(N^.V);
end;

procedure EndOfLoop;
var A: TArena owned; N: PNode; I: Integer;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  for I := 1 to 3 do
  begin
    WriteLn(N^.V);
    A.Reset;
  end;
end;

procedure LateBind(Cond: Boolean);
var A: TArena owned; N: PNode; I: Integer;
begin
  A := TArena.Create;
  for I := 1 to 3 do
  begin
    A.Reset;
    if Cond then
      WriteLn(N^.V);
    N := specialize ArenaNew<PNode>(A);
  end;
end;

procedure ThroughCall;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Note(A);
  WriteLn(N^.V);
end;

procedure Kept(borrowed A: TArena);
var N: PNode;
begin
  N := specialize ArenaNew<PNode>(A);
  A.Reset;
  Silent(A);
end;

procedure ThroughParam(borrowed A: TArena); invalidates A;
var N: PNode;
begin
  N := specialize ArenaNew<PNode>(A);
  A.Reset;
  WriteLn(N^.V);
end;

procedure AsValue;
var P: TNoteProc;
begin
  P := @Note;
end;

begin
end.
