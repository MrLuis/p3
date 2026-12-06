// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Positions.h - LSP positions and URIs -----------------------*- C++ -*-===//
//
// The compiler's locations are byte pointers; the protocol's are a line and
// a character, counted in UTF-8 bytes or in UTF-16 code units (whichever the
// client and server agreed on at initialize). Lines end at LF or CR LF, as
// the compiler counts them.
//
//===----------------------------------------------------------------------===//
#ifndef P3_LSP_POSITIONS_H
#define P3_LSP_POSITIONS_H

#include "llvm/ADT/StringRef.h"

#include <string>

namespace p3::lsp {

enum class PosEncoding { UTF8, UTF16 };

struct Position {
  unsigned Line = 0;      ///< 0-based
  unsigned Character = 0; ///< 0-based, in the encoding's units
  friend bool operator==(Position A, Position B) {
    return A.Line == B.Line && A.Character == B.Character;
  }
};

/// The position of byte Offset of Text (past the end: the end).
Position positionAt(llvm::StringRef Text, size_t Offset, PosEncoding Enc);

/// The byte offset of P in Text; a position past the end of its line is the
/// end of the line, one past the last line the end of the text.
size_t offsetAt(llvm::StringRef Text, Position P, PosEncoding Enc);

/// file:///a/b%20c.pas <-> /a/b c.pas (and file:///C:/x <-> C:/x). Returns
/// false for a URI that is not a file: one.
bool uriToPath(llvm::StringRef URI, std::string &Path);
std::string pathToUri(llvm::StringRef Path);

} // namespace p3::lsp

#endif // P3_LSP_POSITIONS_H
