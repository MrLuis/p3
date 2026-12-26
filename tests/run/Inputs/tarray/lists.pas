unit lists;
interface
type
  TNames = TArray<ansistring>;
function Names: TArray<ansistring>;
procedure Add(var A: TNames; const S: ansistring);
implementation
function Names: TArray<ansistring>;
begin
  Result := ['one', 'two'];
end;
procedure Add(var A: TNames; const S: ansistring);
begin
  SetLength(A, Length(A) + 1);
  A[High(A)] := S;
end;
end.
