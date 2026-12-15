// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Diagnostics.h - Error / warning reporting ------------------*- C++ -*-===//
//
// All user-facing compiler messages go through DiagnosticsEngine. Output format
// (clang-style):
//
//   hello.pas:3:5: error: undeclared identifier 'x'
//       x := 1;
//       ^
//
// Diagnostics without a location print as "p3: error: ...".
//
//===----------------------------------------------------------------------===//
#ifndef P3_BASIC_DIAGNOSTICS_H
#define P3_BASIC_DIAGNOSTICS_H

#include "p3/Basic/SourceLocation.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/StringSet.h"
#include "llvm/ADT/Twine.h"

#include "llvm/ADT/SmallVector.h"

#include <string>

namespace llvm {
class raw_ostream;
}

namespace p3 {

class SourceManager;

enum class Severity { Note, Remark, Warning, Error, Fatal };

/// The deepest tree of expressions, statements and routines accepted: one
/// level for each operator of a chain, each selector, each 'else if' and so
/// on. Deeper is a fatal error, as the compiler walks the tree recursively
/// (Support/LargeStack.h).
inline constexpr unsigned MaxTreeDepth = 5000;

/// One diagnostic as the engine gives it out: a note is its own event, after
/// the diagnostic it belongs to.
struct DiagnosticInfo {
  Severity Sev;
  SourceLocation Loc;
  std::string Message;
  llvm::SmallVector<SourceRange, 2> Ranges;
};

/// Receives the diagnostics as data (the language server), instead of or as
/// well as their printing.
class DiagnosticConsumer {
public:
  virtual ~DiagnosticConsumer() = default;
  virtual void handle(const DiagnosticInfo &D) = 0;
};

class DiagnosticsEngine {
  SourceManager &SM;
  DiagnosticConsumer *Consumer = nullptr;
  bool PrintWithConsumer = false;
  llvm::raw_ostream &OS;
  std::string ProgName = "p3";

  bool ShowColors = false;
  bool WarningsAsErrors = false;
  unsigned ErrorLimit = 0; ///< 0 = unlimited
  llvm::StringSet<> DisabledWarnings; ///< groups turned off with -Wno-<group>

  unsigned NumErrors = 0;
  unsigned NumWarnings = 0;
  bool FatalOccurred = false;
  /// Notes attach to the preceding diagnostic and are dropped with it.
  bool LastDiagSuppressed = false;
  /// Warnings given so far (file:line:col:message), and whether to drop a
  /// repeat: the compiler parses again after computing compiletime
  /// constants (Compiletime.cpp).
  llvm::StringSet<> WarningsSeen;
  bool SkipRepeatedWarnings = false;
  bool Muted = false;

  void emit(Severity S, SourceLocation Loc, const llvm::Twine &Msg,
            llvm::ArrayRef<SourceRange> Ranges);
  void emitTooManyErrors();

public:
  DiagnosticsEngine(SourceManager &SM, llvm::raw_ostream &OS);

  SourceManager &getSourceManager() const { return SM; }

  /// With a consumer every diagnostic goes to it; it is printed too only if
  /// Print (the default is not).
  void setConsumer(DiagnosticConsumer *C, bool Print = false) {
    Consumer = C;
    PrintWithConsumer = Print;
  }

  void setProgName(llvm::StringRef Name) { ProgName = Name.str(); }
  void setShowColors(bool V) { ShowColors = V; }
  void setWarningsAsErrors(bool V) { WarningsAsErrors = V; }
  void setErrorLimit(unsigned N) { ErrorLimit = N; }

  void report(Severity S, SourceLocation Loc, const llvm::Twine &Msg,
              llvm::ArrayRef<SourceRange> Ranges = {});

  void error(SourceLocation Loc, const llvm::Twine &Msg,
             llvm::ArrayRef<SourceRange> Ranges = {}) {
    report(Severity::Error, Loc, Msg, Ranges);
  }
  void warning(SourceLocation Loc, const llvm::Twine &Msg,
               llvm::ArrayRef<SourceRange> Ranges = {}) {
    report(Severity::Warning, Loc, Msg, Ranges);
  }
  /// A warning in a named group ("unused-variable"); printed with a
  /// "[-W<group>]" suffix unless the group is disabled.
  void warning(llvm::StringRef Group, SourceLocation Loc, const llvm::Twine &Msg,
               llvm::ArrayRef<SourceRange> Ranges = {}) {
    if (!DisabledWarnings.contains(Group))
      report(Severity::Warning, Loc, Msg + " [-W" + Group + "]", Ranges);
  }
  void disableWarning(llvm::StringRef Group) { DisabledWarnings.insert(Group); }
  void enableWarning(llvm::StringRef Group) { DisabledWarnings.erase(Group); }
  void setSkipRepeatedWarnings(bool V) { SkipRepeatedWarnings = V; }
  /// While muted, nothing is reported or counted (Sema on a tree that has
  /// syntax errors: its follow-on errors would only mislead).
  void setMuted(bool V) { Muted = V; }
  bool isMuted() const { return Muted; }
  bool isWarningEnabled(llvm::StringRef Group) const {
    return !DisabledWarnings.contains(Group);
  }
  bool isLibraryLocation(SourceLocation L) const;

  void note(SourceLocation Loc, const llvm::Twine &Msg,
            llvm::ArrayRef<SourceRange> Ranges = {}) {
    report(Severity::Note, Loc, Msg, Ranges);
  }
  void fatal(SourceLocation Loc, const llvm::Twine &Msg) {
    report(Severity::Fatal, Loc, Msg);
  }

  /// Location-less convenience overloads ("p3: error: ...").
  void error(const llvm::Twine &Msg) { error(SourceLocation(), Msg); }
  void warning(const llvm::Twine &Msg) { warning(SourceLocation(), Msg); }
  void note(const llvm::Twine &Msg) { note(SourceLocation(), Msg); }
  void fatal(const llvm::Twine &Msg) { fatal(SourceLocation(), Msg); }

  unsigned getNumErrors() const { return NumErrors; }
  unsigned getNumWarnings() const { return NumWarnings; }
  bool hasErrors() const { return NumErrors != 0 || FatalOccurred; }
  /// True once a fatal error occurred or the error limit was reached; the
  /// compiler should stop as soon as practical.
  bool shouldStop() const { return FatalOccurred; }
};

} // namespace p3

#endif // P3_BASIC_DIAGNOSTICS_H
