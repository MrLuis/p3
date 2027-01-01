// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// A conditional symbol as -d and the project's "defines" give it: NAME,
// NAME=value or (as Free Pascal writes it) NAME:=value. Keep in step with
// splitDefine in selfhost/pclex.pas.
//
#ifndef P3_BASIC_CONDITIONALSYMBOL_H
#define P3_BASIC_CONDITIONALSYMBOL_H

#include "llvm/ADT/StringExtras.h"
#include "llvm/ADT/StringRef.h"

#include <optional>

namespace p3 {

struct ConditionalSymbol {
  llvm::StringRef Name;
  std::optional<llvm::StringRef> Value; ///< what it is in $IF; none: NAME alone
};

/// The symbol Text defines; nullopt if its name is not an identifier or its
/// value is not one line of text.
inline std::optional<ConditionalSymbol> parseConditionalSymbol(llvm::StringRef Text) {
  ConditionalSymbol S;
  S.Name = Text.take_while([](char C) { return llvm::isAlnum(C) || C == '_'; });
  if (S.Name.empty() || llvm::isDigit(S.Name[0]))
    return std::nullopt;
  llvm::StringRef Rest = Text.drop_front(S.Name.size());
  if (Rest.empty())
    return S;
  if (!Rest.consume_front(":=") && !Rest.consume_front("="))
    return std::nullopt;
  for (char C : Rest)
    if (static_cast<unsigned char>(C) < ' ')
      return std::nullopt;
  S.Value = Rest.trim(' ');
  return S;
}

} // namespace p3

#endif // P3_BASIC_CONDITIONALSYMBOL_H
