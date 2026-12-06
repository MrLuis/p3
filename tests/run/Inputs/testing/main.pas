program p3test_main;
uses testing, mathtests;
begin
  RunTest('mathtests.TestAdd', @TestAdd);
  RunTest('mathtests.TestBroken', @TestBroken);
  RunTest('mathtests.TestStr', @TestStr);
  halt(Finish);
end.
