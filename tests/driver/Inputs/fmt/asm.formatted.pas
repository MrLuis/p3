program p;
function F(A: integer): integer;
  assembler;
  ms_abi_default;
  nostackframe;
asm
  jmp @end
    @Loop:   mov eax,A   // as written
  @end:  jmp @loop
end;
procedure G;
begin
  asm @end: nop end;
  if A then begin B end;
end;
begin
end.
