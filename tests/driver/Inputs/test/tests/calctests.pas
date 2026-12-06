unit calctests;
interface
uses testing, calc;
procedure AddWorks;
procedure AddIsWrong;
procedure DivideByZero;
procedure Helper(n: longint);
implementation
[Test]
procedure AddWorks;
begin
  CheckEquals(5, Add(2, 3));
end;
[Test]
procedure AddIsWrong;
begin
  CheckEquals(6, Add(2, 3), 'sum');
end;
[Test]
procedure DivideByZero;
begin
  Divide(1, 0); { a runtime error is an exception in objfpc }
end;
procedure Helper(n: longint);
begin
end;
end.
