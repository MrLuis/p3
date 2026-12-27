{ asm blocks and whole routines for 32-bit x86: parameters in eax, edx and ecx
  and on the stack (register, cdecl, stdcall), results in eax, edx:eax and
  st(0), variables, globals with an index, labels, calls both ways, methods,
  and blocks that push in a routine whose variables LLVM would align.
  Built for Windows; it runs there or under Wine.
  REQUIRES: run-i386
  RUN: %p3 --mode=objfpc --target=i686-w64-mingw32 -O0 %s -o %t
  RUN: %run-i386 %t | tr -d '\r' | diff - %S/asm-x86.expected
  RUN: %p3 --mode=objfpc --target=i686-w64-mingw32 -O2 %s -o %t.fast
  RUN: %run-i386 %t.fast | tr -d '\r' | diff - %S/asm-x86.expected
}
program asmx86;
{$asmmode intel}
type
  TR = record A, B: Integer; Q: Int64; end;
  TC = class
    F: Integer;
    function M(A: Integer): Integer;
  end;
  TBase = class
    function V(A, B: Integer): Integer; virtual; cdecl;
  end;
  TDer = class(TBase)
    function V(A, B: Integer): Integer; override;
  end;
  TVec = array[0..3] of Single;
  TWide = vector[8] of Single;
const
  K = 5;
var
  G: Integer = 7;
  GA: array[0..3] of Integer = (10, 20, 30, 40);
  Vec: TVec;
  GW: TWide;

{ eax and edx, as Delphi has it }
function Add(A, B: Integer): Integer; assembler; nostackframe;
asm
  add eax, edx
end;
{ the fourth and fifth are pushed from left to right: the fifth is nearer }
function Five(A, B, C, D, E: Integer): Integer; assembler;
var L: Integer;
asm
  push ebx
  mov ebx, A
  imul ebx, 10
  add ebx, B
  imul ebx, 10
  add ebx, C
  imul ebx, 10
  add ebx, D
  imul ebx, 10
  add ebx, E
  mov L, ebx
  mov eax, L
  mov edx, [ebp + 8]
  sub eax, edx
  pop ebx
end;
function Mixed(X: Int64; A: Integer; D: Double; B: Integer; S: Single; W: Word): Int64; assembler;
var T: Int64;
asm
  fld qword ptr D
  fadd dword ptr S
  fistp qword ptr T
  add eax, edx
  movzx ecx, cx
  add eax, ecx
  cdq
  add eax, dword ptr X
  adc edx, dword ptr X + 4
  add eax, dword ptr T
  adc edx, dword ptr T + 4
end;
function Half(D: Double): Double; assembler;
asm
  fld D
  fmul dword ptr @half
  jmp @end
@half: dd 03F000000h
@end:
end;
function Named(A: Integer): Int64; assembler;
asm
  mov dword ptr Result, eax
  mov dword ptr Result + 4, 1
end;
function NamedReal(A: Integer): Single; assembler;
asm
  mov [ebp - 32], eax
  mov Result, 0
  cvtsi2ss xmm0, eax
  movss Result, xmm0
end;
function NamedByte(A: Integer): Byte; assembler;
asm
  mov Result, al
  mov eax, -1
end;
function Globals(I: Integer): Integer; assembler; nostackframe;
asm
  mov eax, [GA + eax*4]
  add eax, G
  add eax, GA[4]
  add eax, K
end;
function Calls(A: Integer): Integer; assembler;
asm
  mov edx, 1
  call Add
  push 4
  push 5
  mov edx, 2
  mov ecx, 3
  call Five
end;
function Pas(A, B, C, D, E: Integer): Integer;
begin
  Pas := A * 10000 + B * 1000 + C * 100 + D * 10 + E
end;
function PasC(A, B: Integer): Integer; cdecl;
begin
  PasC := A * 10 + B
end;
function CallsPas: Integer; assembler; nostackframe;
asm
  mov eax, 1
  mov edx, 2
  mov ecx, 3
  push 4
  push 5
  call Pas
  push eax
  push 6
  push 7
  call PasC
  add esp, 8
  pop edx
  add eax, edx
end;
function InC(A, B: Integer): Integer; cdecl; assembler;
asm
  mov eax, [ebp + 8]
  imul eax, 10
  add eax, B
end;
function InStd(A: Byte; B: Double; C: Integer): Integer; stdcall; assembler;
asm
  movzx eax, A
  add eax, C
  fld B
  fstp st(0)
end;
function TC.M(A: Integer): Integer; assembler;
asm
  add A, 1
  add A, [Self + 8] { F }
  mov eax, A
end;
{$asmmode att}
function AttAdd(A, B, C, D: Integer; var V: Integer): Integer; assembler;
var L: Integer;
asm
  addl B, A
  addl C, A
  addl D, A
  movl %eax, L
  movl V, %edx
  addl $1, (%edx)
  movl L, %eax
  addl G, %eax
  addl GA+8, %eax
  movl %eax, Result
end;
{$asmmode intel}
function TBase.V(A, B: Integer): Integer; cdecl; begin V := 0 end;
function TDer.V(A, B: Integer): Integer; cdecl; assembler;
asm
  mov eax, A
  shl eax, 4
  add eax, B
end;
function Std(A, B: Integer): Integer; stdcall; begin Std := A * 100 + B end;
function CallStd: Integer; assembler;
asm
  push 7
  push 6
  call Std
end;
procedure NoArgs; assembler; nostackframe;
asm
  inc dword ptr Vec
end;
function Sum(const V: TVec): Single; assembler;
asm
  movups xmm0, [V]
  haddps xmm0, xmm0
  haddps xmm0, xmm0
  sub esp, 4
  movss [esp], xmm0
  fld dword ptr [esp]
  add esp, 4
end;
procedure Blocks;
var R: TR; I: Integer; B: Int64; D: Double;
begin
  R.A := 1; R.B := 2; B := 5; I := 0; D := 1.5;
  asm
    mov eax, R.A
    add eax, R.B
    add eax, G
    mov I, eax
    mov ecx, 2
    mov eax, [GA + ecx*4]
    add dword ptr B, eax
    fld D
    fadd D
    fstp D
  end ['eax', 'ecx'];
  writeln(I, ' ', B, ' ', D:0:2);
  asm
    push 40
    push 50
    mov eax, 1
    mov edx, 2
    mov ecx, 3
    call Pas
    mov I, eax
  end;
  writeln(I);
end;
{ every register, and locals after three pushes }
procedure All(var R: Integer; N: Integer);
var A, B, C: Integer; V: TVec; I: Integer;
begin
  A := 1; B := 2; C := N;
  for I := 0 to 3 do V[I] := I + N;
  asm
    push ebx
    push esi
    push edi
    mov eax, A
    mov ebx, B
    mov ecx, C
    mov edx, R
    mov esi, 100
    mov edi, 1000
    add eax, ebx
    add eax, ecx
    add eax, esi
    add eax, edi
    mov [edx], eax
    movups xmm0, V
    addps xmm0, xmm0
    movups V, xmm0
    pop edi
    pop esi
    pop ebx
  end;
  R := R + Trunc(V[3]);
  asm
    mov esi, A
    mov edi, B
    mov ebx, C
    mov eax, esi
    mov ecx, edi
    mov edx, ebx
    add eax, ecx
    add eax, edx
    mov C, eax
  end ['eax', 'ebx', 'ecx', 'edx', 'esi', 'edi'];
  R := R + C * 10000;
end;
function P(A: ShortInt; B: Boolean; C: Char; D: Word; E: SmallInt): Integer; assembler;
asm
  movsx eax, A
  movzx ecx, D
  add eax, ecx
  movsx ecx, E
  add eax, ecx
end;
function Big(A: QWord; B: Boolean): QWord; assembler;
asm
  mov ecx, eax
  mov eax, dword ptr [A]
  mov edx, dword ptr [A + 4]
  add eax, ecx
  adc edx, 0
end;
{ a variable that needs more alignment than the stack has, here and in a
  routine that can be expanded here }
function Inner(N: Single): Single;
var V: TWide; I: Integer;
begin
  for I := 1 to 8 do V[I] := N + I;
  GW := V * V;
  Inner := V[Trunc(N) + 1];
end;
function Wide(N: Integer): Integer;
var V: TWide; X: Integer; D: Double; I: Integer;
begin
  X := N; D := N;
  for I := 1 to 8 do V[I] := I;
  GW := V + V;
  X := X + Trunc(Inner(3));
  asm
    push 1
    push 2
    mov eax, X
    add eax, 5
    mov X, eax
    fld D
    fadd D
    fstp D
    pop eax
    pop eax
  end ['eax'];
  Wide := X + Trunc(D) + Trunc(V[3]);
end;
var
  O: TC;
  D: TBase;
  V, I, S, R: Integer;
begin
  writeln(Add(2, 3), ' ', Five(1, 2, 3, 4, 5));
  writeln(Mixed(10000000000, 1, 2.5, 20, 0.5, 65535), ' ', Half(3):0:2);
  writeln(Named(7), ' ', NamedReal(9):0:2, ' ', NamedByte(300));
  writeln(Globals(2), ' ', Calls(0), ' ', CallsPas);
  writeln(InC(4, 2), ' ', InStd(200, 1.5, 55));
  O := TC.Create; O.F := 30; writeln(O.M(11)); O.Free;
  V := 1; writeln(AttAdd(1, 2, 3, 4, V), ' ', V);
  S := 0; for I := 1 to 100000 do S := S + Five(1, 2, 3, 4, I) mod 7 + InStd(1, 2, 3); { the stack is balanced }
  writeln(S);
  Blocks;
  D := TDer.Create; writeln(D.V(3, 4)); D.Free;
  writeln(CallStd);
  Vec[0] := 1; NoArgs; writeln(Vec[0] > 1);
  Vec[0] := 1; Vec[1] := 2; Vec[2] := 3; Vec[3] := 4; writeln(Sum(Vec):0:1);
  All(R, 5); writeln(R);
  writeln(P(-3, true, 'x', 60000, -200));
  writeln(Big($FFFFFFFF, true));
  writeln(Wide(10), ' ', GW[4]:0:1);
end.
