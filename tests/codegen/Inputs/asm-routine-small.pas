program asmroutinesmall;
{$asmmode intel}
function Small(A: ShortInt; B: Word; C: Boolean): Integer; assembler; nostackframe;
asm
  lea eax, [ecx + edx]
  add eax, r8d
end;
begin
  writeln(Small(-3, 65535, true));
end.
