{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcasm;
{$H+} { strings of any length (DIALECT.md section 2) }
{ What Sema needs to know about x86-64 to turn an asm block into LLVM's
  inline assembly: the registers, those a call may change, and the few
  instructions that change a register they do not name. LLVM's assembler
  knows the rest. A port of include/p3/Basic/AsmX86.h: the two have the same
  tables. }

interface

uses pcsys, pcutil;

{ The whole register that name (lower case, without '%') is, or is a part
  of: 'rax' for al, 'xmm3' for ymm3. '-': a register that is not tracked
  (rsp, rbp, rip, the segment registers). '': not a register. }
function x86WholeRegister(const name: string): string;
{ Whether a call may change the whole register reg (see x86WholeRegister).
  Every vector register counts: under Win64 a call keeps the low half of
  xmm6 to xmm15 only. }
function x86CallChanges(const reg: string; windows: boolean): boolean;
{ Whether a routine may end with another value in the whole register reg than
  it had: not in those it has to keep for its caller. }
function x86RoutineMayChange(const reg: string; windows: boolean): boolean;
{ The bytes of register name (lower case): 4 for eax, 0 if it is not a
  general register. }
function x86RegisterBytes(const name: string): longint;
{ The part of general register whole that has bytes bytes: edi for rdi and
  4. }
function x86PartOf(const whole: string; bytes: longint): string;
{ The registers instruction m (lower case) with operands operands changes
  without naming them, of those a routine must keep or that are easily
  forgotten; one blank between two. }
function x86HiddenRegisters(const m: string; operands: longint): string;
{ Whether w is a prefix, written before an instruction's name. }
function x86IsPrefix(const w: string): boolean;
{ Whether instruction m (AT&T) writes its last operand. Only the common
  ones: false is "not known to". }
function x86WritesLastOperand(const m: string): boolean;
{ Whether instruction m may change its destination, if that is a register:
  true for all but those that only compare, push or jump. }
function x86ChangesRegister(const m: string): boolean;
{ Whether instruction m (Intel) works on as many bytes of memory as its
  register operand has. }
function x86SizeOfRegister(const m: string): boolean;
{ What LLVM calls the size w (lower case) that stands before `ptr` (Intel),
  or ''. }
function x86SizeName(const w: string): string;
{ The directive of LLVM's for Free Pascal's (Intel) data directive w, or
  ''. }
function x86DataDirective(const w: string): string;
{ The bytes of memory instruction m (AT&T) works on, by its last letter
  (movl: 4), or 0 if that is not known. }
function x86OperandSize(const m: string): longint;
{ Whether w (lower case) is a directive an asm block may have: data and
  alignment, nothing that leaves the routine's code. }
function x86IsDirective(const w: string): boolean;
{ Whether list, of words with a blank before and after each, has w. }
function asmHasWord(const list, w: string): boolean;
{ s with its letters a to z in upper case }
function asmUpper(const s: string): string;

implementation

function asmUpper(const s: string): string;
var
  i: longint;
  u: string;
begin
  u := s;
  for i := 1 to length(u) do
    if (u[i] >= 'a') and (u[i] <= 'z') then
      u[i] := chr(ord(u[i]) - 32);
  asmUpper := u;
end;

function asmHasWord(const list, w: string): boolean;
begin
  asmHasWord := (w <> '') and (pos(' ' + w + ' ', list) > 0);
end;

function startsWith(const s, prefix: string): boolean;
begin
  startsWith := copy(s, 1, length(prefix)) = prefix;
end;

function x86WholeRegister(const name: string): string;
const
  rows = 6;
  wholes: array[1..rows] of string[3] = ('rax', 'rbx', 'rcx', 'rdx', 'rsi', 'rdi');
  parts: array[1..rows] of string[23] = (
    ' rax eax ax al ah ', ' rbx ebx bx bl bh ', ' rcx ecx cx cl ch ',
    ' rdx edx dx dl dh ', ' rsi esi si sil ', ' rdi edi di dil ');
var
  i: longint;
  r: string;

  { t is a number from lo to hi, without zeros before it }
  function number(const t: string; lo, hi: longint): boolean;
  var
    k, n: longint;
  begin
    if (t = '') or (length(t) > 2) or ((length(t) > 1) and (t[1] = '0')) then
      exit(false);
    n := 0;
    for k := 1 to length(t) do
    begin
      if (t[k] < '0') or (t[k] > '9') then
        exit(false);
      n := n * 10 + ord(t[k]) - ord('0');
    end;
    number := (n >= lo) and (n <= hi);
  end;

begin
  for i := 1 to rows do
    if asmHasWord(parts[i], name) then
      exit(wholes[i]);
  if asmHasWord(' rsp esp sp spl rbp ebp bp bpl rip eip cs ds es fs gs ss ', name) then
    exit('-');
  if name = 'st' then
    exit(name);
  if startsWith(name, 'xmm') or startsWith(name, 'ymm') or startsWith(name, 'zmm') then
  begin
    r := copy(name, 4, length(name));
    if number(r, 0, 31) then
      exit('xmm' + r);
    exit('');
  end;
  if startsWith(name, 'mm') then
  begin
    if number(copy(name, 3, length(name)), 0, 7) then
      exit(name);
    exit('');
  end;
  if startsWith(name, 'k') then
  begin
    if number(copy(name, 2, length(name)), 0, 7) then
      exit(name);
    exit('');
  end;
  if startsWith(name, 'r') then
  begin
    r := copy(name, 2, length(name));
    if (r <> '') and (r[length(r)] in ['d', 'w', 'b']) then
      r := copy(r, 1, length(r) - 1);
    if number(r, 8, 15) then
      exit('r' + r);
  end;
  x86WholeRegister := '';
end;

function x86CallChanges(const reg: string; windows: boolean): boolean;
begin
  if (reg = 'rsi') or (reg = 'rdi') then
    exit(not windows);
  x86CallChanges := asmHasWord(' rax rcx rdx r8 r9 r10 r11 ', reg) or
                    startsWith(reg, 'xmm') or startsWith(reg, 'k');
end;

function x86RoutineMayChange(const reg: string; windows: boolean): boolean;
begin
  if windows and startsWith(reg, 'xmm') then
    exit(not asmHasWord(' xmm6 xmm7 xmm8 xmm9 xmm10 xmm11 xmm12 xmm13 xmm14 xmm15 ',
                        reg));
  x86RoutineMayChange := x86CallChanges(reg, windows) or (reg = 'st') or
                         startsWith(reg, 'mm');
end;

function x86RegisterBytes(const name: string): longint;
var
  whole: string;
  last: char;
begin
  if (name = 'rsp') or (name = 'rbp') then
    exit(8);
  if (name = 'esp') or (name = 'ebp') then
    exit(4);
  whole := x86WholeRegister(name);
  if (whole = '') or (whole[1] <> 'r') then
    exit(0);
  if name = whole then
    exit(8);
  last := name[length(name)];
  if whole[2] in ['0'..'9'] then { r8 to r15 }
  begin
    if last = 'd' then
      exit(4);
    if last = 'w' then
      exit(2);
    exit(1);
  end;
  if name[1] = 'e' then
    exit(4);
  if (last = 'l') or (last = 'h') then
    exit(1);
  x86RegisterBytes := 2;
end;

function x86PartOf(const whole: string; bytes: longint): string;
var
  r: string;
begin
  if (bytes = 8) or startsWith(whole, 'xmm') then
    exit(whole);
  if whole[2] in ['0'..'9'] then { r8 to r15 }
  begin
    if bytes = 4 then
      exit(whole + 'd');
    if bytes = 2 then
      exit(whole + 'w');
    exit(whole + 'b');
  end;
  r := copy(whole, 2, length(whole));
  if bytes = 4 then
    exit('e' + r);
  if bytes = 2 then
    exit(r);
  if r[length(r)] = 'x' then
    exit(copy(r, 1, 1) + 'l');
  x86PartOf := r + 'l';
end;

{ Is m the instruction base, or that with a size's letter (AT&T)? }
function sized(const m, base: string): boolean;
begin
  sized := (m = base) or
           (startsWith(m, base) and (length(m) = length(base) + 1) and
            (m[length(m)] in ['b', 'w', 'l', 'q']));
end;

function x86HiddenRegisters(const m: string; operands: longint): string;
var
  base: string;
begin
  if m = 'cpuid' then
    exit('rax rbx rcx rdx');
  if m = 'rdtsc' then
    exit('rax rdx');
  if m = 'syscall' then
    exit('rax rcx r11');
  if asmHasWord(' cwd cdq cqo cwtd cltd cqto ', m) then
    exit('rdx');
  if operands = 1 then
    if sized(m, 'mul') or sized(m, 'imul') or sized(m, 'div') or sized(m, 'idiv') then
      exit('rax rdx');
  if (operands = 0) and (length(m) = 5) and (m[5] = 'd') then { (Intel's) }
    exit(x86HiddenRegisters(copy(m, 1, 4) + 'l', 0));
  if (length(m) = 5) and (m[5] in ['b', 'w', 'l', 'q']) then
  begin
    base := copy(m, 1, 4);
    if (base = 'movs') or (base = 'cmps') then
      exit('rsi rdi');
    if (base = 'stos') or (base = 'scas') then
      exit('rdi');
    if base = 'lods' then
      exit('rax rsi');
  end;
  x86HiddenRegisters := '';
end;

function x86IsPrefix(const w: string): boolean;
begin
  x86IsPrefix := asmHasWord(' rep repe repz repne repnz lock ', w);
end;

function x86WritesLastOperand(const m: string): boolean;
const
  n = 21;
  starts: array[1..n] of string[7] = (
    'mov', 'add', 'adc', 'sub', 'sbb', 'and', 'or', 'xor', 'inc', 'dec', 'neg',
    'not', 'pop', 'set', 'sh', 'sa', 'ro', 'rc', 'xchg', 'xadd', 'cmpxchg');
var
  i: longint;
begin
  for i := 1 to n do
    if startsWith(m, starts[i]) then
      exit(true);
  x86WritesLastOperand := false;
end;

function x86ChangesRegister(const m: string): boolean;
begin
  x86ChangesRegister := not (
    sized(m, 'cmp') or sized(m, 'test') or sized(m, 'push') or sized(m, 'bt') or
    startsWith(m, 'ucomis') or startsWith(m, 'comis') or startsWith(m, 'vucomis') or
    startsWith(m, 'vcomis') or startsWith(m, 'ptest') or startsWith(m, 'vptest') or
    startsWith(m, 'vtest') or startsWith(m, 'kortest') or startsWith(m, 'ktest') or
    startsWith(m, 'prefetch') or startsWith(m, 'nop') or startsWith(m, 'call') or
    startsWith(m, 'j'));
end;

function x86SizeOfRegister(const m: string): boolean;
begin
  x86SizeOfRegister :=
    asmHasWord(' mov add adc sub sbb and or xor cmp test xchg xadd cmpxchg imul ' +
               'bsf bsr popcnt tzcnt lzcnt ', m) or startsWith(m, 'cmov');
end;

function x86SizeName(const w: string): string;
begin
  if (w = 'dqword') or (w = 'oword') then
    exit('xmmword');
  if w = 'yword' then
    exit('ymmword');
  if w = 'zword' then
    exit('zmmword');
  if w = 'tword' then
    exit('tbyte');
  if asmHasWord(' byte word dword fword qword tbyte xmmword ymmword zmmword ', w) then
    exit(w);
  x86SizeName := '';
end;

function x86DataDirective(const w: string): string;
begin
  x86DataDirective := '';
  if w = 'db' then
    x86DataDirective := '.byte'
  else if w = 'dw' then
    x86DataDirective := '.short'
  else if w = 'dd' then
    x86DataDirective := '.long'
  else if w = 'dq' then
    x86DataDirective := '.quad';
end;

function x86OperandSize(const m: string): longint;
begin
  if (length(m) >= 3) and
     asmHasWord(' mov add adc sub sbb and or xor cmp test xchg xadd inc dec neg not ',
                copy(m, 1, length(m) - 1)) then
    case m[length(m)] of
      'b': exit(1);
      'w': exit(2);
      'l': exit(4);
      'q': exit(8);
    end;
  x86OperandSize := 0;
end;

function x86IsDirective(const w: string): boolean;
begin
  x86IsDirective := asmHasWord(' .byte .word .short .long .int .quad .ascii .asciz ' +
                               '.align .balign .p2align .zero .skip ', w);
end;

end.
