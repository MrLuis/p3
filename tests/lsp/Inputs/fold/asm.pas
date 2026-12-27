program p;
{$asmmode intel}
procedure Q(Count: integer);
begin
  asm
    mov eax, Count
  @end:
    jmp @end
  end;
  Q(Count);
end;
function F(Count: integer): integer; assembler;
asm
  mov eax, Count // Count
@end:
end;
begin
end.
