//===--- Verify.h - Verification conditions --------------------*- C++ -*-===//
//
// Part of p3, a Pascal compiler.
//
//===----------------------------------------------------------------------===//
//
// Turns each routine of a checked program into a passive program (declare,
// assume, check: no assignments) and prints it as SMT-LIB. The rules about
// Pascal it relies on are in docs/verification-semantics.md.
//
// Nothing unsupported is skipped: a routine with a construct that is not
// encoded is reported as unknown, with the construct.
//
//===----------------------------------------------------------------------===//

#ifndef P3_VERIFY_VERIFY_H
#define P3_VERIFY_VERIFY_H

#include "p3/Basic/Directives.h"
#include "p3/Basic/LangOptions.h"
#include "p3/Basic/SourceManager.h"
#include "llvm/Support/raw_ostream.h"
#include <string>
#include <utility>
#include <vector>

namespace p3 {
class ProgramDecl;
class UnitDecl;

namespace verify {

struct Command {
  /// Define: a name for the term Term, the result of an operation on bits.
  /// Facts are true of it and easier to reason about. A solver that is told
  /// only them (that the name is some constant, and the Facts) can prove
  /// nothing false, but a check that holds can fail.
  enum Kind { Declare, Assume, Check, Define } K;
  std::string Text; ///< Declare: the name; else a term
  std::string Sort; ///< Declare: "Int" or "Bool"
  unsigned Index = 0; ///< Check: of Routine::Obligations
  std::string Term;               ///< Define
  std::vector<std::string> Facts; ///< Define
};

/// Something that must be proved.
struct Obligation {
  unsigned Line = 0, Column = 0;
  std::string Message;
  /// The unknowns a counterexample is about: (as written, its constant).
  std::vector<std::pair<std::string, std::string>> Inputs;
};

struct Routine {
  std::string Name;        ///< as written, Class.Method for methods
  std::string Unsupported; ///< why it is unknown; empty if encoded
  unsigned Line = 0, Column = 0;
  std::vector<Command> Commands;
  std::vector<Obligation> Obligations;
  std::vector<std::string> Assumptions; ///< what the proofs rest on
  /// Of a routine with a loop or a recursive call: "yes" if the obligations
  /// show it ends, else why that is not shown. Empty: nothing to show.
  std::string Ends;
};

struct Options {
  bool OverflowChecks = true; ///< where no directive says otherwise
  bool ChecksOnly = false;    ///< leave the ensures out
};

/// The routines of the program (or of the unit), in source order.
std::vector<Routine> encode(ProgramDecl *Program, UnitDecl *Unit,
                            const SourceManager &SM,
                            const CheckDirectives &Directives,
                            const LangOptions &LangOpts, const Options &Opts);

/// The script of one routine (nothing but comments if it is unknown).
void printSmtLib(const Routine &R, llvm::raw_ostream &OS);

} // namespace verify
} // namespace p3

#endif
