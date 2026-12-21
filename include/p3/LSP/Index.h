// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Index.h - The symbol index of an analysis ------------------*- C++ -*-===//
//
// After Sema, a walk over the checked tree records every declaration and every
// use of one (with the declaration Sema resolved it to), as plain data: byte
// ranges in the files' text, which the index keeps a copy of. It answers
// go to definition, hover and the outline, and outlives the compiler objects
// it was built from.
//
//===----------------------------------------------------------------------===//
#ifndef P3_LSP_INDEX_H
#define P3_LSP_INDEX_H

#include "llvm/ADT/STLFunctionalExtras.h"
#include "llvm/ADT/StringRef.h"

#include <memory>
#include <string>
#include <vector>

namespace llvm {
class raw_ostream;
}
namespace p3 {
struct AnalysisView;
struct Identifier;
class Decl;
class Expr;
}

namespace p3::lsp {

enum class SymKind {
  Program, Unit, Routine, Method, Constructor, Var, Param, Const, Type, Class,
  Record, Interface, Enum, EnumMember, Field, Property, Label
};

struct Symbol {
  std::string Name;
  SymKind Kind = SymKind::Var;
  unsigned File = 0;
  unsigned NameBegin = 0, NameEnd = 0; ///< the name where it is declared
  /// The declaration as far as the tree tells: from its name to the end of
  /// what it contains (a routine's body, a type's members) or of its line.
  unsigned Begin = 0, End = 0;
  std::string Detail; ///< the signature, for hover
  std::string Doc;    ///< the comment right above it
  int Parent = -1;    ///< the type or routine it is a member of (the outline)
  bool InOutline = false;
  /// For an `override`: the method it overrides (a symbol of this index), else -1.
  int Overrides = -1;
};

struct Reference {
  unsigned File = 0, Begin = 0, End = 0;
  unsigned Sym = 0;
  /// A name found through a with statement: where its record expression
  /// begins (in the same file), else -1.
  int With = -1;
};

/// A label the editor shows in the text (an inlay hint): the type of a
/// variable or lambda parameter that was not written, the conversion applied.
struct InlayHint {
  unsigned File = 0, Offset = 0;
  std::string Label;
  bool PadLeft = false;
  bool IsType = true; ///< a type (": T"), else a conversion
};

class SymbolIndex {
public:
  std::vector<std::string> Files; ///< absolute paths
  std::vector<std::string> Texts; ///< their text, as analysed
  std::vector<Symbol> Symbols;
  std::vector<Reference> Refs; ///< sorted by (File, Begin)
  std::vector<InlayHint> Hints; ///< sorted by (File, Offset)
  /// Where the units came from: the unit library (not the project's own, so
  /// not to be edited), and the directories `uses` searched before it.
  std::string LibraryDir;
  std::vector<std::string> SearchDirs;

  int fileIndex(llvm::StringRef Path) const;
  /// The use of a symbol at byte Offset of a file, or null.
  const Reference *referenceAt(unsigned File, size_t Offset) const;
  /// The symbol whose declared name is at Offset, or -1.
  int declarationAt(unsigned File, size_t Offset) const;
};

/// Builds the index of a checked program or unit and the units it uses.
std::unique_ptr<SymbolIndex> buildIndex(const AnalysisView &View);

/// Calls Fn for each expression of the checked tree, and for each use of a name
/// (with what it resolved to, null if it did not), the way buildIndex does.
void forEachExpr(const AnalysisView &View, llvm::function_ref<void(Expr *)> Fn);
void forEachRef(const AnalysisView &View,
                llvm::function_ref<void(const Identifier &, Decl *)> Fn);

/// What kind of symbol a declaration is.
SymKind kindOfDecl(const Decl *D);

/// The index as text, for tests: the declarations, then the uses with the
/// place they resolve to (file:line:column, 1-based).
void dumpIndex(const SymbolIndex &Idx, llvm::raw_ostream &OS);

} // namespace p3::lsp

#endif // P3_LSP_INDEX_H
