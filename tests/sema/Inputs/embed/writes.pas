program writes;
type TArr = array[0..3] of Byte;
const Logo = Embed('logo.bin', 4);
var a: TArr;
procedure V(var x: Byte); begin x := 1 end;
procedure U(var x); begin end;
procedure O(out x: Byte); begin x := 1 end;
begin
  Logo[0] := 1;
  Logo := a;
  V(Logo[1]);
  O(Logo[1]);
  U(Logo);
  Inc(Logo[2]);
  Dec(Logo[2], 3);
  FillChar(Logo, 4, 0);
  Move(a, Logo, 4);
  Read(Logo[0]);
end.
