program intel;
{$asmmode intel}
type TP = record X, Y: Integer; end;
const D = 1.5; K = 3;
var
  GA: array[0..3] of Integer;
  GI: Integer;
  GP: TP;
procedure P(var V: Integer);
var
  I: Integer; R: TP; C: Char; Q: Int64;
begin
  for I := 1 to 2 do
    asm
      mov I, 5
    end;
  asm
    mov eax, [GA + rcx*4]
    mov eax, [GI + R]
    mov eax, [GP.Z]
    mov eax, [GI - rax]
    mov eax, [K - GI]
    mov eax, [GI*2]
    mov [rax], 5
    mov eax, sizeof(Foo)
    mov eax, sizeof 5
    mov eax, 0fghh
    mov eax, NoSuch
    mov eax, D
    mov eax, TP
    jmp @Nowhere
  Loop:
    jmp Loop
  @L:
  @l:
    mov eax, 'ab'
    mov eax,, 1
    mov eax, 5 # 6
    mov eax, "5"
    mov K, eax
    mov V, eax
    mov eax, V.X
    mov eax, P
    mov eax, Q
    mov rax, R.X
    mov C, eax
    dd GI
    dw 'ab'
    .globl X
  end;
end;
begin
end.
