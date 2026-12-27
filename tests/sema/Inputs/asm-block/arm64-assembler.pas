program arm64assembler;
procedure P;
begin
  asm
    blah x0
    add x0, x1
    udot v0.4s, v1.16b, v2.16b
    ldr x0, [x1, #1000000]
  end;
end;
[Target('dotprod')]
procedure Q;
begin
  asm
    udot v0.4s, v1.16b, v2.16b
  end;
end;
begin
end.
