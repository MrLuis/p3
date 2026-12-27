program text;
procedure Outer;
var L, I: Integer;
begin
  asm
    .globl x
    1: nop
    foo: nop
  .La:
  .La:
    call Outer
    movl 5
    nop # c
    movb $'ab', %al
    "text"
    movl L, L
  end;
  for I := 1 to 3 do
    asm
      movl %eax, I
      movl %ebx, L
    end ['EAX'];
  asm
    cpuid
  end ['EAX', 'FOO', 'RSP'];
end;
begin
end.
