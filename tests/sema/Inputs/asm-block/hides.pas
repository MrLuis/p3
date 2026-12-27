program hides;
{$asmmode intel}
const CL = 3;
function F(AL, DI: Integer): Integer; assembler; nostackframe;
asm
  mov eax, edi
  add al, 1
  add al, 2
  mov cl, 4
end;
begin
  writeln(F(1, CL));
end.
