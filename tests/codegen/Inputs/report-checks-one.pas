{ One check of each kind (and the overflow of the division). }
unit reportchecksone;
interface
var
  A: array[0..3] of Integer;
function Index(N: Integer): Integer;
function Sum(N, M: Integer): Integer;
function Quotient(N, M: Integer): Integer;
implementation

function Index(N: Integer): Integer;
begin
  Result := A[N];
end;

function Sum(N, M: Integer): Integer;
begin
  Result := N + M;
end;

function Quotient(N, M: Integer): Integer;
begin
  Result := N div M;
end;
end.
