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
    ld1 {v0.4s-v3.4s}, [x0] { v1.4s here }
    tbl v0.16b, { v1.16b, v2.16b }, v3.16b {v1.4x}{v1}
  end;
end.
