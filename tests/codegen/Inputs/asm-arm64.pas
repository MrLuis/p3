program asmarm64;
type TR = record A, B: Integer; end;
var
  One: Integer;
  Arr: array[0..3] of Integer;

function Leaf(A: Integer; B: Double): Integer; assembler; nostackframe;
asm
  add w0, A, #$10
end;

{ the ninth integer and what follows it are on the stack }
function Stack(A, B, C, D, E, F, G, H: Int64; I: Byte; J: Word; K: Int64): Integer; assembler;
var L: Integer;
asm
  ldrb w9, I
  ldrh w10, J
  ldr x11, K
  str w9, L
  str w10, Result
end;

procedure Calls; assembler;
asm
  bl Leaf
  adrp x0, One@PAGE
  ldr w0, [x0, One@PAGEOFF]
  adrp x1, Arr+4
  add x1, x1, :lo12:Arr+4
end;

procedure Block;
var R: TR;
begin
  asm
    ldr w0, R.B
    str w0, One
  end ['x0'];
  asm bl Calls end;
  asm ld1 {v30.4s-v1.4s}, [x9] end [];
  asm mov x8, #64; svc #0 end [];
end;

begin
  One := Leaf(1, 2) + Stack(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11);
  Block;
end.
