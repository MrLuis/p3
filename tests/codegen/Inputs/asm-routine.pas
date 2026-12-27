program asmroutine;
{$asmmode intel}
var
  Arr: array[0..3] of Integer;
  One: Integer;
function Sum(A: Integer; B: ShortInt; C: Boolean; D: Double; var E: Integer): Integer; assembler;
var L: Int64;
asm
  mov L, 1
  add One, 2
  movups xmm1, dqword ptr [rip + Arr]
  mov Result, eax
end;
{$asmmode att}
function Ms(A: Int64): Int64; assembler; nostackframe; ms_abi_default;
asm
  movq A, %rax
end;
function Pas(A: Int64): Int64; sysv_abi_default;
begin
  Pas := A
end;
function PasMs(A: Int64): Int64; ms_abi_default;
begin
  PasMs := A
end;
[Target('avx2')]
procedure Calls; assembler;
asm
  call Pas
  call PasMs
  call PasMs
end;
procedure Block;
begin
  asm
    call Pas
  end [];
end;
var N: Integer;
begin
  N := Sum(1, -1, true, 2, N) + Ms(3);
  Calls;
  Block;
end.
