program ownedfields;
type
  TChild = class
  end;
  TParent = class
    A: TChild owned;
    B: TChild owned;
    procedure Reset;
  end;

procedure TParent.Reset;
begin
  A := TChild.Create;
end;

var
  P: TParent;
begin
  P := TParent.Create;
  P.Reset;
  P.Free;
end.
