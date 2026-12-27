{ asm blocks and whole routines for ARM64: parameters in registers and on the
  stack, variables, records' fields, globals by their page, labels, calls,
  methods, data in the text and NEON.
  REQUIRES: host-arm64
  RUN: %p3 --mode=objfpc -O0 %s -o %t
  RUN: %t | diff - %S/asm-arm64.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/asm-arm64.expected
}
program asmarm64;
type
  TR = record A, B: Integer; Q: Int64; end;
  PR = ^TR;
  TV4 = array[0..3] of Single;
  PV4 = ^TV4;
  TE = (eA, eB, eC);
  TC = class
    F: Integer;
    function M(A: Integer): Integer;
    class function S(A: Integer): Integer; static;
  end;
const
  K = 5;
  Ones: TV4 = (1, 2, 3, 4);
var
  GR: TR;
  GA: array[0..3] of Integer = (10, 20, 30, 40);

function Add(A, B: Integer): Integer; assembler; nostackframe;
asm
  add w0, A, B
end;
function AddF(A, B: Integer): Integer; assembler;
var L: Integer;
asm
  str A, L
  ldr w9, L
  add w9, w9, B
  str w9, Result
end;
function Fields(const P: PR): Integer; assembler; nostackframe;
asm
  ldr w9, [P, #TR.B]
  ldr w10, [P, TR.A]
  add w0, w9, w10
  add w0, w0, #K + 1
  add w0, w0, #$10
end;
function Globals: Integer; assembler; nostackframe;
asm
  adrp x9, GA@PAGE
  add x9, x9, GA@PAGEOFF
  ldr w0, [x9, #8]
  adrp x10, GR.B
  ldr w10, [x10, :lo12:GR.B]
  add w0, w0, w10
  adrp x10, GA+12@PAGE
  ldr w10, [x10, GA+12@PAGEOFF]
  add w0, w0, w10
end;
function Sum(P: PInteger; N: Integer): Int64; assembler; nostackframe;
asm
  mov x9, #0
  cmp N, wzr
  b.le @done
@Loop:
  ldrsw x10, [P], #4
  add x9, x9, x10
  subs N, N, #1
  b.ne @loop
@done:
  mov x0, x9
end;
function Mul2(X, Y: Double; Z: Single): Double; assembler; nostackframe;
asm
  fcvt d2, Z
  fmul d0, X, Y
  fadd d0, d0, d2
end;
function Many(A, B, C, D, E, F, G, H: Integer; I: Byte; J: Word; X: Integer; L: Int64): Int64; assembler;
var W: Int64;
asm
  ldrb w9, I
  ldrh w10, J
  ldr w11, X
  ldr x12, L
  str x12, W
  add w9, w9, w10
  add w9, w9, w11
  sxtw x9, w9
  ldr x12, W
  add x0, x9, x12
end;
function CallsAdd(A, B: Integer): Integer; assembler;
asm
  bl Add
  add w0, w0, #1
end;
function Factorial(N: Int64): Int64; assembler;
var T: Int64;
asm
  str N, T
  cmp N, #1
  b.gt .Lmore
  mov x0, #1
  b .Lout
.Lmore:
  sub N, N, #1
  bl Factorial
  ldr x9, T
  mul x0, x0, x9
.Lout:
end;
procedure Add4(P: PV4); assembler; nostackframe;
asm
  adrp x9, Ones@PAGE
  add x9, x9, Ones@PAGEOFF
  ld1 {v0.4s}, [x9]
  ld1 { v1.4s }, [P]   { v1.4s: a comment }
  fadd v0.4s, v0.4s, v1.4s
  st1 {v0.4s}, [P]
end;
function Small(A: ShortInt; B: Byte; C: Boolean; D: TE; E: WideChar): Integer; assembler;
asm
  sxtb w0, A
  add w0, w0, B, uxtb
  add w0, w0, C
  add w0, w0, D
  add w0, w0, E
end;
{ lo and eq are conditions where an instruction has one, and lsl a shift }
function Words(A, lo, eq: Int64): Int64; assembler;
var lsl: Int64;
asm
  str lo, lsl
  ldr x3, lsl
  cmp A, lo
  csel x4, lo, eq, lo
  add x3, x3, x4, lsl #2
  cset w5, ge
  add x0, x3, x5
end;
{ d8 is the caller's: kept, and more than 4095 bytes of variables }
function Big(X: Double; N: Int64): Double; assembler;
var Keep: Double; Room: array[0..999] of Int64;
asm
  str d8, Keep
  fmov d8, X
  str N, Room
  ldr x9, Room+0
  scvtf d0, x9
  fadd d0, d0, d8
  ldr d8, Keep
end;
function IsZero(A: Integer): Boolean; assembler; nostackframe;
asm
  cmp A, #0
  cset w0, eq
end;
function TC.M(A: Integer): Integer; assembler;
asm
  cbz Self, @end
  add w0, A, #1
@end:
end;
class function TC.S(A: Integer): Integer; assembler; nostackframe;
asm
  add w0, A, A, lsl #1
end;
function Data: Integer; assembler; nostackframe;
asm
  adr x9, .Ld
  ldr w0, [x9, #4]
  b .Le
.Ld:
  .long 1, 0xff, 3
  .byte 'a', K
  .p2align 2
.Le:
end;
procedure Blocks;
var R: TR; I: Integer; B: Int64; D: Double; By: Byte;
begin
  R.A := 1; R.B := 2; R.Q := 3; B := 5; I := 0; D := 1.5; By := 200;
  asm
    ldr w8, R.B
    ldr w9, R.A
    ldr x10, R.Q
    add w8, w8, w9
    add w8, w8, w10
    str w8, I
    ldr d0, D
    fadd d0, d0, d0
    str d0, D
    ldrb w9, By
    strb wzr, By
    str w9, R.B
  end ['x8', 'x9', 'x10', 'd0'];
  writeln(I, ' ', D:0:2, ' ', By, ' ', R.B);
  asm
    ldr w8, I
    mov w9, #4
  .Lagain:
    add w8, w8, #1
    subs w9, w9, #1
    b.ne .Lagain
    str w8, I
    adrp x9, GA@PAGE
    ldr w9, [x9, GA@PAGEOFF]
    str x9, B
    mov w0, w8
    mov w1, #7
    bl Add
    str w0, R.A
  end;
  writeln(I, ' ', B, ' ', R.A);
end;
var R: TR; V: TV4; O: TC;
begin
  GR.B := 7; R.A := 3; R.B := 4;
  writeln(Add(2, 3), ' ', AddF(4, 5), ' ', Fields(@R), ' ', Globals, ' ', Sum(@GA[0], 4));
  writeln(Mul2(1.5, 4, 0.25):0:2, ' ', Many(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 1000), ' ', CallsAdd(20, 30), ' ', Factorial(6));
  V[0] := 1; V[1] := 2; V[2] := 3; V[3] := 4;
  Add4(@V);
  writeln(V[0]:0:1, ' ', V[3]:0:1);
  writeln(Small(-5, 250, true, eC, 'A'), ' ', IsZero(0), ' ', IsZero(1));
  writeln(Words(1, 2, 3), ' ', Words(2, 1, 3), ' ', Big(0.5, 41):0:1);
  O := TC.Create;
  writeln(O.M(41), ' ', TC.S(5), ' ', Data);
  O.Free;
  Blocks;
end.
