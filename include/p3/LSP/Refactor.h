// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Refactor.h - Refactorings over a file's text ---------------*- C++ -*-===//
//
// Code actions that rewrite code, read from the text as it is (they are
// mostly wanted while the file has the errors they fix, so they do not wait
// for an analysis): class completion.
//
//===----------------------------------------------------------------------===//
#ifndef P3_LSP_REFACTOR_H
#define P3_LSP_REFACTOR_H

#include "llvm/ADT/StringRef.h"

#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

namespace p3::lsp {

/// Replace [Begin, End) of the text with NewText (byte offsets).
struct TextEdit {
  size_t Begin = 0, End = 0;
  std::string NewText;
};

/// Class completion (Lazarus' Ctrl+Shift+C): the methods a class, object or
/// record declares without a body get one (`begin end`), after the class's
/// last method body, else after the last routine body below the class, else
/// at the end of the implementation section (a unit) or before the main block
/// (a program); the method bodies of the class without a declaration get one,
/// at the end of the class.
struct ClassCompletion {
  std::string ClassName; ///< as written
  std::vector<TextEdit> Edits; ///< in order
};

/// The completion of the class declared at Offset, or of the class of the
/// method body at Offset; none if there is no such class or nothing is
/// missing.
std::optional<ClassCompletion> completeClassAt(llvm::StringRef Text, size_t Offset);
/// The same, for the class of that name (any case).
std::optional<ClassCompletion> completeClassNamed(llvm::StringRef Text, llvm::StringRef Name);

/// What a unit's interface declares: the unit's name as written, and the
/// names (as written) of its types, enumeration values, constants, variables
/// and routines. Empty if Text is not a unit.
struct UnitInterface {
  std::string Name;
  std::vector<std::string> Names;
  /// What each name is: 'r' a routine, 't' a type, 'e' an enumeration's
  /// value, 'c' a constant, 'v' a variable.
  std::string Kinds;
};
UnitInterface scanUnitInterface(llvm::StringRef Text);

/// The units the `uses` clauses of Text name, in lower case.
std::vector<std::string> usedUnits(llvm::StringRef Text);

/// The edit that adds Unit to the `uses` clause of the section Offset is in
/// (a program's; a unit's interface or implementation), or makes one.
std::optional<TextEdit> addToUses(llvm::StringRef Text, size_t Offset, llvm::StringRef Unit);

/// Implement interface / override virtual methods: from the class
/// declaration at Offset, what it must or may implement, one action each,
/// with declarations and bodies. Others are the texts of the units it uses
/// (where its ancestors may be).
struct Implementation {
  std::string Title;
  std::vector<TextEdit> Edits;
};
/// Whether Offset is in the declaration of a class or object.
bool inClassDecl(llvm::StringRef Text, size_t Offset);
std::vector<Implementation> implementAt(llvm::StringRef Text, size_t Offset,
                                        const std::vector<std::string> &Others);

/// Whether a unit (its text) has an initialization or finalization section.
bool hasInitialization(llvm::StringRef UnitText);

/// Where Text's uses clauses are (from `uses` to after its ';'), and where
/// its `implementation` starts (npos: a program, or not there).
std::vector<std::pair<size_t, size_t>> usesRanges(llvm::StringRef Text);
size_t implementationAt(llvm::StringRef Text);

/// The identifiers Text uses outside its uses clauses, in lower case, every
/// branch of a conditional section read: 1 where one is before
/// `implementation` (all of a program), 2 after, 3 both.
std::map<std::string, unsigned> wordsUsed(llvm::StringRef Text);

/// What a file does with a unit its uses clauses name (by lower-case name).
struct UnitUse {
  unsigned Where = 0;          ///< as wordsUsed: 1 used before `implementation`, 2 after
  bool Initialization = false; ///< it has an initialization or finalization section
  std::set<std::string> Names; ///< what its interface declares, in lower case
};

/// Organise uses: the units in Units the file does not use go (unless they
/// have an initialization section), a unit of an interface's clause used
/// only in the implementation moves to the implementation's clause, and each
/// clause is sorted (unless two of its units declare a name the file uses:
/// the order says which one it is). Units not in Units stay as they are, and
/// so do clauses with a comment or directive in them. No edits: nothing to do.
std::vector<TextEdit> organiseUses(llvm::StringRef Text,
                                   const std::map<std::string, UnitUse> &Units);

} // namespace p3::lsp

#endif // P3_LSP_REFACTOR_H
