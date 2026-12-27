program assembler;
var X: Integer;
begin
  asm
    movl X, %eax
    blah %eax
    movl %eaxx, %eax
    movl $5
  .Lok: jmp .Lok
    movl X, X
  end;
end.
