// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Token.h - One lexed token ----------------------------------*- C++ -*-===//
#ifndef P3_LEXER_TOKEN_H
#define P3_LEXER_TOKEN_H

#include "p3/Basic/SourceLocation.h"
#include "p3/Lexer/TokenKinds.h"

#include <cstdint>

namespace p3 {

class Token {
  tok::TokenKind Kind = tok::eof;
  SourceLocation Loc;
  unsigned Length = 0;
  bool Based = false; ///< integer_literal written $hex, %binary or &octal
  /// string_literal: a lone character code above 255 (#$D800), a widechar
  /// constant; its value is then "?".
  unsigned WideChar = 0;
  bool Template = false; ///< string_literal written between backticks

  /// identifier:     canonical lowercase name (interned)
  /// string_literal: value with '' unescaped (interned)
  llvm::StringRef Data;

  union {
    uint64_t IntValue; ///< integer_literal
    double RealValue;  ///< real_literal
  };

  friend class Lexer;

public:
  Token() : IntValue(0) {}

  tok::TokenKind getKind() const { return Kind; }
  bool is(tok::TokenKind K) const { return Kind == K; }
  bool isNot(tok::TokenKind K) const { return Kind != K; }
  template <typename... Ts> bool isOneOf(Ts... Ks) const {
    return ((Kind == Ks) || ...);
  }

  SourceLocation getLocation() const { return Loc; }
  SourceLocation getEndLocation() const { return Loc.getLocWithOffset(Length); }
  SourceRange getRange() const { return {Loc, getEndLocation()}; }
  unsigned getLength() const { return Length; }

  /// Exact text as written in the source (original case, quotes included).
  llvm::StringRef getRawText() const {
    return llvm::StringRef(Loc.getPointer(), Length);
  }

  /// Canonical (lowercase) identifier name. Only for tok::identifier.
  llvm::StringRef getIdentifier() const { return Data; }
  /// Cooked string value. Only for tok::string_literal.
  llvm::StringRef getStringValue() const { return Data; }
  uint64_t getIntegerValue() const { return IntValue; }
  /// An integer literal written $FF, %1010 or &17 (Turbo/FPC)?
  bool isBasedInteger() const { return Based; }
  /// A string literal that is one character code above 255: the code.
  unsigned getWideCharCode() const { return WideChar; }
  /// A string literal written as a template string, `text` or r`text`.
  bool isTemplate() const { return Template; }
  double getRealValue() const { return RealValue; }

  bool isKeyword() const { return tok::isKeyword(Kind); }

  /// `>=` that ends type parameters or arguments (`TList<T>=class`): this
  /// token becomes the '=', and the '>' is returned.
  Token splitGreaterEqual() {
    Token G = *this;
    G.Kind = tok::greater;
    G.Length = 1;
    Kind = tok::equal;
    Loc = Loc.getLocWithOffset(1);
    Length = 1;
    return G;
  }
};

} // namespace p3

#endif // P3_LEXER_TOKEN_H
