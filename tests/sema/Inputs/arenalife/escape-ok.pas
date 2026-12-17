program arenaescapeok;
{ What the escape rules accept: a list and a tree built in one arena. }
uses arena;

type
  PNode = ^TNode;
  TNode = record V: Integer; Next, Left, Right: PNode; end;

procedure Show(borrowed N: PNode);
begin
  WriteLn(N^.V);
end;

function Build(borrowed A: TArena; Depth: Integer): PNode; views A;
begin
  Result := specialize ArenaNew<PNode>(A);
  Result^.V := Depth;
  if Depth > 0 then
  begin
    Result^.Left := Build(A, Depth - 1);
    Result^.Right := Build(A, Depth - 1);
  end;
end;

procedure List;
var A: TArena owned; Head, N, P: PNode; I: Integer;
begin
  A := TArena.Create;
  Head := nil;
  for I := 1 to 3 do
  begin
    N := specialize ArenaNew<PNode>(A);
    N^.V := I;
    N^.Next := Head;
    Head := N;
  end;
  P := Head;
  while P <> nil do
  begin
    Show(P);
    P := P^.Next;
  end;
  A.Reset;
  Head := nil;
end;

procedure Tree;
var A: TArena owned; T: PNode;
begin
  A := TArena.Create;
  T := Build(A, 3);
  Show(T^.Left^.Right);
end;

begin
end.
