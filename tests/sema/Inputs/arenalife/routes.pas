program arenaliferoutes;
uses arena;
type
  PInt = ^Integer;
  PNode = ^TNode;
  TNode = record V: Integer; end;
  TBuilder = class
    A: TArena;
    function Mk(borrowed Ar: TArena): PNode; views Ar;
  end;

function TBuilder.Mk(borrowed Ar: TArena): PNode; views Ar;
begin
  Result := specialize ArenaNew<PNode>(Ar);
end;

function InlineVar: PNode;
var A: TArena owned;
begin
  A := TArena.Create;
  var N := specialize ArenaNew<PNode>(A);
  Result := N;
end;

function Cond(B: Boolean): PNode;
var A: TArena owned; X, Y: PNode;
begin
  A := TArena.Create;
  X := specialize ArenaNew<PNode>(A);
  Y := nil;
  Result := if B then X else Y;
end;

function ViaMethod(borrowed A: TArena): PNode;
var T: TBuilder;
begin
  T := TBuilder.Create;
  Result := T.Mk(A);
end;

function Wrong(borrowed A, B: TArena): PNode; views A;
begin
  Result := specialize ArenaNew<PNode>(B);
end;

function NotObj(P: PInt): PNode; views P;
begin
  Result := nil;
end;

function Fine(borrowed A: TArena): PNode; views A;
var N: PNode;
begin
  N := specialize ArenaNew<PNode>(A);
  if N^.V = 0 then
    exit(N);
  Result := N;
end;
begin end.
