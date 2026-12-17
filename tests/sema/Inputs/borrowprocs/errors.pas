program borrowprocs;
{ A routine, method or procedural value may not drop the 'borrowed' or 'scope'
  of the procedural type it is given to. }
type
  TBox = class
    N: Integer;
  end;
  TProc = procedure(borrowed B: TBox);
  TRef = reference to procedure(borrowed B: TBox);
  TPlain = procedure(B: TBox);
  TMeth = procedure(borrowed B: TBox) of object;
  TRec = record F: TProc; end;
  TUsePlain = procedure(F: TPlain);
  TKeep = class
    procedure Keep(B: TBox);
  end;

var
  G: TBox;
  F: TProc;
  R: TRef;
  P: TPlain;
  M: TMeth;
  Rec: TRec;
  K: TKeep;
  U: TUsePlain;

procedure Keeper(B: TBox);
begin
  G := B;
end;

procedure TKeep.Keep(B: TBox);
begin
  G := B;
end;

procedure Take(X: TProc);
begin
end;

procedure WantsProc(F: TProc);
begin
end;

begin
  F := @Keeper;
  R := @Keeper;
  P := @Keeper;
  F := P;
  M := @K.Keep;
  Rec.F := @Keeper;
  Take(@Keeper);
  Take(P);
  R := procedure(B: TBox) => G := B;
  U := @WantsProc;   { would call it with a routine that may keep }
end.
