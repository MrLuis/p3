program ownedarrayfields;
type
  TChild = class
  end;
  TParent = class
    One: TChild owned;
    Items: array[1..3] of TChild owned;
    Grid: array[0..1, 0..2] of TChild owned;
    Dyn: array of TChild owned;
    procedure Reset;
  end;

procedure TParent.Reset;
begin
  Items[2] := TChild.Create;
  SetLength(Dyn, 2);
  Dyn[1] := TChild.Create;
end;

var
  P: TParent;
begin
  P := TParent.Create;
  P.Reset;
  P.Free;
end.
