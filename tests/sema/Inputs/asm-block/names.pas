program names;
type R = record X, Y: Integer; end; RS = record S: AnsiString; end;
const S = 'text'; F = 1.5; K = 3;
var Glob: Integer;
procedure Outer(var V: Integer; const C: Integer; Str: AnsiString; Rec: R; Man: RS);
var L, I: Integer; B: Byte; D: array of Integer; Q: Int64;
  procedure Inner;
  begin
    asm
      movl L, %eax
    end;
  end;
begin
  asm
    movl foo, %eax
    blah %eax
    movl %eaxx, %eax
    movl K, %eax
    movl $L, %eax
    movl $F, %eax
    movl Str, %eax
    movl D, %eax
    movl Man, %eax
    movl Rec.Z, %eax
    movl (L), %eax
    movl L(%rax), %eax
    movl %eax, V
    movl %eax, C
    movl B, %eax
    jmp .Lnone
  end;
end;
begin
end.
