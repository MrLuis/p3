program bad;
uses ginline;
type
  TR = record
    X: longint;
  end;
var
  L: specialize TList<TR>;
  C: specialize TCell<TItem, TR, longint>;
begin
end.
