//===--- SmtLib.cpp - Printing a passive program ----------------*- C++ -*-===//
//
// Part of p3, a Pascal compiler.
//
//===----------------------------------------------------------------------===//

#include "p3/Verify/Verify.h"
#include "p3/AST/AST.h"
#include "p3/Basic/Version.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/DenseSet.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/StringExtras.h"

using namespace p3;

// (The self-hosted compiler writes the same text, byte for byte.)
void verify::printSmtLib(const Routine &R, llvm::raw_ostream &OS) {
  OS << "; routine " << R.Name << " (line " << R.Line << ")\n";
  if (R.Verified)
    OS << "; must be proved\n";
  if (!R.Unsupported.empty()) {
    OS << "; unknown: " << R.Unsupported << '\n';
    for (size_t I = 1; I < R.Reasons.size(); ++I)
      OS << "; also: " << R.Reasons[I] << '\n';
    return;
  }
  if (!R.Ends.empty())
    OS << "; ends: " << R.Ends << '\n';
  for (const std::string &A : R.Assumptions)
    OS << "; assumes: " << A << '\n';
  for (const std::string &A : R.RestsOn)
    OS << "; rests on: " << A << '\n';
  if (!R.NotElidable.empty()) // (Options::Strict)
    OS << "; keeps its checks: " << R.NotElidable << '\n';
  for (size_t I = 0; I < R.Guesses.size(); ++I)
    OS << "; guess " << I << (R.Guesses[I].Exact ? " is " : " says ")
       << R.Guesses[I].Line << ": " << R.Guesses[I].Text << '\n';
  OS << "(reset)\n"
        "(set-option :produce-models true)\n"
        "(set-logic ALL)\n"
        "(define-fun pas_div ((a Int) (b Int)) Int\n"
        "  (ite (>= a 0) (div a b) (- (div (- a) b))))\n"
        "(define-fun pas_mod ((a Int) (b Int)) Int (- a (* b (pas_div a b))))\n";
  // (a pointer or an object: see Encode.cpp)
  if (llvm::any_of(R.Commands, [](const Command &C) {
        return (C.K == Command::Declare || C.K == Command::Define) &&
               llvm::StringRef(C.Sort).contains("Ptr");
      }))
    OS << "(define-sort Ptr () Int)\n";
  for (const Command &C : R.Commands) {
    switch (C.K) {
    case Command::Declare:
      OS << "(declare-const " << C.Text << ' ' << C.Sort << ")\n";
      break;
    case Command::Function:
      OS << "(declare-fun " << C.Text << ' ' << C.Sort << ")\n";
      break;
    case Command::Define:
      // (the runner uses these instead of the next line at first)
      OS << "; weaker: (declare-const " << C.Text << ' ' << C.Sort << ")\n";
      for (const std::string &F : C.Facts)
        OS << "; weaker: (assert " << F << ")\n";
      OS << "(define-fun " << C.Text << " () " << C.Sort << ' ' << C.Term
         << ")\n";
      break;
    case Command::Reach: // (the runner asks it in a script of its own)
      OS << "; reach " << C.Line << ':' << C.Column << ' ' << C.Sort << ": "
         << C.Text << '\n';
      break;
    case Command::Chosen:
      OS << "; chosen " << C.Line << ' ' << C.Text << '\n';
      break;
    case Command::Guess: // (and the runner chooses from these)
      OS << "; guess " << C.Index << ' ' << C.Sort << ": " << C.Text << '\n';
      break;
    case Command::Exact:
      OS << "; weaker: (assert true)\n";
      [[fallthrough]];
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

std::string verify::scriptHash(const Routine &R) {
  std::string Text;
  llvm::raw_string_ostream OS(Text);
  printSmtLib(R, OS);
  uint64_t H1 = 14695981039346656037ull, H2 = 7809847782465536322ull;
  auto Feed = [](uint64_t &H, llvm::StringRef S) {
    for (unsigned char C : S)
      H = (H ^ C) * 1099511628211ull;
    H = (H ^ '\n') * 1099511628211ull;
  };
  llvm::StringRef Rest = Text;
  while (!Rest.empty()) {
    auto [L, After] = Rest.split('\n');
    Rest = After;
    if (L.empty() || L.starts_with(";") || L.starts_with("(echo "))
      continue;
    Feed(H1, L);
    Feed(H2, L);
  }
  return llvm::utohexstr(H1, /*LowerCase=*/true, 16) +
         llvm::utohexstr(H2, /*LowerCase=*/true, 16);
}

std::string verify::elisionHeader() {
  return std::string("p3 elision 1 ") + P3_VERSION_STRING;
}

void verify::findElidable(std::vector<Routine> &Routines,
                          const std::function<bool(const Routine &)> &Proved) {
  llvm::DenseMap<const RoutineDecl *, Routine *> Of;
  for (Routine &R : Routines) {
    if (R.Decl)
      Of[R.Decl] = &R;
    if (!R.Unsupported.empty())
      R.NotElidable = R.Unsupported;
    else if (R.NotElidable.empty() && (!R.Decl || !Proved(R)))
      R.NotElidable = "it is not proved as it is now";
  }
  for (bool Changed = true; Changed;) {
    Changed = false;
    for (Routine &R : Routines)
      for (const RoutineDecl *C : R.Callees) {
        if (!R.NotElidable.empty())
          break;
        Routine *Called = Of.lookup(C);
        if (!Called || !Called->NotElidable.empty()) {
          R.NotElidable =
              "it calls '" + C->getName().Spelling.str() + "', which keeps its checks";
          Changed = true;
          break;
        }
        for (const VarDecl *D : Called->Constants)
          if (!llvm::is_contained(R.Constants, D)) {
            R.Constants.push_back(D);
            Changed = true;
          }
      }
  }
  // An entry is worth it for a routine that loses a check, or calls one that
  // does: another stays as it is (and its requires as they are switched).
  llvm::DenseSet<const RoutineDecl *> Loses;
  for (bool Changed = true; Changed;) {
    Changed = false;
    for (Routine &R : Routines) {
      if (!R.NotElidable.empty() || Loses.contains(R.Decl))
        continue;
      if (llvm::any_of(R.Obligations,
                       [](const Obligation &O) {
                         return !checkKind(O.Message).empty();
                       }) ||
          llvm::any_of(R.Callees, [&](const RoutineDecl *C) {
            return Loses.contains(C);
          })) {
        Loses.insert(R.Decl);
        Changed = true;
      }
    }
  }
  for (Routine &R : Routines)
    if (R.NotElidable.empty() && !Loses.contains(R.Decl))
      R.NotElidable = "it has none to remove";
}

llvm::StringRef verify::checkKind(llvm::StringRef Message) {
  if (Message.contains("overflow"))
    return "overflow";
  if (Message.contains("division by zero"))
    return "div";
  if (Message.contains("index out of"))
    return "index";
  if (Message.contains("out of range"))
    return "range";
  return "";
}
