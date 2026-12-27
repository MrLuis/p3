unit ginline;

interface

type
  TItem = class
    N: longint;
  end;

  generic TList<T:class>=class
    Items: array of T;
    procedure Add(Item: T);
    function Count: longint;
  end;

  generic TCell<T: class; U, V: record> = class
    A: T;
    B: U;
    C: V;
  end;

generic function First<T: TItem>(const L: array of T): longint;

implementation

procedure TList.Add(Item: T);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
end;

function TList.Count: longint;
begin
  Result := Length(Items);
end;

generic function First<T: TItem>(const L: array of T): longint;
begin
  Result := L[0].N;
end;

end.
