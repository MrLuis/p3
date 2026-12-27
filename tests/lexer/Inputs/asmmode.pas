program p;
{$asmmode att}
{$AsmMode GAS}
{$asmmode default}
{$asmmode intel}
{$push}
{$asmmode att}
{$pop}
{$asmmode standard}
begin
  asm
  @L: mov eax, [X.Y + 1Fh] { a comment }
  @@end: vaddps zmm0{k1}{z}, zmm1, zmm2
    jmp @l
  end;
end.
