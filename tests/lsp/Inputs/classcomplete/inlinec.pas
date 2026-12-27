program inlinec;
type
  generic TBag<T:class>=class
    procedure Add(Item: T);
    procedure Clear;
  end;
  generic TDuo<T: class; U: record> = class
    procedure One(A: T; B: U);
    procedure Two;
  end;

procedure TBag.Add(Item: T);
begin
end;

begin
end.
