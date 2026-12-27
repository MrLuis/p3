{ An asm block that pushes, in a routine with a vector of 32 bytes, or that
  calls one the optimizer expands in it: its variables are still found (see
  codegen/asm-frame.test). An array with a vector register, in Intel's syntax.
  REQUIRES: host-x86_64
  RUN: %p3 --mode=objfpc -O0 %s -o %t
  RUN: %t | diff - %S/asm-block-vectors.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/asm-block-vectors.expected
}
program asmblockvectors;
{$asmmode intel}
type
  TWide = vector[8] of Single;
  TArr = array[0..3] of Single;
var
  G: TWide;
  A: TArr = (1, 2, 3, 4);
  R: Single;

function Inner(N: Single): Single;
var
  V: TWide;
  I: Integer;
begin
  for I := 1 to 8 do V[I] := N + I;
  G := V * V;
  Inner := V[Trunc(N) + 1];
end;

function Wide(N: Integer): Integer;
var
  V: TWide;
  X, I: Integer;
  D: Double;
begin
  X := N;
  D := N;
  for I := 1 to 8 do V[I] := I;
  G := V + V;
  X := X + Trunc(Inner(3));
  asm
    push rbx
    push rbx
    mov eax, X
    add eax, 5
    mov X, eax
    movsd xmm0, D
    addsd xmm0, D
    movsd D, xmm0
    pop rbx
    pop rbx
  end ['eax', 'xmm0'];
  Wide := X + Trunc(D) + Trunc(V[3]);
end;

procedure Vectors;
var
  L: TArr;
  K: array[0..1] of Integer;
begin
  L := A;
  K[0] := 7;
  K[1] := 8;
  asm
    movups xmm0, L
    addps xmm0, xmm0
    movups L, xmm0
    cvtsi2ss xmm1, K
    addss xmm1, L
    movss R, xmm1
  end;
  writeln(L[0]:0:1, ' ', L[3]:0:1, ' ', R:0:1);
end;

begin
  writeln(Wide(10), ' ', G[4]:0:1);
  Vectors;
end.
