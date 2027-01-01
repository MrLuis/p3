// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- ByteOrderMark.h - The UTF-8 byte order mark of a source --*- C++ -*-===//
//
// A source file may start with a UTF-8 byte order mark (EF BB BF), as many
// editors on Windows write it. It is not part of the text.
//
//===----------------------------------------------------------------------===//
#ifndef P3_BASIC_BYTEORDERMARK_H
#define P3_BASIC_BYTEORDERMARK_H

#include "llvm/ADT/StringRef.h"

namespace p3 {

/// The bytes of Text's byte order mark: 3, or 0 if it does not start with one.
inline size_t byteOrderMark(llvm::StringRef Text) {
  return Text.starts_with("\xEF\xBB\xBF") ? 3 : 0;
}

} // namespace p3

#endif // P3_BASIC_BYTEORDERMARK_H
