program misuse;
var x: Integer;
begin
  x := 1;
  if x = 1 then defer Writeln('a');
  while x < 3 do defer Writeln('b');
  case x of
    1: defer Writeln('c');
  end;
  defer Writeln('fine in a sequence');
end.
