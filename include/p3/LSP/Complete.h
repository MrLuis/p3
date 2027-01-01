// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Complete.h - Completion and signature help -----------------*- C++ -*-===//
//
// Answered while the checked tree is alive (from the analysis's callback), over
// the text of the file made so that the code at the cursor parses: after a dot
// the member is replaced by a placeholder name, and a call's argument list is
// cut at its parenthesis (Server.cpp does that to the text). Then:
//  - Member: the placeholder is a field of some expression; its type's members.
//  - Scope: the names visible at the offset (locals, the enclosing routines,
//    the class of a method, the module, the used units, the predeclared).
//  - Signature: the routine named just before the offset, and its overloads.
//  - Uses: the units that can be used (found where `uses` looks).
//
//===----------------------------------------------------------------------===//
#ifndef P3_LSP_COMPLETE_H
#define P3_LSP_COMPLETE_H

#include "p3/LSP/Index.h"

#include <string>
#include <utility>
#include <vector>

namespace p3::lsp {

struct CompletionItem {
  std::string Label;
  SymKind Kind = SymKind::Var;
  std::string Detail; ///< its signature or type
};

struct SignatureInfo {
  std::string Label;                                   ///< Add(a: integer; b: integer): integer
  std::vector<std::pair<unsigned, unsigned>> Params;   ///< each parameter's range in Label
};

struct CompletionRequest {
  enum Kind { Scope, Member, Signature, Uses } What = Scope;
  std::string File;            ///< absolute path (overlayKey) of the file
  unsigned Offset = 0;         ///< in the text analysed
  std::string Placeholder;     ///< Member: the name put where the member is; Uses: what is before the word (acme.)
};

struct CompletionResult {
  bool Answered = false; ///< the callback ran on a tree (else the file does not parse at all)
  std::vector<CompletionItem> Items;
  std::vector<SignatureInfo> Signatures;
};

void complete(const AnalysisView &View, const CompletionRequest &Request, CompletionResult &Out);

} // namespace p3::lsp

#endif // P3_LSP_COMPLETE_H
