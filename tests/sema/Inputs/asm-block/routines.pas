program routines;
{$asmmode intel}
type
  TR = record A, B: Integer; Q: Int64; S: AnsiString; end;
  TP = record X, Y: Integer; end;
  TC = class
    F: Integer;
    constructor Create;
    function M(A: Integer): Integer;
  end;
var
  GI: Integer;
threadvar
  TV: Integer;
procedure CProc; cdecl; external;
constructor TC.Create; assembler;
asm
end;
function TC.M(A: Integer): Integer; assembler;
asm
  mov eax, [Self].F
  mov eax, F
end;
function Local(A: Integer): Integer; assembler; nostackframe;
var L: Integer;
asm
  mov eax, L
  mov Result, eax
end;
function OnStack(A, B, C, D, E, F, G: Integer): Integer; assembler; nostackframe;
asm
  mov eax, G
end;
function ByValue(P: TP): Integer; assembler; asm end;
function SmallConst(const P: TP): Integer; assembler; asm end;
function Open(const A: array of Integer): Integer; assembler; asm end;
function Str: AnsiString; assembler; asm end;
function Outer(A: Integer): Integer;
  function Inner: Integer; assembler;
  asm
    mov eax, A
  end;
begin
  Result := Inner
end;
function Other(A: Integer; P: TC): Integer; assembler;
var R: TR;
asm
  mov eax, TV
  mov eax, R.A
  mov eax, A.X
  mov eax, P.F
  call CProc
  call Inner
  call WriteLn
  mov eax, Open
end;
function Keeps(A: Integer): Integer; assembler;
asm
  mov ebx, 5
  push r12
  mov r12, 1
  pop r12
  mov [rbp - 8], r13
  mov r13, 1
  mov r13, [rbp - 8]
  cmp r14d, 1
end ['eax'];
begin
end.
