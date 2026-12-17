program borrowprocsok;
type
  TBox = class
    N: Integer;
  end;
  TProc = procedure(borrowed B: TBox);
  TRef = reference to procedure(borrowed B: TBox);
  TPlain = procedure(B: TBox);

var
  F: TProc;
  R: TRef;
  P: TPlain;

procedure Look(borrowed B: TBox);
begin
  B.N := B.N + 1;
end;

procedure Take(X: TProc);
begin
end;

begin
  F := @Look;
  P := @Look;             { may add }
  F := nil;
  Take(@Look);
  Take(F);
  R := procedure(B: TBox) => B.N := 1;   { inherits 'borrowed' }
  R := procedure(B) => B.N := 2;
  P := F;
end.
