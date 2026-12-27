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

/// The registers instruction Mnemonic (lower case) changes without naming
/// them, of those a routine must keep or that are easily forgotten; one
/// blank between two.
inline llvm::StringRef hiddenRegisters(llvm::StringRef Mnemonic) {
  if (Mnemonic == "cpuid")
    return "rax rbx rcx rdx";
  if (Mnemonic == "rdtsc")
    return "rax rdx";
  if (Mnemonic == "syscall")
    return "rax rcx r11";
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

} // namespace p3::x86

#endif // P3_BASIC_ASMX86_H
