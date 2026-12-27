program errors;
type
  TR = record X: longint; end;
var
  V: longint;
const
  A: array[0..1] of longint = ((1, 2), 3);
  B: array[0..1] of longint = ((V) + 1, 3);
  C: array[0..1] of byte = ((200) + 100, 3);
  D: array[0..1] of longint = ((1 + 2) * 3);
begin
end.
