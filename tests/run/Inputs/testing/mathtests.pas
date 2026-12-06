{ Test procedures for tests/run/testing-unit.test }
unit mathtests;
interface
uses testing;
procedure TestAdd;
procedure TestBroken;
procedure TestStr;
implementation
[Test] procedure TestAdd; begin CheckEquals(4, 2 + 2) end;
[Test] procedure TestBroken; begin CheckEquals(5, 2 + 2, 'sum') end;
[Test] procedure TestStr; begin CheckEquals('ab', 'a' + 'b') end;
end.
