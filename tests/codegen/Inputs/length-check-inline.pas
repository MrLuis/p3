program lengthcheckinline;

{ Small, but for the calls that stop the program where a Length does not fit. }
function Sum(const A, B, C, D: array of Byte): Integer;
begin
  Sum := Length(A) + Length(B) + Length(C) + Length(D);
end;

procedure Used(N: Integer); external name 'used';

[NoInline]
procedure First(const A, B, C, D: array of Byte);
begin
  Used(Sum(A, B, C, D));
end;

[NoInline]
procedure Second(const A, B, C, D: array of Byte);
begin
  Used(Sum(D, C, B, A));
end;

var
  X, Y: array[1..3] of Byte;
begin
  First(X, Y, X, Y);
  Second(X, Y, X, Y);
end.
