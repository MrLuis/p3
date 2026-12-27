program p;
type PInt = ^Integer;
var G: Integer;

function Add(A: Integer; const B: Integer; var C: Integer): Integer;
begin
  asm
    movl A, %eax
    addl B, %eax
    movq C, %rdx
  .Lagain:
    addl (%rdx), %eax
    addl $-1, G(%rip); jnz .Lagain
    movl %eax, Result
  end ['EAX', 'RDX'];
end;

[Target('avx2')]
function Any(A: Integer): Integer; inline;
begin
  asm
    movl A, %ebx
    vpxor %ymm0, %ymm0, %ymm0
    pushq %r12
    popq %r12
    movl %ebx, Result
  end;
end;

begin
  G := 1;
  writeln(Add(1, 2, G), Any(3))
end.
