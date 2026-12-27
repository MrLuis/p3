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
{ The registers instruction m (lower case) changes without naming them, of
  those a routine must keep or that are easily forgotten; one blank between
  two. }
function x86HiddenRegisters(const m: string): string;
{ Whether w is a prefix, written before an instruction's name. }
function x86IsPrefix(const w: string): boolean;
{ Whether instruction m (AT&T) writes its last operand. Only the common
  ones: false is "not known to". }
function x86WritesLastOperand(const m: string): boolean;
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

function x86HiddenRegisters(const m: string): string;
var
  base: string;
begin
  if m = 'cpuid' then
    exit('rax rbx rcx rdx');
  if m = 'rdtsc' then
    exit('rax rdx');
  if m = 'syscall' then
    exit('rax rcx r11');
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
