{ The program's own declarations, in every mode: nothing of these names is
  predeclared in iso mode. }
program own(output);
const
  UInt16 = 7;
type
  Int8 = -9..9;
  Int32 = record
    Value: Int8;
  end;
var
  V: Int32;
  UInt32: char;

function Int16(N: integer): integer;
begin
  Int16 := N * UInt16;
end;

begin
  V.Value := 9;
  UInt32 := 'u';
  writeln(V.Value: 1, ' ', Int16(6): 1, ' ', UInt32);
end.
