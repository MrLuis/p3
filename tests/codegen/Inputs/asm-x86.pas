program asmx86;
type
  TV = array[0..3] of Single;
var
  G: Integer;
  GA: TV;
{$asmmode intel}
function Reg(A: Byte; Q: Int64; var B: Integer; C: Word; D, E: Integer): Integer; assembler;
var L: Integer;
asm
  mov ecx, [B]
  mov L, ecx
  add eax, D
  add eax, G
  mov dword ptr Q, eax
end;
function C(A: Integer; D: Double): Double; cdecl; assembler;
asm
  fld D
end;
function Std(A: SmallInt; B: Integer): Int64; stdcall; assembler;
asm
  mov dword ptr Result, 1
end;
{$asmmode att}
function Att(A, B, C, D: Integer): Single; assembler;
asm
  addl D, A
  movl %eax, G
  movl %ecx, GA+4
  flds GA
  fstps Result
end;
procedure Calls; assembler; nostackframe;
asm
  call Reg
  call C
  call Std
end;
{$asmmode intel}
procedure Block;
var V: TV;
begin
  V := GA;
  asm
    movups xmm0, V
    cvtsi2ss xmm1, V
    mov eax, 1
    movups [GA + ecx], xmm0
  end;
end;
procedure Changes;
begin
  asm nop end ['ebx', 'xmm7'];
end;
var
  I: Integer;
begin
  I := 1;
  writeln(Reg(1, 2, I, 3, 4, 5), C(1, 2), Std(1, 2), Att(1, 2, 3, 4));
  Calls;
  Block;
  Changes;
end.
