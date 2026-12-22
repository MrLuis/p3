program arenaheld;
{ An arena kept in a field or a global is not followed, so pointers into it
  are rejected, not trusted. }
uses arena;

type
  PNode = ^TNode;
  TNode = record V: Integer; end;
  THolder = class
    A: TArena owned;
    procedure Go;
  end;

var
  GA: TArena;

procedure THolder.Go;
var N: PNode;
begin
  N := specialize ArenaNew<PNode>(A);
  A.Reset;
  WriteLn(N^.V);
end;

procedure UsesGlobal;
var N: PNode;
begin
  N := specialize ArenaNew<PNode>(GA);
  GA.Reset;
  WriteLn(N^.V);
end;

begin
end.
