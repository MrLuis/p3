// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Directives.h - Compiler directives in comments -------------*- C++ -*-===//
//
// `{$R-}`, `{$Q+}`, `(*$R+,Q-*)` switch runtime checks from that point of the
// source onward (Turbo/FPC convention, also accepted in ISO mode):
//
//   R  range checks     (subranges, array indices, chr/succ/pred, ...)
//   Q  overflow checks  (integer + - * abs sqr, unary minus)
//   Wrap (no directive; unchecked blocks) integer values converted to a
//      narrower integer type wrap instead of being range-checked
//   T  typed addresses  ({$T+}, {$typedaddress on}: @x yields ^typeof(x))
//   MemTracking whether allocations are recorded ({$memtracking on|off|default})
//   PointerMath pointer arithmetic policy ({$pointermath off|unchecked|checked})
//   Unsafe (no directive; unsafe blocks / unsafe(e)) pointer-safety rules relaxed
//
// The lexer records each switch with its location; code generation asks
// whether a check is enabled at the location of the construct it emits.
// {$pop} records the state its {$push} saved, which may be the default.
// The parser records checked / unchecked and unsafe regions the same way.
//
//===----------------------------------------------------------------------===//
#ifndef P3_BASIC_DIRECTIVES_H
#define P3_BASIC_DIRECTIVES_H

#include "p3/Basic/SourceLocation.h"
#include "llvm/ADT/SmallVector.h"

#include <string>
#include <vector>

namespace p3 {

/// A place where the program turns safety checks off (or on again) for a
/// region: `unsafe ... end` and unsafe(e), `unchecked ... end` and
/// unchecked(e), and checked ... end and checked(e). p3 --verbose lists them.
/// The kinds from Escape on are only for --report-unsafe (what a build relied
/// on): an escape-hatch construct used outside `unsafe` (Detail says which),
/// an `external` declaration, {$R-} / {$Q-}, {$pointermath unchecked} and
/// {$memtracking off}. An asm block is for both; Detail is
/// "routine|processor|syntax|registers", the last ones between commas
/// ("VOLATILE": those a call may change); then "|whole" if it is the body of
/// the routine.
struct SafetyMark {
  enum Kind {
    UnsafeBlock, UnsafeExpr, UncheckedBlock, UncheckedExpr, CheckedBlock,
    CheckedExpr, Escape, External, RangeOff, OverflowOff, PointerMathUnchecked,
    MemTrackingOff, ChecksProved, AsmBlock
  };
  Kind K;
  SourceLocation Loc;
  std::string Detail;
};

class CheckDirectives {
  std::vector<SafetyMark> *Marks = nullptr;

public:
  /// Where the parser records the safety marks it meets (null: nowhere).
  void setMarks(std::vector<SafetyMark> *M) { Marks = M; }
  void mark(SafetyMark::Kind K, SourceLocation L, std::string Detail = "") const {
    if (Marks && L.isValid())
      Marks->push_back({K, L, std::move(Detail)});
  }

  enum Switch {
    Range, Overflow, Wrap, TypedAddress, PointerMath, Unsafe, MemTracking,
    Assertions, Contracts
  };

  /// {$heapstats on|report|debug}: the program counts its heap blocks and bytes
  /// (the runtime's counters are off otherwise); report also says at the end
  /// how many blocks are still there, debug also checks every block (double
  /// and invalid frees, writes past the end or after the free). One setting for the whole module,
  /// wherever the directive stands.
  enum HeapStatsMode {
    HeapStatsOff = 0, HeapStatsOn = 1, HeapStatsReport = 2, HeapStatsDebug = 3
  };
  int HeapStats = HeapStatsOff;

private:
public:
  /// A switch's state: off, on, checked (for PointerMath), or default.
  enum State : signed char { Off = 0, On = 1, Checked = 2, Default = -1 };

private:
  struct Event {
    const char *Where;            ///< pointer into the source buffer
    const char *BufBegin, *BufEnd; ///< the buffer (events apply per file)
    Switch S;
    State St;
  };
  llvm::SmallVector<Event, 4> Events; ///< in source order

public:
  void add(SourceLocation L, const char *BufBegin, const char *BufEnd,
           Switch S, bool IsOn) {
    addState(L, BufBegin, BufEnd, S, IsOn ? On : Off);
  }
  void addState(SourceLocation L, const char *BufBegin, const char *BufEnd,
                Switch S, State St) {
    Events.push_back({L.getPointer(), BufBegin, BufEnd, S, St});
  }

  /// The state of switch S at L as the switches so far set it (in L's
  /// buffer): that of the last event at or before L (of those at the same
  /// place, the last recorded); Default if none.
  State stateAt(Switch S, SourceLocation L) const {
    State St = Default;
    const char *At = nullptr;
    for (const Event &E : Events)
      if (E.S == S && L.isValid() && E.BufBegin <= L.getPointer() &&
          L.getPointer() <= E.BufEnd && E.Where <= L.getPointer() &&
          (!At || E.Where >= At)) {
        St = E.St;
        At = E.Where;
      }
    return St;
  }

  /// State of switch S at L, starting from Default.
  bool isEnabled(Switch S, SourceLocation L, bool Default) const {
    State St = stateAt(S, L);
    return St == this->Default ? Default : St == On;
  }
  bool empty() const { return Events.empty(); }
};

} // namespace p3

#endif // P3_BASIC_DIRECTIVES_H
