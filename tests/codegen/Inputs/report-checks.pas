program reportchecks;
{$H+}
type
  TInts = array of Integer;

{ one check before the loop for all the indices: at the loop's bounds }
function Blur(const S: TInts; var D: TInts): Integer;
var
  I: Integer;
begin
  for I := 1 to Length(S) - 2 do
    D[I] := (S[I - 1] + S[I] + S[I + 1]) div 3;
  Result := D[1];
end;

{ an index that is not the control variable: checked in each iteration }
function Pick(const S, P: TInts): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(P) do
    Result := Result xor S[P[I]];
end;

{ nothing to check }
function Plain(const S: TInts): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(S) do
    Result := Result xor S[I];
end;

var
  A, B, P: TInts;
begin
  SetLength(A, 10);
  SetLength(B, 10);
  SetLength(P, 3);
  WriteLn(Blur(A, B), Pick(A, P), Plain(A));
end.
