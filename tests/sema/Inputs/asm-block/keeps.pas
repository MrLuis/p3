program keeps;
{$asmmode intel}
{ RAX, RCX, R10 and XMM0 can be changed; a register pushed and popped is kept,
  and so is one that the frame keeps }
function F(A: Integer): Integer; assembler;
var Saved: Int64;
asm
  mov eax, A
  mov esi, eax
  mov ebx, eax
  movaps xmm6, xmm0
  push r12
  mov r12, 1
  pop r12
  mov [Saved], r13
  mov r13, 1
  mov r13, [Saved]
  cmp r14, 1
end;
begin
end.
