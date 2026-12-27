{ Whole routines in asm, in Intel's syntax: parameters in registers and on the
  stack, variables and results in the frame, globals, records' fields, labels,
  data, calls, recursion, methods and the other platform's calling convention.
  The registers named are free under both of x86-64's conventions, and a
  routine that calls leaves the 32 bytes that Win64 asks for.
  REQUIRES: host-x86_64
  RUN: %p3 --mode=objfpc -O0 %s -o %t
  RUN: %t | diff - %S/asm-routine-intel.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/asm-routine-intel.expected
  RUN: %p3 --mode=objfpc -O3 -g %s -o %t.debug
  RUN: %t.debug | diff - %S/asm-routine-intel.expected
}
program asmroutineintel;
{$asmmode intel}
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
  TK: array[0..1] of Integer = (100, 200);
  Ones: TV4 = (1, 2, 3, 4);
  Tab: array[0..3] of Byte = (9, 8, 7, 6);
var
  GR: TR;
  GA: array[0..3] of Integer = (10, 20, 30, 40);

function Add(A, B: Integer): Integer; assembler; nostackframe;
asm
  mov eax, A
  add eax, B
end;

{ a variable of its own }
function AddF(A, B: Integer): Integer; assembler;
var L: Integer;
asm
  mov L, A
  mov eax, B
  add L, eax
  mov eax, dword ptr [L]
end;

{ the result by its name: from the frame to rax }
function UseResult(A: Int64): Int64; assembler;
asm
  imul A, A, K*2-1
  mov Result, A
end;

function Fields(const P: PR): Integer; assembler; nostackframe;
asm
  mov eax, [P + TR.B]
  add eax, [P].TR.A
  add eax, sizeof(TR)
end;

function Globals: Integer; assembler; nostackframe;
asm
  mov eax, [rip + GA + 8]
  add eax, GR.B
  add eax, dword ptr [rip + TK + 4]
end;

function Sum(P: PInteger; N: Integer): Int64; assembler; nostackframe;
asm
  xor eax, eax
  test N, N
  jle @done
@Loop:
  movsxd r10, dword ptr [P]
  add rax, r10
  add P, 4
  dec N
  jnz @loop
@done:
end;

function Mul2(X, Y: Double): Double; assembler; nostackframe;
asm
  mulsd xmm0, xmm1
end;

{ G and H are on the stack }
function Many(A, B, C, D, E, F, G, H: Integer): Integer; assembler;
asm
  mov eax, G
  imul eax, 10
  add eax, H
end;

function CallsAdd(A, B: Integer): Integer; assembler;
asm
  sub rsp, 32
  call Add
  add eax, 1
end;

function Factorial(N: Int64): Int64; assembler;
var T: Int64;
asm
  sub rsp, 32
  mov T, N
  cmp N, 1
  jg @more
  mov rax, 1
  jmp @out
@more:
  sub N, 1
  call Factorial
  imul rax, T
@out:
end;

procedure Add4(P: PV4); assembler; nostackframe;
asm
  movups xmm0, dqword ptr [P]
  addps xmm0, dqword ptr [rip + Ones]
  movups [P], xmm0
end;

{ parts of registers, extended as C does }
function Small(A: ShortInt; B: Byte; C: Boolean; D: TE; E: WideChar): Integer; assembler;
asm
  movsx eax, A
  movzx r10d, B
  add eax, r10d
  movzx r10d, C
  add eax, r10d
  mov r10d, D
  add eax, r10d
  movzx r10d, E
  add eax, r10d
end;

function IsZero(A: Integer): Boolean; assembler; nostackframe;
asm
  test A, A
  sete al
end;

function TC.M(A: Integer): Integer; assembler;
asm
  test Self, Self
  jz @end
  lea eax, [A + 1]
@end:
end;

class function TC.S(A: Integer): Integer; assembler; nostackframe;
asm
  lea eax, [A + A*2]
end;

{ Win64's convention everywhere: rcx, rdx, r8, r9, then the stack }
function Ms(A, B, C, D, E: Int64; F: Double): Int64; assembler; ms_abi_default;
  nostackframe;
asm
  lea rax, [rcx + rdx]
  add rax, r8
  add rax, r9
  add rax, qword ptr [rsp + 40]
  cvttsd2si rcx, qword ptr [rsp + 48]
  add rax, rcx
end;

{ System V's: rdi, rsi, rdx, rcx, r8, r9 }
function SysV(A, B, C, D, E: Int64; F: Double): Int64; assembler; sysv_abi_default;
  nostackframe;
asm
  lea rax, [A + B]
  add rax, C
  add rax, rcx
  add rax, r8
  cvttsd2si rcx, F
  add rax, rcx
end;

{ in Pascal: asm finds its parameters where Win64 has them }
function Pas(A, B: Int64): Int64; ms_abi_default;
begin
  Pas := A * 100 + B
end;

function CallPas(A: Int64): Int64; assembler;
asm
  sub rsp, 32
  mov rcx, A
  mov rdx, 7
  call Pas
end;

function Lookup(I: Integer): Integer; assembler; nostackframe;
asm
  lea r10, [rip + Tab]
  movsxd r11, I
  movzx eax, byte ptr [r10 + r11]
end;

function Data: Integer; assembler; nostackframe;
asm
  mov eax, dword ptr [rip + @d + 4]
  jmp @end
@d: dd 1, $ff, 3
  db 'abc', 0, 'x'
@end:
end;

procedure Blocks;
var R: TR; I: Integer; B: array[0..1] of Int64;
begin
  R.A := 1; R.B := 2; R.Q := 3; B[1] := 5; I := 0;
  asm
    mov eax, R.B
    add eax, dword ptr [R]
    add rax, R.Q
    mov I, eax
  end;
  writeln(I);
  asm
    mov ecx, 4
  @@again:
    inc I
    add B[8], 2
    dec ecx
    jnz @@AGAIN
    lea rax, B
    add qword ptr [rax + 8], 1
    add I, type TR
  end;
  writeln(I, ' ', B[1]);
end;

{ the other platform's convention is kept by a call through a variable }
type
  TMs = function(A, B, C, D, E: Int64; F: Double): Int64;
var
  R: TR;
  V: TV4;
  O: TC;
  P: TMs;
begin
  GR.B := 7; R.A := 3; R.B := 4;
  writeln(Add(2, 3), ' ', AddF(4, 5), ' ', UseResult(3), ' ', Fields(@R), ' ',
          Globals, ' ', Sum(@GA[0], 4));
  writeln(Mul2(1.5, 4):0:2, ' ', Many(1, 2, 3, 4, 5, 6, 7, 8), ' ',
          CallsAdd(20, 30), ' ', Factorial(6));
  V[0] := 1; V[1] := 2; V[2] := 3; V[3] := 4;
  Add4(@V);
  writeln(V[0]:0:1, ' ', V[3]:0:1);
  writeln(Small(-5, 250, true, eC, 'A'), ' ', IsZero(0), ' ', IsZero(1));
  O := TC.Create;
  writeln(O.M(41), ' ', TC.S(5));
  O.Free;
  writeln(Ms(1, 20, 300, 4000, 50000, 600000), ' ', SysV(1, 20, 300, 4000, 50000, 600000),
          ' ', Pas(3, 4), ' ', CallPas(5));
  P := @Ms;
  writeln(P(6, 5, 4, 3, 2, 1));
  writeln(Lookup(2), ' ', Data);
  Blocks;
end.
