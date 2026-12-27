program e32;
{$asmmode intel}
var G: Integer;
function A(X: Integer): Integer; assembler; nostackframe;
asm
  mov rax, X
  mov r8d, 1
  movups xmm9, xmm0
end;
function B(X, Y, Z, W: Integer): Integer; assembler; nostackframe;
asm
  mov eax, W
  mov ebx, 1
end;
function C(var X: Integer): Integer; assembler;
asm
  mov eax, X
  mov ax, X
  syscall
  mov esi, eax
end;
{$asmmode att}
procedure D;
begin
  asm
    movq %rax, G
    movl %ebx, G
    movb %sil, G
  end ['eax', 'r8'];
  asm movl %ecx, G(%rip) end ['ebp'];
end;
begin D end.
