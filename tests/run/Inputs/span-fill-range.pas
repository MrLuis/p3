program spanFillRange;
var
  bytes: array[0..3] of Byte;
  n: Integer;
begin
  n := 300;
  { as bytes[0] := n }
  SpanFill(bytes, n);
  writeln('not checked')
end.
