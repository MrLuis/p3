// The bug: a QWord stepped by a negative number overflows
program qwordincbug;
procedure QWordInc(var q: QWord);
  requires q >= 10;
begin
  Inc(q, -1);
end;
begin
end.
