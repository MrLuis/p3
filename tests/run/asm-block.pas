{ asm ... end with x86-64 instructions in AT&T syntax: variables, var
  parameters (their address), constants, labels, and the registers the block
  changes. Free Pascal 3.2 writes the same (ppcx64).
  REQUIRES: host-x86_64
  RUN: %p3 --mode=objfpc -O0 %s -o %t
  RUN: %t | diff - %S/asm-block.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/asm-block.expected
  RUN: %p3 --mode=objfpc -O3 --fno-range-checks --fno-overflow-checks %s -o %t.unchecked
  RUN: %t.unchecked | diff - %S/asm-block.expected
}
program asmblock;
{$ifdef FPC}{$mode objfpc}{$asmmode att}{$endif}
type
  TColor = (red, green, blue);
  PInteger = ^Integer;
const
  K = 40;
  Big = K + 2;
var
  G: Integer;
  P: PInteger;

function AddNumbers(A, B: Integer): Integer;
begin
  asm
    movl A, %eax
    addl B, %eax
    movl %eax, Result
  end ['EAX'];
end;

function Sum(N: Integer): Int64;
begin
  asm
    movslq N, %rcx     // the counter
    xorq   %rax, %rax  { the sum }
  .Lloop:
    testq  %rcx, %rcx; jz .Ldone (* done *)
    addq   %rcx, %rax
    decq   %rcx
    jmp    .Lloop
  .Ldone:
    movq   %rax, Result
  end ['RAX', 'RCX'];
end;

{ var parameters: the name is the address }
procedure Swap2(var A, B: Integer);
begin
  asm
    movq A, %rcx
    movq B, %rdx
    movl (%rcx), %eax
    movl (%rdx), %r8d
    movl %r8d, (%rcx)
    movl %eax, (%rdx)
  end;
end;

{ no list: K1, K2 must survive; a register the block saves itself }
function Keep(A, B, C, D: Integer): Integer;
var
  K1, K2, T: Integer;
begin
  K1 := A * 3;
  K2 := B * 5;
  T := 0;
  asm
    pushq %rbx
    movl  C, %ebx
    addl  D, %ebx
    movl  %ebx, T
    popq  %rbx
    xorl  %ecx, %ecx
    xorl  %edx, %edx
    xorl  %esi, %esi
    xorl  %edi, %edi
    xorl  %r8d, %r8d
  end;
  Keep := K1 + K2 + T;
end;

{ a register that must be kept, named and not listed }
function Rbx(A, B, C: Integer): Integer;
var I, S: Integer;
begin
  S := 0;
  for I := 1 to 3 do
  begin
    asm
      movl I, %ebx
      movl %ebx, %r12d
      addl %r12d, S
      movl $-1, %ebx
      movl $-1, %r12d
      movl $-1, %r13d
      movl $-1, %r14d
      movl $-1, %r15d
    end ['rbx', 'r12', 'r13', 'r14', 'r15'];
    S := S + A * I + B - C;
  end;
  Rbx := S;
end;

function Consts: Integer;
begin
  asm
    movl $K, %eax
    addl $Big-1, %eax
    addb $'a', %al
    movl %eax, Result
  end;
end;

function Reals(X: Double): Double;
begin
  asm
    movsd X, %xmm0
    addsd %xmm0, %xmm0
    movsd %xmm0, Result
  end ['XMM0'];
end;

function ConstP(const A: Integer; const C: TColor): Integer;
begin
  asm
    movl A, %eax
    movl %eax, Result
  end;
end;

var
  X, Y: Integer;
begin
  writeln(AddNumbers(2, 3), ' ', AddNumbers(-7, 3));
  writeln(Sum(10), ' ', Sum(0), ' ', Sum(100000));
  X := 1; Y := 2;
  Swap2(X, Y);
  writeln(X, ' ', Y);
  writeln(Keep(1, 2, 3, 4));
  writeln(Rbx(1, 2, 3));
  writeln(Consts);
  writeln(Reals(1.25):0:3);
  writeln(ConstP(9, blue));
end.
