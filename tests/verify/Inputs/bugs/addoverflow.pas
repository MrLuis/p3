// The bug: n + 1 past the last Integer
program addoverflowbug;
function AddOverflow(n: Integer): Integer;
begin
  AddOverflow := n + 1;
end;
begin
end.
