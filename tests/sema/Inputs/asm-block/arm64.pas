program arm64;
type
  TPt = record X, Y: longint; end;
var
  G: longint;
  GP: TPt;
  B: byte;

procedure Blocks(P: longint; var V: longint; const S: string);
var
  L: longint;
  Q: TPt;
  D: double;
  W: word;
begin
  asm
    ldr w0, L
    ldr w0, Q.Y
    str w0, Q.X
    str w0, P
    str w0, V
    ldr x1, V
    ldr x1, L
    ldr w1, W
    ldrh w1, W
    ldr w1, L+4
    add w1, w1, L
    mov eax, w1
    mov %eax, w1
    mov x1, $1F
    mov x1, #$1F
    mov x1, #'a'
    mov x1, #'ab'
    ldr q0, D
    ldr d0, D
    adrp x0, G@PAGE
    adrp x0, L@PAGE
    ldr w0, [x0, G@PAGEOFF]
    ldr w0, G
    ldr w0, S
    ldr w0, Nothing
    ldr w0, Q.Z
    b .Lx
    b .Ly
.Lx:
.Lx:
@a:
loop:
1:
    .section foo
    .inst 0xd503201f
    "x"
    ld1 {v0.4s-v3.4s}, [x0]
    st1 {v8.16b, v9.16b}, [x0], #32
    tbl v0.16b, {v1.16b}, v2.16b
    b.eq .Lx
    csel x0, x1, x2, eq
    mrs x3, tpidr_el0
    prfm pldl1keep, [x0]
    ldr w0, [x0, w1, uxtw #2]
    mov x19, x18
  end ['x0', 'x18', 'eax', 'v0'];
end;

function F1(A: longint; B: int64; C: double; D: single; var V: byte): longint; assembler;
var L: longint; R: array[0..9999] of byte;
asm
  mov w0, A
  mov x0, B
  mov x19, B
  fmov d8, C
  ldr w3, [A]
  ldrb w3, [V]
  ldr w0, A
  add w0, w0, V+1
  str w0, Result
  ldr w1, R
  str w0, L
  ldr w0, G
  bl Blocks
  adrp x0, Blocks
end;

function F2(a1,a2,a3,a4,a5,a6,a7,a8: int64; lo: byte): int64; assembler; nostackframe;
var L: longint;
asm
  ldrb w0, lo
  str x0, Result
  str w0, L
  bl Blocks
  mov x30, x1
end;

{ X1 is the register, not the second parameter; X0 is both }
function F3(X0, X2, X1: int64): int64; assembler; nostackframe;
const V9 = 3;
asm
  add x0, x0, X1
  add x0, x0, X1
  fmov d0, d9
  ld1 {v9.d}[0], [x0]
end;

begin
  F1(1,2,3,4,B);
end.
