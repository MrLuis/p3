{$H+}
program unchecked;
{ without the racechecks modeswitch a spawned task may use what it sees,
  and the words are plain names where no type follows them; each task has
  its own variable, so the result does not depend on how they interleave }
uses threading;
type
  TBytes = array of Byte;
function Run: async Integer;
var
  a, b: Integer;
begin
  a := 0;
  b := 0;
  scope
    spawn begin a := a + 1; end;
    spawn begin b := b + 2; end;
  end;
  Result := a + b;
end;
var
  shared, isolated: Integer;
begin
  shared := 1;
  isolated := 2;
  Writeln(Wait(Run) + shared + isolated);
end.
