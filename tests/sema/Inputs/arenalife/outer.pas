program arenaouter;
{ An arena belongs to its routine: a nested routine or a lambda cannot reset,
  free or reassign it, since the pointers into it that the routine follows
  would be used after. }
uses arena;

type
  PNode = ^TNode;
  TNode = record V: Integer; end;
  TBody = reference to procedure;

procedure Twice(const scope Body: TBody);
begin
  Body();
  Body();
end;

procedure LambdaResets;
var A: TArena owned; N: PNode;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Twice(procedure => A.Reset);
  WriteLn(N^.V);
end;

procedure NestedResets;
var A: TArena owned; N: PNode;
  procedure Wipe;
  begin
    A.Reset;
  end;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Wipe;
  WriteLn(N^.V);
end;

procedure NestedDrops;
var A: TArena owned; N: PNode;
  procedure Drop;
  begin
    A := nil;
  end;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Drop;
  WriteLn(N^.V);
end;

procedure Fine;
var A: TArena owned; N: PNode;
  procedure Show;
  begin
    WriteLn(A.Poison);
  end;
begin
  A := TArena.Create;
  N := specialize ArenaNew<PNode>(A);
  Show;
  Twice(procedure => WriteLn(1));
  A.Reset;
end;

begin
  LambdaResets;
  NestedResets;
  NestedDrops;
  Fine;
end.
