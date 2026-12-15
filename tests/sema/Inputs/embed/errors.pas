program errors;
const
  A = Embed('nope.bin');
  B = Embed('empty.bin');
  C = Embed('logo.bin', 99);
  D = Embed('logo.bin', -1);
  F = Embed(12);
  G = Embed();
  H = Embed('logo.bin', 1, 2);
  I: array[0..3] of Byte = Embed('logo.bin');
  J: array[0..1] of Word = Embed('logo.bin', 4);
  K: longint = Embed('logo.bin');
  L: string[5] = Embed('logo.bin');
type TC = class const Z = Embed('logo.bin'); end;
var v: array[0..11] of Byte = Embed('logo.bin');
    n: longint;
begin
  n := Length(Embed('logo.bin'));
  const Q = Embed('logo.bin');
end.
