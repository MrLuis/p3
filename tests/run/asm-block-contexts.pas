{ asm blocks in places where a mistake would show: a method, a generic's
  method, a try block, an inline routine called twice (its labels), a lambda,
  the main code with globals, a pointer to a variable, more operands than a
  call has registers, and a range the compiler knew before the block.
  REQUIRES: host-x86_64
  RUN: %p3 --mode=objfpc -O0 %s -o %t
  RUN: %t | diff - %S/asm-block-contexts.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/asm-block-contexts.expected
  RUN: %p3 --mode=objfpc -O3 --fno-range-checks --fno-overflow-checks %s -o %t.unchecked
  RUN: %t.unchecked | diff - %S/asm-block-contexts.expected
}
program asmcontexts;
uses SysUtils;
type
  TSmall = 0..9;
  PInt = ^Integer;
  TBox = class
    V: Integer;
    function Twice(A: Integer): Integer;
  end;
  generic TG<T> = class
    function Id(A: T): T;
  end;
  TGI = specialize TG<Int64>;
var
  G: Integer = 7;
  GP: PInt;
  H: Int64;
threadvar
  TV: Integer;

function TBox.Twice(A: Integer): Integer;
var T: Integer;
begin
  T := V;
  asm
    movl T, %eax
    addl A, %eax
    movl %eax, Result
  end;
end;

function TG.Id(A: T): T;
begin
  asm
  .Lone:
    movq A, %rax
    movq %rax, Result
  end;
end;

{ the range of S is known before the block, and not after }
function Ranges: Integer;
var S: TSmall; I, N: Integer; A: array[0..9] of Integer;
begin
  for I := 0 to 9 do A[I] := I * I;
  S := 3; N := 0;
  for I := 1 to 4 do begin
    asm
      movl N, %eax
      addl $2, %eax
      movl %eax, N
    end;
    Inc(N, 0);
  end;
  Result := A[S] + A[N];
end;

function Caught: Integer;
var N: Integer;
begin
  N := 1;
  try
    asm
      movl $11, N
    end;
    raise Exception.Create('x');
  except
    Result := N;
  end;
end;

{ through a pointer the block is not given by name }
function Pointed: Integer;
var N: Integer; P: PInt;
begin
  N := 1;
  P := @N;
  asm
    movq P, %rax
    movl $12, (%rax)
  end;
  Result := N;
end;

function Loop(N: Integer): Integer; inline;
begin
  Result := 0;
  asm
    movl N, %ecx
  .Lagain:
    addl $3, Result
    decl %ecx
    jnz .Lagain
  end;
end;

{ more operands than a call has registers }
function Many(A, B, C, D, E, F, G1, H1: Integer): Integer;
var I, J: Integer;
begin
  I := 100; J := 1000;
  asm
    movl A, %eax
    addl B, %eax
    addl C, %eax
    addl D, %eax
    addl E, %eax
    addl F, %eax
    addl G1, %eax
    addl H1, %eax
    addl I, %eax
    addl J, %eax
    addl G, %eax
    movl %eax, Result
  end;
end;

function Bytes(B: Byte; W: Word; C: Char; Q: Boolean): Integer;
begin
  asm
    movzbl B, %eax
    movzwl W, %ecx
    addl %ecx, %eax
    movzbl C, %ecx
    addl %ecx, %eax
    movzbl Q, %ecx
    addl %ecx, %eax
    movl %eax, Result
  end;
end;

function CpuId0: Integer;
var A, K1, K2: Integer;
begin
  K1 := ParamCount + 5; K2 := ParamCount + 6;
  asm
    xorl %eax, %eax
    cpuid
    movl %eax, A
  end;
  if A > 0 then Result := K1 * K2 else Result := 0;
end;

type TF = reference to function(X: Integer): Integer;
var
  Box: TBox; GI: TGI; M: Integer; L: TF;
begin
  Box := TBox.Create; Box.V := 20;
  writeln(Box.Twice(2));
  Box.Free;
  GI := TGI.Create;
  writeln(GI.Id(1234567890123));
  GI.Free;
  writeln(Ranges);
  writeln(Caught, ' ', Pointed, ' ', Loop(5), ' ', Loop(6));
  writeln(Many(1, 2, 3, 4, 5, 6, 7, 8));
  writeln(Bytes(1, 300, 'A', True));
  writeln(CpuId0);
  asm
    movl G(%rip), %eax
    addl $1, %eax
    movl %eax, G
    movl $77, TV
    movq $-1, H
  end;
  writeln(G, ' ', TV, ' ', H);
  GP := @G;
  asm
    movq GP, %rax
    addl $5, (%rax)
  end;
  writeln(G);
  M := 4;
  L := function(X: Integer): Integer =>
    begin
      var Y: Integer := X + M;
      asm
        addl $1, Y
      end;
      Result := Y;
    end;
  writeln(L(10));
end.
