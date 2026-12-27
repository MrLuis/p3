// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- AsmX86.h - x86-64 facts for asm blocks -------------------*- C++ -*-===//
//
// What Sema needs to know about x86-64 to turn an `asm` block into LLVM's
// inline assembly: the registers, those a call may change, and the few
// instructions that change a register they do not name. LLVM's assembler
// knows the rest. Another processor gets a header like this one.
// The self-hosted compiler has the same tables in selfhost/pcasm.pas.
//
//===----------------------------------------------------------------------===//

#ifndef P3_BASIC_ASMX86_H
#define P3_BASIC_ASMX86_H

#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/StringExtras.h"
#include "llvm/ADT/StringRef.h"
#include <string>

namespace p3::x86 {

/// The whole register that Name (lower case, without '%') is, or is a part
/// of: "rax" for al, "xmm3" for ymm3. "-": a register that is not tracked
/// (rsp, rbp, rip, the segment registers). Empty: not a register.
inline std::string wholeRegister(llvm::StringRef Name) {
  static const char *const Table[][6] = {
      {"rax", "eax", "ax", "al", "ah", ""},
      {"rbx", "ebx", "bx", "bl", "bh", ""},
      {"rcx", "ecx", "cx", "cl", "ch", ""},
      {"rdx", "edx", "dx", "dl", "dh", ""},
      {"rsi", "esi", "si", "sil", "", ""},
      {"rdi", "edi", "di", "dil", "", ""},
      {"-", "rsp", "esp", "sp", "spl", ""},
      {"-", "rbp", "ebp", "bp", "bpl", ""},
      {"-", "rip", "eip", "", "", ""},
      {"-", "cs", "ds", "es", "fs", "gs"},
      {"-", "ss", "", "", "", ""},
      {"st", "", "", "", "", ""},
  };
  if (Name.empty())
    return "";
  for (const auto &Row : Table)
    for (const char *N : Row)
      if (Name == N)
        return Row[0] == llvm::StringRef("-") ? "-" : Row[0];
  auto Number = [](llvm::StringRef T, unsigned Lo, unsigned Hi) {
    unsigned N;
    return !T.empty() && (T.size() == 1 || T[0] != '0') &&
           !T.getAsInteger(10, N) && N >= Lo && N <= Hi;
  };
  llvm::StringRef R = Name;
  if (R.consume_front("xmm") || R.consume_front("ymm") ||
      R.consume_front("zmm"))
    return Number(R, 0, 31) ? ("xmm" + R).str() : "";
  if (R.consume_front("mm"))
    return Number(R, 0, 7) ? Name.str() : "";
  if (R.consume_front("k"))
    return Number(R, 0, 7) ? Name.str() : "";
  if (R.consume_front("r")) {
    if (R.ends_with("d") || R.ends_with("w") || R.ends_with("b"))
      R = R.drop_back();
    return Number(R, 8, 15) ? ("r" + R).str() : "";
  }
  return "";
}

/// Whether a call may change the whole register Reg (see wholeRegister).
/// Every vector register counts: under Win64 a call keeps the low half of
/// xmm6 to xmm15 only.
inline bool callChanges(llvm::StringRef Reg, bool Windows) {
  if (Reg == "rsi" || Reg == "rdi")
    return !Windows;
  return Reg == "rax" || Reg == "rcx" || Reg == "rdx" || Reg == "r8" ||
         Reg == "r9" || Reg == "r10" || Reg == "r11" ||
         Reg.starts_with("xmm") || Reg.starts_with("k");
}

/// Whether a routine may end with another value in the whole register Reg
/// than it had: not in those it has to keep for its caller.
inline bool routineMayChange(llvm::StringRef Reg, bool Windows) {
  if (Windows && Reg.starts_with("xmm")) {
    unsigned N;
    return Reg.drop_front(3).getAsInteger(10, N) || N < 6 || N > 15;
  }
  return callChanges(Reg, Windows) || Reg == "st" || Reg.starts_with("mm");
}

/// The bytes of register Name (lower case): 4 for eax, 0 if it is not a
/// general register.
inline unsigned registerBytes(llvm::StringRef Name) {
  std::string Whole = wholeRegister(Name);
  if (Name == "rsp" || Name == "rbp")
    return 8;
  if (Name == "esp" || Name == "ebp")
    return 4;
  if (Whole.empty() || Whole[0] != 'r')
    return 0;
  if (Name == Whole)
    return 8;
  if (llvm::isDigit(Whole[1])) // r8 to r15
    return Name.back() == 'd' ? 4 : Name.back() == 'w' ? 2 : 1;
  if (Name[0] == 'e')
    return 4;
  return Name.back() == 'l' || Name.back() == 'h' ? 1 : 2;
}

/// The part of general register Whole that has Bytes bytes: "edi" for rdi
/// and 4.
inline std::string partOf(llvm::StringRef Whole, unsigned Bytes) {
  if (Bytes == 8 || Whole.starts_with("xmm"))
    return Whole.str();
  if (llvm::isDigit(Whole[1])) // r8 to r15
    return (Whole + (Bytes == 4 ? "d" : Bytes == 2 ? "w" : "b")).str();
  llvm::StringRef R = Whole.drop_front();
  if (Bytes == 4)
    return ("e" + R).str();
  if (Bytes == 2)
    return R.str();
  return R.ends_with("x") ? (R.take_front(1) + "l").str() : (R + "l").str();
}

/// The registers instruction Mnemonic (lower case) with Operands operands
/// changes without naming them, of those a routine must keep or that are
/// easily forgotten; one blank between two.
inline llvm::StringRef hiddenRegisters(llvm::StringRef Mnemonic,
                                       size_t Operands) {
  if (Mnemonic == "cpuid")
    return "rax rbx rcx rdx";
  if (Mnemonic == "rdtsc")
    return "rax rdx";
  if (Mnemonic == "syscall")
    return "rax rcx r11";
  if (Mnemonic == "cwd" || Mnemonic == "cdq" || Mnemonic == "cqo" ||
      Mnemonic == "cwtd" || Mnemonic == "cltd" || Mnemonic == "cqto")
    return "rdx";
  if (Operands == 1)
    for (llvm::StringRef S : {"mul", "imul", "div", "idiv"})
      if (Mnemonic == S || (Mnemonic.size() == S.size() + 1 &&
                            Mnemonic.starts_with(S) &&
                            llvm::StringRef("bwlq").contains(Mnemonic.back())))
        return "rax rdx";
  if (Operands == 0 && Mnemonic.size() == 5 && Mnemonic[4] == 'd') // (Intel's)
    return hiddenRegisters((Mnemonic.drop_back() + "l").str(), 0);
  for (llvm::StringRef S : {"movs", "cmps"})
    if (Mnemonic.size() == 5 && Mnemonic.starts_with(S) &&
        llvm::StringRef("bwlq").contains(Mnemonic[4]))
      return "rsi rdi";
  for (llvm::StringRef S : {"stos", "scas"})
    if (Mnemonic.size() == 5 && Mnemonic.starts_with(S) &&
        llvm::StringRef("bwlq").contains(Mnemonic[4]))
      return "rdi";
  if (Mnemonic.size() == 5 && Mnemonic.starts_with("lods") &&
      llvm::StringRef("bwlq").contains(Mnemonic[4]))
    return "rax rsi";
  return "";
}

/// Whether W is a prefix, written before an instruction's name.
inline bool isPrefix(llvm::StringRef W) {
  return W == "rep" || W == "repe" || W == "repz" || W == "repne" ||
         W == "repnz" || W == "lock";
}

/// Whether instruction Mnemonic (AT&T) writes its last operand. Only the
/// common ones: false is "not known to".
inline bool writesLastOperand(llvm::StringRef Mnemonic) {
  for (llvm::StringRef S :
       {"mov", "add", "adc", "sub", "sbb", "and", "or", "xor", "inc", "dec",
        "neg", "not", "pop", "set", "sh", "sa", "ro", "rc", "xchg", "xadd",
        "cmpxchg"})
    if (Mnemonic.starts_with(S))
      return true;
  return false;
}

/// Whether instruction Mnemonic may change its destination, if that is a
/// register: true for all but those that only compare, push or jump.
inline bool changesRegister(llvm::StringRef Mnemonic) {
  for (llvm::StringRef S : {"cmp", "test", "push", "bt"})
    if (Mnemonic == S || (Mnemonic.size() == S.size() + 1 &&
                          Mnemonic.starts_with(S) &&
                          llvm::StringRef("bwlq").contains(Mnemonic.back())))
      return false;
  for (llvm::StringRef S : {"ucomis", "comis", "vucomis", "vcomis", "ptest",
                            "vptest", "vtest", "kortest", "ktest", "prefetch",
                            "nop", "call", "j"})
    if (Mnemonic.starts_with(S))
      return false;
  return true;
}

/// Whether instruction Mnemonic (Intel) works on as many bytes of memory as
/// its register operand has.
inline bool sizeOfRegister(llvm::StringRef Mnemonic) {
  for (llvm::StringRef S : {"mov", "add", "adc", "sub", "sbb", "and", "or",
                            "xor", "cmp", "test", "xchg", "xadd", "cmpxchg",
                            "imul", "bsf", "bsr", "popcnt", "tzcnt", "lzcnt"})
    if (Mnemonic == S)
      return true;
  return Mnemonic.starts_with("cmov");
}

/// What LLVM calls the size W (lower case) that stands before `ptr` (Intel),
/// or empty.
inline llvm::StringRef sizeName(llvm::StringRef W) {
  if (W == "dqword" || W == "oword")
    return "xmmword";
  if (W == "yword")
    return "ymmword";
  if (W == "zword")
    return "zmmword";
  if (W == "tword")
    return "tbyte";
  for (llvm::StringRef S : {"byte", "word", "dword", "fword", "qword", "tbyte",
                            "xmmword", "ymmword", "zmmword"})
    if (W == S)
      return S;
  return "";
}

/// The directive of LLVM's for Free Pascal's (Intel) data directive W, or
/// empty.
inline llvm::StringRef dataDirective(llvm::StringRef W) {
  return W == "db"   ? ".byte"
         : W == "dw" ? ".short"
         : W == "dd" ? ".long"
         : W == "dq" ? ".quad"
                     : "";
}

/// The bytes of memory instruction Mnemonic (AT&T) works on, by its last
/// letter (movl: 4), or 0 if that is not known.
inline unsigned operandSize(llvm::StringRef Mnemonic) {
  if (Mnemonic.size() < 3)
    return 0;
  llvm::StringRef Base = Mnemonic.drop_back();
  for (llvm::StringRef S : {"mov", "add", "adc", "sub", "sbb", "and", "or",
                            "xor", "cmp", "test", "xchg", "xadd", "inc", "dec",
                            "neg", "not"})
    if (Base == S)
      switch (Mnemonic.back()) {
      case 'b': return 1;
      case 'w': return 2;
      case 'l': return 4;
      case 'q': return 8;
      }
  return 0;
}

/// Whether W (lower case) is a directive an asm block may have: data and
/// alignment, nothing that leaves the routine's code.
inline bool isDirective(llvm::StringRef W) {
  for (llvm::StringRef S : {".byte", ".word", ".short", ".long", ".int",
                            ".quad", ".ascii", ".asciz", ".align", ".balign",
                            ".p2align", ".zero", ".skip"})
    if (W == S)
      return true;
  return false;
}

/// Is Name (lower case) a register that 32-bit x86 has too? (Not rax, sil, r8
/// or xmm8.)
inline bool isIn32(llvm::StringRef Name) {
  unsigned N;
  if ((Name.starts_with("xmm") || Name.starts_with("ymm") ||
       Name.starts_with("zmm")) &&
      !Name.drop_front(3).getAsInteger(10, N))
    return N < 8;
  return !(Name.starts_with("r") || Name == "sil" || Name == "dil" ||
           Name == "spl" || Name == "bpl");
}

} // namespace p3::x86

#endif // P3_BASIC_ASMX86_H
