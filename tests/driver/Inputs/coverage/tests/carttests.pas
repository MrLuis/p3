unit carttests;
interface
uses testing, cart;
[Test] procedure TotalMultiplies;
implementation
procedure TotalMultiplies;
begin
  CheckEquals(6, Total(2, 3));
end;
end.
