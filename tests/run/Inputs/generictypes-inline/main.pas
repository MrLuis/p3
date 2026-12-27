program main;
uses ginline;
type
  TR = record
    X: longint;
  end;
var
  L: specialize TList<TItem>;
  C: specialize TCell<TItem, TR, TR>;
  I: TItem;
begin
  I := TItem.Create;
  I.N := 42;
  L := specialize TList<TItem>.Create;
  L.Add(I);
  C := specialize TCell<TItem, TR, TR>.Create;
  C.B.X := 1;
  C.C.X := 2;
  writeln(L.Count, ' ', C.B.X + C.C.X, ' ', specialize First<TItem>(L.Items));
end.
