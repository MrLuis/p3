// The bug: a nested routine sees the variable passed to it
program callaliasbug;
function CallAlias: Integer;
  ensures Result = 1;
var k: Integer;
  procedure Put(var a: Integer);
    modifies k;
    ensures a = 1;
  begin
    a := 1;
    k := 2;
  end;
begin
  k := 0;
  Put(k);
  CallAlias := k;
end;
begin
end.
