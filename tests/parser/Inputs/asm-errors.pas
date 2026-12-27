program p;
begin
  asm nop end [EAX];
  asm nop end ['EAX', ];
  asm nop end ['EAX' 'EBX'];
  asm
    .ascii "never closed
  end;
  if X then asm nop end else asm nop end
end.
