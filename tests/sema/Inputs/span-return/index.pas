program index;
type
  TBytes = specialize TReadOnlySpan<Byte>;

procedure Show(S: TBytes);
begin
  WriteLn(S['x']);
end;

begin
end.
