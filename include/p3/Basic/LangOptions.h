// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- LangOptions.h - Pascal dialect switches --------------------*- C++ -*-===//
#ifndef P3_BASIC_LANGOPTIONS_H
#define P3_BASIC_LANGOPTIONS_H

#include <string>
#include <vector>

namespace p3 {

/// Accepted language dialect (--mode=).
enum class LangMode {
  ISO,    ///< ISO 7185 Standard Pascal
  TP,     ///< Turbo / Free Pascal extensions
  ObjFPC, ///< TP plus classes (Free Pascal's objfpc mode)
  Delphi, ///< an option's value only: ObjFPC, and DelphiFiles (see forMode)
};

/// Memory safety level (--safe=).
enum class SafeLevel {
  Standard, ///< Standard ISO / TP / ObjFPC rules (default)
  Checked,  ///< Runtime pointer and allocation checks
  Verified, ///< Checked plus compile-time pointer rules ({$T+} forced)
};

/// Fine-grained feature switches derived from the dialect. Front-end stages
/// test these flags rather than the mode itself.
struct LangOptions {
  LangMode Mode = LangMode::ISO;
  SafeLevel Safe = SafeLevel::Standard;
  /// Turbo/FPC reserved words (unit, string, shl, ...) and '@' as address-of.
  bool TPKeywords = false;
  /// Object Pascal reserved words (class, inherited, is, as, property).
  bool ObjKeywords = false;
  /// '' (empty string literal) is allowed.
  bool EmptyStrings = false;
  /// `const X = F(args)` (F compiletime) at the level of a program or
  /// unit was not computed (--emit-ast): X is left without a value, quietly.
  bool CompiletimeDeferred = false;
  /// --mode=delphi: the program's own files start as after {$mode delphi}
  /// (not the units of p3's library).
  bool DelphiFiles = false;
  /// The target's data layout, for `SizeOf` constants; empty: sizes are
  /// not constants.
  std::string DataLayout;
  /// The target, for asm blocks; empty: not known.
  std::string Triple;
  /// The switches ({$IFOPT}) that the command line or the project turns on,
  /// where no directive says otherwise.
  bool RangeChecks = true, OverflowChecks = true, Assertions = false,
       DebugInfo = false, Optimize = false;
  /// The -I directories, where `Embed` looks after the file's own.
  std::vector<std::string> IncludeDirs;

  static LangOptions forMode(LangMode M, SafeLevel S = SafeLevel::Standard) {
    LangOptions LO;
    if (M == LangMode::Delphi) {
      LO.DelphiFiles = true;
      M = LangMode::ObjFPC;
    }
    LO.Mode = M;
    LO.Safe = S;
    bool TP = M != LangMode::ISO;
    LO.TPKeywords = TP;
    LO.ObjKeywords = M == LangMode::ObjFPC;
    LO.EmptyStrings = TP;
    return LO;
  }
};

} // namespace p3

#endif // P3_BASIC_LANGOPTIONS_H
