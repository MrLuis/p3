program ownedrecordfields;
type
  TChild = class
  end;
  TPair = record
    N: Integer;
    A: TChild owned;
    B: TChild owned;
  end;

procedure Use;
var
  P: TPair;
begin
  P.A := TChild.Create;
  P.B := TChild.Create;
end;

begin
  Use;
end.
