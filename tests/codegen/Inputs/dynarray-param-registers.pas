program dynarrayparamregisters;

type
  TInts = array of Integer;

procedure Used(N: Integer); external name 'used';

{ the calls cannot change A's pointer or length: they are loaded once }
[NoInline]
procedure ByConst(const A: TInts);
var
  I: Integer;
begin
  I := 0;
  while I < Length(A) do
  begin
    Used(A[I]);
    I := I + 2;
  end;
end;

{ the same for an array with a reference of its own }
[NoInline]
procedure ByValue(A: TInts);
var
  I: Integer;
begin
  I := 0;
  while I < Length(A) do
  begin
    Used(A[I]);
    I := I + 2;
  end;
end;

{ the caller's variable, which Used may change: loaded each time }
[NoInline]
procedure ByVar(var A: TInts);
begin
  Used(A[1]);
  Used(A[1]);
end;

var
  G: TInts;
begin
  SetLength(G, 3);
  ByConst(G);
  ByValue(G);
  ByVar(G);
end.
