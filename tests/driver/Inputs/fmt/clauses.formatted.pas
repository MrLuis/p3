unit clauses;
interface
implementation
function Gcd(A, B: Integer): Integer;
  requires (A >= 0) and (B >= 0);
  ensures Result >= 0;
  modifies nothing;
  decreases (B);
begin
  while A > B do
  begin
    invariant A >= 0;
    decreases A;
    Dec(A);
  end;
  Result := A;
end;
end.
