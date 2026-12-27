program p;
var X: Integer;
begin
  asm
    movl X, %eax ; incl %eax

    movl %eax, X
  end ['EAX', 'rbx'];
  asm nop end;
  asm end []
end.
