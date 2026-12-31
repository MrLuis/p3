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
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/STLFunctionalExtras.h"
#include "llvm/Support/raw_ostream.h"
#include <functional>
#include <string>
#include <utility>
#include <vector>

namespace p3 {
class ProgramDecl;
class RoutineDecl;
class UnitDecl;
class FieldDecl;
class VarDecl;

namespace verify {

struct Command {
  /// Define: a name for the term Term, the result of an operation on bits.
  /// Facts are true of it and easier to reason about. A solver that is told
  /// only them (that the name is some constant, and the Facts) can prove
  /// nothing false, but a check that holds can fail.
  /// Exact: assumed, as Assume is, but hard to reason about (it ranges over the
  /// characters of a string): the solver is first asked without it.
  /// Reach: a comment. Can Text be true with all that is assumed up to there? If
  /// not, what is proved after it says nothing. Sort: "requires", or "before F"
  /// and "after F", around the assumption of what F ensures.
  /// Chosen: a comment, for a report. A loop or a call (at Line) gave variables
  /// any value that is known of it. Text: "loop" or "call F", each variable and
  /// its constant, those of which nothing is known, and where that was run:
  /// "loop: S=s.2 I:=i.2 A[]=a.1; free: S A; when: cond.0" (I: the counter of
  /// a for, A: an array).
  /// Guess: a comment. Text would hold there if Routine::Guesses[Index] were an
  /// invariant of its loop: Sort is "asked" where that has to be proved, and
  /// "given" where an iteration can rely on it (see the runner's findInvariants).
  /// Function: Text is a function that the solver knows nothing of; Sort: its
  /// parameters and its result.
  enum Kind { Declare, Function, Assume, Check, Define, Exact, Reach, Chosen, Guess } K;
  std::string Text; ///< Declare: the name; else a term
  std::string Sort; ///< Declare: "Int" or "Bool"
  unsigned Index = 0; ///< Check: of Routine::Obligations; Guess: of Guesses
  unsigned Line = 0, Column = 0;       ///< Reach, Chosen
  std::string Term = {};               ///< Define
  std::vector<std::string> Facts = {}; ///< Define
};

/// Something that must be proved.
struct Obligation {
  std::string File; ///< as the SourceManager names it
  unsigned Line = 0, Column = 0;
  std::string Message;
  /// The unknowns a counterexample is about: (as written, its constant).
  std::vector<std::pair<std::string, std::string>> Inputs;
};

/// What may be an invariant of the loop at Line, as Pascal. Exact: it can stand in
/// the source as it is (else it is said in words).
struct Guess {
  std::string Text;
  unsigned Line = 0;
  bool Exact = true;
};

struct Routine {
  std::string Name;        ///< as written, Class.Method for methods
  std::string Unsupported; ///< why it is unknown; empty if encoded
  /// All that is unsupported in it: Unsupported, then the others by line.
  std::vector<std::string> Reasons;
  unsigned Line = 0, Column = 0;
  std::vector<Command> Commands;
  std::vector<Obligation> Obligations;
  std::vector<Guess> Guesses;
  std::vector<std::string> Assumptions; ///< what the proofs rest on
  /// The routines whose ensures or modifies its proofs rest on, and those of
  /// them that are verified here too, as "Name (line N)".
  std::vector<const RoutineDecl *> Relied;
  std::vector<std::string> RestsOn;
  bool Verified = false; ///< it has [Verified]: it must be proved
  /// Of a routine with a loop or a recursive call: "yes" if the obligations
  /// show it ends, else why that is not shown. Empty: nothing to show.
  std::string Ends;

  // For removing the checks that are proved (Options::Strict only):
  const RoutineDecl *Decl = nullptr;
  /// Why its proofs cannot be used to remove checks; empty if they can.
  std::string NotElidable;
  std::vector<const RoutineDecl *> Callees; ///< whose contracts are relied on
  std::vector<const VarDecl *> Constants;   ///< the typed constants it reads
  /// Of a method, the fields of Self that it names; true: it, or a routine that
  /// it calls, changes that one.
  std::vector<std::pair<const FieldDecl *, bool>> Fields;
};

struct Options {
  bool OverflowChecks = true; ///< where no directive says otherwise
  bool ChecksOnly = false;    ///< leave the ensures out
  bool RangeChecks = true;    ///< where no directive says otherwise
  /// Prove also that what is given to another routine, returned or stored
  /// outside the routine is in the range of its type (a local that was never
  /// assigned may not be), instead of assuming that it always is. Such proofs
  /// can remove checks.
  bool Strict = false;
};

/// The routines of the program (or of the unit), in source order.
std::vector<Routine> encode(ProgramDecl *Program, UnitDecl *Unit,
                            const SourceManager &SM,
                            const CheckDirectives &Directives,
                            const LangOptions &LangOpts, const Options &Opts);

/// The script of one routine (nothing but comments if it is unknown).
void printSmtLib(const Routine &R, llvm::raw_ostream &OS);

/// A name for all that the solver is told and asked about R (32 hex digits):
/// two 64-bit hashes of its script without the comments and the messages.
std::string scriptHash(const Routine &R);

/// Checks of a script, written in bit vectors only (see BitVectors.cpp).
struct BitScript {
  std::string Text;
  std::vector<size_t> Checks; ///< those it asks, by their place in the script
  /// Of each of them: all that is known was written, so that "sat" counts. An
  /// "unsat" always does.
  std::vector<bool> Exact;
  std::vector<std::string> Asked; ///< the terms whose values it asks for
};

/// The lines of a script (printSmtLib) have operations on bits.
bool hasBits(llvm::ArrayRef<std::string> Lines);

/// Those of the Wanted checks that can be written so; after each, the values
/// of Asks.
BitScript bitVectors(llvm::ArrayRef<std::string> Lines,
                     llvm::function_ref<bool(size_t)> Wanted,
                     llvm::ArrayRef<std::string> Asks);

/// The value in the solver's reply for one of Asked, as the first script would
/// have it: a number, "(- 5)", "true" or "false". Empty: none was understood.
std::string bitValue(llvm::StringRef Reply);

/// The first line of the file of `p3 verify --write-elision`: it is of use to
/// the same version of the compiler only.
std::string elisionHeader();

/// The kind of run-time check that Message is about: "overflow", "div",
/// "index" or "range" (empty: none of them, such as an ensures).
llvm::StringRef checkKind(llvm::StringRef Message);

/// Leaves the reason in NotElidable of each routine whose proof cannot be used
/// to remove checks, because Proved does not know it or a routine it calls, or
/// that has none to remove, nor calls one that has;
/// gives the others the typed constants that those they call read.
void findElidable(std::vector<Routine> &Routines,
                  const std::function<bool(const Routine &)> &Proved);

} // namespace verify
} // namespace p3

#endif
