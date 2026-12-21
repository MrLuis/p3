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

/// Change signature. A parameter of a heading, as written.
struct Param {
  std::string Name, Mode, Type, Default; ///< Mode: "", var, const, out, constref
};
/// A routine's heading, its parameters, where they are.
struct Signature {
  size_t NameBegin = 0, NameEnd = 0; ///< the last part of its name
  size_t ListBegin = 0, ListEnd = 0; ///< `(…)`; at NameEnd, empty, if there is none
  std::vector<Param> Params;
  std::vector<std::pair<size_t, size_t>> ParamNames; ///< where each is
  bool Body = false; ///< a heading with a block (not a declaration of it)
  std::string Kind;  ///< function, procedure, constructor, destructor
};
/// The heading Offset is in (from its first word to the end of its parameters).
std::optional<Signature> signatureAt(llvm::StringRef Text, size_t Offset);
/// The parameters as a heading writes them: `(a, b: T; const c: U = 1)`, or
/// "" if none; without default values if not Defaults.
std::string renderParams(const std::vector<Param> &Params, bool Defaults);
/// Whether two lists of parameters are the same (names, modes, types).
bool sameParams(const std::vector<Param> &A, const std::vector<Param> &B);
/// A use of a routine: the arguments after its name.
struct CallArgs {
  bool Call = false;   ///< not `@Name`, not `Name :=` (or no use to change)
  bool Parens = false; ///< there are parentheses
  size_t Begin = 0, End = 0; ///< `(…)`, or empty at the name's end
  std::vector<std::string> Args;
};
/// The uses of a routine whose names end at NameEnds.
std::vector<CallArgs> callArguments(llvm::StringRef Text, const std::vector<size_t> &NameEnds);
/// What replaces a call's `(…)` when the parameters Old become New (From:
/// the index in Old of each, or -1 for a new one), or nullopt if nothing.
/// A new parameter without a default value is given its name.
std::optional<std::string> newArguments(const CallArgs &C, const std::vector<Param> &Old,
                                        const std::vector<Param> &New, const std::vector<int> &From);

/// Extract procedure: the statements in [Begin, End) as a procedure nested
/// in the routine they are in, before its block (in a program's main block:
/// a procedure before it); the selection calls it. Or Why not.
struct Extraction {
  std::string Name;
  std::vector<TextEdit> Edits;
};
std::optional<Extraction> extractProcedure(llvm::StringRef Text, size_t Begin, size_t End, std::string &Why);

/// Extract variable: the expression in [Begin, End) as `var Value := …;`
/// before its statement, which then uses Value. Or Why not.
std::optional<Extraction> extractVariable(llvm::StringRef Text, size_t Begin, size_t End, std::string &Why);
/// Inline variable: the variable whose name is declared at Decl and used
/// at Refs (all its uses in Text) replaced by its one value. Or Why not.
std::optional<Extraction> inlineVariable(llvm::StringRef Text, size_t Decl, const std::vector<size_t> &Refs,
                                         std::string &Why);

/// Remove `with`: the with statement whose header holds Offset rewritten
/// without it. Uses: each name the body resolves through a with (its
/// offset, and the offset of its record expression); Calls: the offsets of
/// uses of routines (a record that calls one is refused). Or Why not.
std::optional<Extraction> removeWith(llvm::StringRef Text, size_t Offset,
                                     const std::vector<std::pair<size_t, size_t>> &Uses,
                                     const std::set<size_t> &Calls, std::string &Why);

/// Encapsulate field: the field of a class declared (alone) at Decl moved to
/// a private section of its own with a getter and a setter, and a property
/// of the field's visibility (public if it was private) that reads and
/// writes through them; their bodies with the class's. Field and Property
/// are the new names (FName and Name, from Name or FName). Uses of the field
/// in Inside (the class's declaration and method bodies) are to name Field,
/// the others Property: the caller renames them. Or Why not.
struct Encapsulation {
  std::string Field, Property;
  std::vector<TextEdit> Edits;
  std::vector<std::pair<size_t, size_t>> Inside;
};
std::optional<Encapsulation> encapsulateField(llvm::StringRef Text, size_t Decl, std::string &Why);

/// Make a unit's routine public or private: its headings' names are at
/// Names (one a body), Uses the routine's other uses in T. Public: its
/// heading goes to the interface (a forward declaration goes); private: the
/// interface's heading goes (a forward declaration comes if Uses has one
/// above the body). Or Why not.
std::optional<std::vector<TextEdit>> changeVisibility(llvm::StringRef T, const std::vector<size_t> &Names,
                                                      const std::vector<size_t> &Uses, bool Public,
                                                      std::string &Why);
/// Move a routine (its headings' names at Names in Src) to the unit Dest:
/// the body and its comments leave Src with its other headings; Dest gets
/// the heading in its interface and the body at the end of its
/// implementation. Or Why not.
struct RoutineMove {
  std::vector<TextEdit> SrcEdits, DestEdits;
};
std::optional<RoutineMove> moveRoutine(llvm::StringRef Src, const std::vector<size_t> &Names,
                                       llvm::StringRef Dest, std::string &Why);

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
