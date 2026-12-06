unit broken;
interface
uses testing;
procedure Oops;
implementation
[Test]
procedure Oops;
begin
  CheckEquals(1, 'x');
end;
end.
