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

#include <optional>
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

} // namespace p3::lsp

#endif // P3_LSP_REFACTOR_H
