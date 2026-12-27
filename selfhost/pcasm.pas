{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcasm;
{$H+} { strings of any length (DIALECT.md section 2) }
{ What Sema needs to know about x86-64 to turn an asm block into LLVM's
  inline assembly: the registers, those a call may change, and the few
  instructions that change a register they do not name. LLVM's assembler
  knows the rest. A port of include/p3/Basic/AsmX86.h: the two have the same
  tables. And the same of ARM64 (AsmArm64.h). }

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
{ Is name (lower case) a register that 32-bit x86 has too? (Not rax, sil, r8
  or xmm8.) }
function x86IsIn32(const name: string): boolean;
{ --- ARM64 --- }
{ The whole register that name (lower case) is, or is a part of: 'x3' for w3,
  'v8' for d8 and v8.16b. '-': one that asm must keep and that is not
  tracked (sp, the frame pointer, x18, which macOS and Windows reserve), or
  the zero register. '': not a register. }
function armWholeRegister(const name: string): string;
{ Whether a call may change register reg (whole) }
function armCallChanges(const reg: string): boolean;
{ Whether a routine may leave register reg (whole) changed; of v8 to v15 the
  low half is the caller's }
function armRoutineMayChange(const reg: string): boolean;
{ The bytes of register name (lower case); 0: of no one size, or none }
function armRegisterBytes(const name: string): longint;
{ Whether w (lower case) is a shift or an extension, as the third operand or
  an address may have it. There it wins over Pascal's names. }
function armIsShift(const w: string): boolean;
{ Whether w (lower case) is a condition, and m an instruction that has one as
  an operand (csel, cset, ccmp) }
function armIsCondition(const w, m: string): boolean;
{ Whether instruction m has operands with names of its own (of system
  registers, of barriers, of ways to prefetch) }
function armHasOwnWords(const m: string): boolean;
{ Whether instruction m writes memory, its last operand }
function armWritesMemory(const m: string): boolean;
{ Whether the last operand of instruction m can be a place in memory }
function armHasMemory(const m: string): boolean;
{ The bytes of memory that a load or store m with one register of bytes
  bytes works on; 0: another instruction, or not known }
function armMemoryBytes(const m: string; bytes: longint): longint;
{ How many of its first registers instruction m changes }
function armChangedRegisters(const m: string): longint;
{ The register that instruction m changes without naming it, or '' }
function armHiddenRegister(const m: string): string;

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

function x86IsIn32(const name: string): boolean;
var
  kind: string;
begin
  kind := copy(name, 1, 3);
  if (kind = 'xmm') or (kind = 'ymm') or (kind = 'zmm') then
    x86IsIn32 := (length(name) = 4) and (name[4] in ['0'..'7'])
  else
    x86IsIn32 := (copy(name, 1, 1) <> 'r') and (name <> 'sil') and (name <> 'dil') and
                 (name <> 'spl') and (name <> 'bpl');
end;

{ Whether name is a letter of kinds and a number from 0 to last }
function armNumbered(const name, kinds: string; last: longint): boolean;
var
  k, n: longint;
begin
  if (length(name) < 2) or (length(name) > 3) or (pos(copy(name, 1, 1), kinds) = 0) or
     ((length(name) = 3) and (name[2] = '0')) then
    exit(false);
  n := 0;
  for k := 2 to length(name) do
  begin
    if (name[k] < '0') or (name[k] > '9') then
      exit(false);
    n := n * 10 + ord(name[k]) - ord('0');
  end;
  armNumbered := n <= last;
end;

function armWholeRegister(const name: string): string;
var
  v: string;
begin
  if name = 'lr' then
    exit('x30');
  if name = 'ip0' then
    exit('x16');
  if name = 'ip1' then
    exit('x17');
  if asmHasWord(' sp wsp xzr wzr fp x29 w29 x18 w18 ', name) then
    exit('-');
  if armNumbered(name, 'xw', 30) then
    exit('x' + copy(name, 2, length(name)));
  v := name;
  if pos('.', name) > 0 then { v0.16b, z3.s }
  begin
    v := copy(name, 1, pos('.', name) - 1);
    if armNumbered(v, 'vz', 31) then
      exit('v' + copy(v, 2, length(v)));
  end
  else if armNumbered(v, 'vqdshbz', 31) then
    exit('v' + copy(v, 2, length(v)));
  if armNumbered(v, 'p', 15) then
    exit(v);
  armWholeRegister := '';
end;

{ The number of register reg (whole) }
function armNumber(const reg: string): longint;
var
  k, n: longint;
begin
  n := 0;
  for k := 2 to length(reg) do
    n := n * 10 + ord(reg[k]) - ord('0');
  armNumber := n;
end;

function armCallChanges(const reg: string): boolean;
begin
  armCallChanges := (reg[1] <> 'x') or (armNumber(reg) < 18) or (armNumber(reg) = 30);
end;

function armRoutineMayChange(const reg: string): boolean;
var
  n: longint;
begin
  n := armNumber(reg);
  if reg[1] = 'x' then
    armRoutineMayChange := n < 18
  else
    armRoutineMayChange := (reg[1] = 'p') or (n < 8) or (n > 15);
end;

function armRegisterBytes(const name: string): longint;
begin
  armRegisterBytes := 0;
  if (name = 'wzr') or armNumbered(name, 'ws', 31) then
    armRegisterBytes := 4
  else if (name = 'xzr') or (name = 'lr') or (name = 'fp') or
          armNumbered(name, 'xd', 31) then
    armRegisterBytes := 8
  else if armNumbered(name, 'q', 31) then
    armRegisterBytes := 16
  else if armNumbered(name, 'h', 31) then
    armRegisterBytes := 2
  else if armNumbered(name, 'b', 31) then
    armRegisterBytes := 1;
end;

function armIsShift(const w: string): boolean;
begin
  armIsShift := asmHasWord(' lsl lsr asr ror msl uxtb uxth uxtw uxtx sxtb sxth sxtw ' +
                           'sxtx mul vl ', w);
end;

function armIsCondition(const w, m: string): boolean;
begin
  armIsCondition := asmHasWord(' eq ne cs hs cc lo mi pl vs vc hi ls ge lt gt le al nv ',
                               w) and
                    (startsWith(m, 'cs') or startsWith(m, 'cc') or
                     startsWith(m, 'cin') or startsWith(m, 'cne') or
                     startsWith(m, 'fcs') or startsWith(m, 'fcc'));
end;

function armHasOwnWords(const m: string): boolean;
begin
  armHasOwnWords := asmHasWord(' mrs msr dmb dsb isb tsb psb csdb hint bti prfm prfum ' +
                               'dc ic at tlbi sys sysl smstart smstop ptrue ptrues ', m);
end;

{ An atomic instruction that reads and writes memory (ldadd, swp, cas)? }
function armIsAtomic(const m: string): boolean;
begin
  armIsAtomic := startsWith(m, 'cas') or startsWith(m, 'swp') or
                 startsWith(m, 'ldadd') or startsWith(m, 'ldclr') or
                 startsWith(m, 'ldeor') or startsWith(m, 'ldset') or
                 startsWith(m, 'ldsmax') or startsWith(m, 'ldsmin') or
                 startsWith(m, 'ldumax') or startsWith(m, 'ldumin');
end;

function armWritesMemory(const m: string): boolean;
begin
  armWritesMemory := startsWith(m, 'st') or armIsAtomic(m);
end;

function armHasMemory(const m: string): boolean;
begin
  armHasMemory := startsWith(m, 'ld') or startsWith(m, 'prf') or armWritesMemory(m);
end;

function armMemoryBytes(const m: string; bytes: longint): longint;
const
  prefixes: array[1..8] of string[7] = ('ldapur', 'stlur', 'ldar', 'ldur', 'stur',
                                        'stlr', 'ldr', 'str');
var
  i: longint;
  rest: string;
begin
  armMemoryBytes := 0;
  for i := 1 to 8 do
    if startsWith(m, prefixes[i]) then
    begin
      rest := copy(m, length(prefixes[i]) + 1, length(m));
      if rest = '' then
        exit(bytes);
      if (rest = 'b') or (rest = 'sb') then
        exit(1);
      if (rest = 'h') or (rest = 'sh') then
        exit(2);
      if rest = 'sw' then
        exit(4);
      exit;
    end;
end;

function armChangedRegisters(const m: string): longint;
begin
  if asmHasWord(' tbl tbx ', m) or armIsAtomic(m) then
    armChangedRegisters := 1
  else if startsWith(m, 'st') or startsWith(m, 'b.') or startsWith(m, 'cmp') or
     startsWith(m, 'cmn') or startsWith(m, 'ccm') or startsWith(m, 'fcmp') or
     startsWith(m, 'fccmp') or startsWith(m, 'cb') or startsWith(m, 'tb') or
     startsWith(m, 'ret') or startsWith(m, 'prf') or
     asmHasWord(' b bl br blr tst msr dc ic ', m) then
    armChangedRegisters := 0
  else if startsWith(m, 'ldp') or startsWith(m, 'ldnp') or startsWith(m, 'ldxp') or
          startsWith(m, 'ldaxp') then
    armChangedRegisters := 2
  else
    armChangedRegisters := 1;
end;

function armHiddenRegister(const m: string): string;
begin
  if (m = 'bl') or startsWith(m, 'blr') then
    armHiddenRegister := 'x30'
  else if m = 'svc' then { (a system call's result) }
    armHiddenRegister := 'x0'
  else
    armHiddenRegister := '';
end;

end.
