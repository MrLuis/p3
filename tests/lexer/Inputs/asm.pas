begin
  asm // nothing
    movl $'a', %EAX { a comment }; jmp .Lx
.Lx: .ascii "it's; %d"
  END ['eax'];
  asm(* *)end
end.
