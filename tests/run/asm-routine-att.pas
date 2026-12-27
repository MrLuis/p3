{ Whole routines in asm, in AT&T's syntax: variables, records' fields, globals,
  parameters by reference, reals, small results, parameters on the stack, and
  the call of a label.
  REQUIRES: host-x86_64
  RUN: %p3 --mode=objfpc -O0 %s -o %t
  RUN: %t | diff - %S/asm-routine-att.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/asm-routine-att.expected
}
program asmroutineatt;
type
  TR = record A, B: Integer; Q: Int64; end;
const
  TK: array[0..1] of Integer = (100, 200);
  C = 3;
var
  GR: TR;
  GA: array[0..3] of Integer = (10, 20, 30, 40);

function Add(A, B: Integer): Integer; assembler; nostackframe;
asm
  movl A, %eax
  addl B, %eax
end;

function Locals(A: Int64; B: Integer): Int64; assembler;
var
  L: array[0..1] of Int64;
  R: TR;
asm
  movq A, L+8
  movl B, R.B
  movl $C, R.A
  movq L+8, %rax
  movslq R.B, %rcx
  addq %rcx, %rax
  movslq R.A, %rcx
  addq %rcx, %rax
end;

function Globals: Integer; assembler; nostackframe;
asm
  movl GA+4(%rip), %eax
  addl GR.B(%rip), %eax
  addl TK+4(%rip), %eax
end;

{ the name of a parameter by reference is its address }
function ByRef(var X: Integer; constref Q: TR): Integer; assembler;
asm
  movq X, %r10
  movl (%r10), %eax
  addl $1, (%r10)
  movq Q, %r11
  addl TR.B(%r11), %eax
  movl %eax, Result
end;

{ C's callers extend the small ones to 32 bits }
function Small(A: LongWord; B: ShortInt; W: Word): Integer; assembler; nostackframe;
asm
  movl A, %eax
  movl B, %r10d
  movsbl %r10b, %r10d
  addl %r10d, %eax
  movl W, %r10d
  addl %r10d, %eax
end;

function SubS(X, Y: Single): Single; assembler; nostackframe;
asm
  subss Y, X
end;

function LowByte(A: Integer): Byte; assembler;
asm
  movl A, %eax
  addl $1, %eax
  movb %al, Result
end;

function Twice(A: Double): Double; assembler;
asm
  addsd A, A
  movsd A, Result
end;

function Nine(A, B, C, D, E, F, G, H, I: Int64): Int64; assembler;
asm
  movq G, %rax
  subq H, %rax
  imulq I, %rax
  call .Lfive
  jmp .Ldone
.Lfive:
  addq $5, %rax
  ret
.Ldone:
end;

var
  X: Integer;
  R: TR;
begin
  GR.B := 7; X := 41; R.B := 9;
  writeln(Add(2, 3), ' ', Locals(1000, -5), ' ', Globals);
  writeln(ByRef(X, R), ' ', X);
  writeln(Small(5, -3, 65535));
  writeln(SubS(5, 1.5):0:2, ' ', LowByte(255), ' ', LowByte(41), ' ', Twice(2.25):0:2);
  writeln(Nine(1, 2, 3, 4, 5, 6, 70, 8, 9));
end.
