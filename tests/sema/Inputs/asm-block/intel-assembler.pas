program intelassembler;
{$asmmode intel}
function A(X: Integer): Integer; assembler;
var L: Integer;
asm
  mov L, X
  foo eax, 1
  mov eax, bl
@x: mov rax, X
end;
function B(X: Integer): Integer; assembler; nostackframe; ms_abi_default;
asm
  .align 16
  mov eax, X; bar
  { a comment } mov 3, eax
end;
begin
  asm
    vaddps zmm1{k1}{z}, zmm2, zmm3
    mov 3, eax
  end;
end.
