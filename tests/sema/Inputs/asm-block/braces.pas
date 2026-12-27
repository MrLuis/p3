program braces;
var X: Integer;
begin
  asm
    vaddps %zmm1, %zmm2, %zmm0{%k1}{z}
    vaddps X{1to16}, %zmm2, %zmm0
    vaddps {rn-sae}, %zmm1, %zmm2, %zmm0
    {$ifdef NEVER} blah {%k1} {$else} movl $1, X {$endif}
    nop {z is a comment} { a k1 } {1to3} {%k9}
  end;
end.
