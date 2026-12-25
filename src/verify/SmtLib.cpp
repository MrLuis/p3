//===--- SmtLib.cpp - Printing a passive program ----------------*- C++ -*-===//
//
// Part of p3, a Pascal compiler.
//
//===----------------------------------------------------------------------===//

#include "p3/Verify/Verify.h"

using namespace p3;

// (The self-hosted compiler writes the same text, byte for byte.)
void verify::printSmtLib(const Routine &R, llvm::raw_ostream &OS) {
  OS << "; routine " << R.Name << " (line " << R.Line << ")\n";
  if (!R.Unsupported.empty()) {
    OS << "; unknown: " << R.Unsupported << '\n';
    return;
  }
  if (!R.Ends.empty())
    OS << "; ends: " << R.Ends << '\n';
  for (const std::string &A : R.Assumptions)
    OS << "; assumes: " << A << '\n';
  OS << "(reset)\n"
        "(set-option :produce-models true)\n"
        "(set-logic ALL)\n"
        "(define-fun pas_div ((a Int) (b Int)) Int\n"
        "  (ite (>= a 0) (div a b) (- (div (- a) b))))\n"
        "(define-fun pas_mod ((a Int) (b Int)) Int (- a (* b (pas_div a b))))\n";
  for (const Command &C : R.Commands) {
    switch (C.K) {
    case Command::Declare:
      OS << "(declare-const " << C.Text << ' ' << C.Sort << ")\n";
      break;
    case Command::Define:
      // (the runner uses these instead of the next line at first)
      OS << "; weaker: (declare-const " << C.Text << ' ' << C.Sort << ")\n";
      for (const std::string &F : C.Facts)
        OS << "; weaker: (assert " << F << ")\n";
      OS << "(define-fun " << C.Text << " () " << C.Sort << ' ' << C.Term
         << ")\n";
      break;
    case Command::Assume:
      OS << "(assert " << C.Text << ")\n";
      break;
    case Command::Check: {
      const Obligation &O = R.Obligations[C.Index];
      if (!O.Inputs.empty()) { // (what a counterexample gives values to)
        OS << "; values:";
        for (const auto &[Name, Constant] : O.Inputs)
          OS << ' ' << Name << '=' << Constant;
        OS << '\n';
      }
      OS << "(push 1)\n(echo \"" << O.Line << ':' << O.Column << ' '
         << O.Message << "\")\n(assert (not " << C.Text
         << "))\n(check-sat)\n(pop 1)\n";
      break;
    }
    }
  }
}
