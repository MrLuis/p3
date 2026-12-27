// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- AsmArm64.h - ARM64 facts for asm blocks ------------------*- C++ -*-===//
//
// AsmX86.h's facts about ARM64: the registers, those a call may change, the
// words of its syntax that are not names, and what an instruction writes.
// LLVM's assembler knows the rest. The self-hosted compiler has the same in
// selfhost/pcasm.pas.
//
//===----------------------------------------------------------------------===//

#ifndef P3_BASIC_ASMARM64_H
#define P3_BASIC_ASMARM64_H

#include "llvm/ADT/StringExtras.h"
#include "llvm/ADT/StringRef.h"
#include <string>

namespace p3::arm64 {

/// Is Name (lower case) a letter of Kinds and a number from 0 to Last?
inline bool isNumbered(llvm::StringRef Name, llvm::StringRef Kinds,
                       unsigned Last) {
  unsigned N;
  llvm::StringRef D = Name.drop_front(Name.empty() ? 0 : 1);
  return !D.empty() && Kinds.contains(Name[0]) &&
         llvm::all_of(D, llvm::isDigit) && (D.size() == 1 || D[0] != '0') &&
         !D.getAsInteger(10, N) && N <= Last;
}

/// The whole register that Name (lower case) is, or is a part of: "x3" for
/// w3, "v8" for d8 and v8.16b. "-": one that asm must keep and that is not
/// tracked (sp, the frame pointer, x18, which macOS and Windows reserve),
/// or the zero register. Empty: not a register.
inline std::string wholeRegister(llvm::StringRef Name) {
  if (Name == "lr")
    return "x30";
  if (Name == "ip0" || Name == "ip1")
    return Name == "ip0" ? "x16" : "x17";
  if (Name == "sp" || Name == "wsp" || Name == "xzr" || Name == "wzr" ||
      Name == "fp" || Name == "x29" || Name == "w29" || Name == "x18" ||
      Name == "w18")
    return "-";
  if (isNumbered(Name, "xw", 30))
    return ("x" + Name.drop_front()).str();
  llvm::StringRef V = Name.split('.').first; // (v0.16b, z3.s)
  if (isNumbered(V, V == Name ? "vqdshbz" : "vz", 31))
    return ("v" + V.drop_front()).str();
  if (isNumbered(V, "p", 15))
    return V.str();
  return "";
}

/// May a call change register Reg (whole)?
inline bool callChanges(llvm::StringRef Reg) {
  unsigned N = 0;
  Reg.drop_front().getAsInteger(10, N);
  return Reg[0] != 'x' || N < 18 || N == 30;
}

/// May a routine leave register Reg (whole) changed? Of v8 to v15 the low
/// half is the caller's.
inline bool routineMayChange(llvm::StringRef Reg) {
  unsigned N = 0;
  Reg.drop_front().getAsInteger(10, N);
  return Reg[0] == 'p' || (Reg[0] == 'x' ? N < 18 : N < 8 || N > 15);
}

/// The bytes of register Name (lower case); 0: of no one size, or none.
inline unsigned registerBytes(llvm::StringRef Name) {
  if (Name == "wzr" || isNumbered(Name, "ws", 31))
    return 4;
  if (Name == "xzr" || Name == "lr" || Name == "fp" ||
      isNumbered(Name, "xd", 31))
    return 8;
  return isNumbered(Name, "q", 31)   ? 16
         : isNumbered(Name, "h", 31) ? 2
         : isNumbered(Name, "b", 31) ? 1
                                     : 0;
}

/// Is W (lower case) a shift or an extension, as the third operand or an
/// address may have it? There it wins over Pascal's names.
inline bool isShift(llvm::StringRef W) {
  static const char *const Words[] = {"lsl",  "lsr",  "asr",  "ror",  "msl",
                                      "uxtb", "uxth", "uxtw", "uxtx", "sxtb",
                                      "sxth", "sxtw", "sxtx", "mul",  "vl"};
  return llvm::is_contained(Words, W);
}

/// Is W (lower case) a condition, and M an instruction that has one as an
/// operand (csel, cset, ccmp)?
inline bool isCondition(llvm::StringRef W, llvm::StringRef M) {
  static const char *const Words[] = {"eq", "ne", "cs", "hs", "cc", "lo",
                                      "mi", "pl", "vs", "vc", "hi", "ls",
                                      "ge", "lt", "gt", "le", "al", "nv"};
  static const char *const With[] = {"cs", "cc", "cin", "cne", "fcs", "fcc"};
  return llvm::is_contained(Words, W) &&
         llvm::any_of(With, [&](const char *P) { return M.starts_with(P); });
}

/// Has the instruction operands with names of its own (of system registers,
/// of barriers, of ways to prefetch)?
inline bool hasOwnWords(llvm::StringRef M) {
  static const char *const Names[] = {
      "mrs",  "msr",   "dmb",   "dsb",  "isb",  "tsb",  "psb", "csdb",
      "hint", "bti",   "prfm",  "prfum", "dc",  "ic",   "at",  "tlbi",
      "sys",  "sysl",  "smstart", "smstop", "ptrue", "ptrues"};
  return llvm::is_contained(Names, M);
}

/// An atomic instruction that reads and writes memory (ldadd, swp, cas)?
inline bool isAtomic(llvm::StringRef M) {
  if (M.starts_with("cas") || M.starts_with("swp"))
    return true;
  if (!M.consume_front("ld"))
    return false;
  return M.starts_with("add") || M.starts_with("clr") ||
         M.starts_with("eor") || M.starts_with("set") ||
         M.starts_with("smax") || M.starts_with("smin") ||
         M.starts_with("umax") || M.starts_with("umin");
}

/// Does the instruction write memory, its last operand?
inline bool writesMemory(llvm::StringRef M) {
  return M.starts_with("st") || isAtomic(M);
}

/// Can the last operand of the instruction be a place in memory?
inline bool hasMemory(llvm::StringRef M) {
  return M.starts_with("ld") || M.starts_with("prf") || writesMemory(M);
}

/// The bytes of memory that a load or store with one register of Bytes
/// bytes works on; 0: another instruction, or not known.
inline unsigned memoryBytes(llvm::StringRef M, unsigned Bytes) {
  for (llvm::StringRef Prefix :
       {"ldapur", "stlur", "ldar", "ldur", "stur", "stlr", "ldr", "str"})
    if (M.consume_front(Prefix))
      return M.empty()                     ? Bytes
             : M == "b" || M == "sb" ? 1
             : M == "h" || M == "sh" ? 2
             : M == "sw"             ? 4
                                     : 0;
  return 0;
}

/// How many of the first registers does the instruction change? A block's
/// text names all the others that it does.
inline unsigned changedRegisters(llvm::StringRef M) {
  if (M.starts_with("st") || M.starts_with("b.") || M.starts_with("cmp") ||
      M.starts_with("cmn") || M.starts_with("ccm") || M.starts_with("fcmp") ||
      M.starts_with("fccmp") || M.starts_with("cb") || M.starts_with("tb") ||
      M.starts_with("ret") || M.starts_with("prf") || M == "b" || M == "bl" ||
      M == "br" || M == "blr" || M == "tst" || M == "msr" || M == "dc" ||
      M == "ic")
    return M == "tbl" || M == "tbx" || isAtomic(M) ? 1 : 0;
  if (M.starts_with("ldp") || M.starts_with("ldnp") || M.starts_with("ldxp") ||
      M.starts_with("ldaxp"))
    return 2;
  return 1;
}

/// The register, of those a call may change, that the instruction changes
/// without naming it; empty: none.
inline llvm::StringRef hiddenRegister(llvm::StringRef M) {
  if (M == "bl" || M.starts_with("blr"))
    return "x30";
  return M == "svc" ? "x0" : ""; // (a system call's result)
}

} // namespace p3::arm64

#endif // P3_BASIC_ASMARM64_H
