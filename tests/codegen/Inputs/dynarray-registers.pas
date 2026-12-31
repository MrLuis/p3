program dynarrayregisters;

type
  TInts = array of Integer;

procedure Used(N: Integer); external name 'used';
procedure Changed(var A: TInts); external name 'changed';

{ the calls cannot change A: it is loaded once }
procedure Kept(N: Integer);
var
  A: TInts;
  I: Integer;
begin
  SetLength(A, N);
  I := 0;
  while I < Length(A) do
  begin
    Used(A[I]);
    I := I + 2;
  end;
end;

{ A is passed to someone who may change it: no copy }
procedure Passed(N: Integer);
var
  A: TInts;
begin
  SetLength(A, N);
  Changed(A);
  Used(A[1]);
end;

begin
  Kept(3);
  Passed(3);
end.
