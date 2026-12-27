# Threat model: what `--safe` guarantees and what it trusts

p3 is not a proof-carrying compiler. This page says what each `--safe` level
promises, what a promise rests on, and what is known to get through. Where a
sentence here and the code disagree, that is a bug in one of them: report it.

Status: 2026-12-21. Both compilers (`p3` and `p3-self`) behave the same in
everything below; a difference between them is a bug.

## What is being protected

A program that compiles without error, runs, and is given hostile or
unlucky input. The question for each level is: which memory errors and
silent wrong results can the program still have, and who is to blame
(the program, or p3)?

Out of scope: a malicious *program* (p3 is not a sandbox), a malicious
compiler or toolchain, side channels, and denial of service by a valid
program (an infinite loop, a large allocation).

## The three levels

| Level | What changes | What it promises |
|---|---|---|
| `standard` (default) | Nothing beyond the language's own rules. Range checks (`{$R}`) and overflow checks (`{$Q}`) are on by default in every level, and stay under the program's control. | Plain Pascal: no promise about pointers, `@`, `GetMem`, or use after `Free`. |
| `checked` | Turns on the `unsafe` warning (`--Wunsafe`) and nothing else. | A warning for each escape-hatch construct used outside an `unsafe` region. It adds **no run-time check** and changes no generated code. |
| `verified` | Checked, plus compile-time rules: `{$T+}` forced (`@x` is typed), a borrowed value can only go to a `borrowed` parameter, pointers into an `Arena` are tied to its life, a stale span is an error instead of a warning. All of them switch off inside `unsafe`. | In code outside `unsafe`, those specific errors are rejected at compile time. It is a set of listed rules, **not** a proof that the program is memory-safe. |

Rules that are **not** tied to `--safe` and apply wherever they are written:
`owned`/`move` flow checking, `moveonly`, `{$nullsafe}`, `{$nilpointers}`, `{$pointermath}`,
`{$memtracking}`. Choosing `verified` does not turn these on.

## What each level trusts

A guarantee above holds only if all of these do:

| Trusted | Why it matters |
|---|---|
| LLVM (optimizer, code generator), and the linker | A miscompile in them is a miscompile of a verified program. |
| The C runtime in `runtime/` and the Pascal `rtl/` | Allocation, strings, I/O, threads, the bounds table behind `{$pointermath checked}`. Written in C and in Pascal with `unsafe`. |
| libc and the operating system | `malloc`, `memcpy`, threads, signals. |
| `external` routines and C libraries (sqlite3, libpq, ODBC, raylib, ...) | p3 does not read their headers or contracts. A declaration that is wrong about a type or an ownership rule is trusted. `[NoOwnerEffects]` is the declaration's word. |
| `unsafe ... end` and `unsafe(expr)` | The pointer-safety rules are off inside. What the code does there is the author's responsibility, and `verified` code that calls into it relies on it. |
| `{$R-}`, `{$Q-}`, `unchecked ... end`, `--fno-range-checks`, `--fno-overflow-checks` | Range and overflow checks are off in those places. The result wraps or goes out of range silently. |
| Check elision (`ValueRange`) | A check p3 decides is redundant is removed. A bug there is a missing check. The same goes for the checks of neighbouring elements in a loop (`a[i]`, `a[i + 1]`, ...), which `-O2` and `-O3` turn into one test before a copy of the code without them. `--fno-check-elision` and `--report-checks` show what was removed or kept. |
| `--memtracking=off` and `{$memtracking off}` | Blocks that are not recorded cannot be bounds-checked; a checked operation on one is then a run-time error, not a pass. |
| The two compilers agreeing | `p3-self` copies `p3`'s generated IR by design, so a code-generation bug they share is found by neither. |
| `p3 verify` and its solver | Only for what `verify` says it proved, and only for the assumptions it prints. By itself it removes no check from the program. |
| `-felide-proved-checks=FILE` | The checks of the routines that `FILE` says are proved are left out. This trusts the verifier, the solver, [verification-semantics.md](verification-semantics.md) and `FILE` itself (whoever writes it can remove checks); a bug there is a missing check. What a proof assumes about a call is checked at the routine's entry; that no other thread writes what it reads by reference is not. Off unless given. |

## Known holes

Each hole is a way for a program to get past what a level appears to say, in
code outside `unsafe`. Each has a task in `localdocs/todo.md` ("Threat model
holes").

| # | Hole | Seen at |
|---|---|---|
| H1 | **`@` is only partly tracked.** Under `verified`, the address of a local, and `@a[i]` followed by a change to `a`, are followed (see README "`@` and where the pointer goes"). Not followed: a pointer that goes through a field or an array element, the address of a `var`/`const` structured parameter stored in a global, and `@` of a field of an object; outside `verified` nothing is. | README "`@` and where the pointer goes"; `lifetime.md` section 3 |
| H2 | **Plain references to owned objects.** A non-owned class reference taken before `Free` or `move` dangles; reading an owned field into another variable is never followed. | `ownership.md` section 12 |
| H4 | **`borrowed` is half a borrow checker.** Not followed: what a method does with the object it is called on (`B.Register`: the method may keep `Self`). Closing it needs a way to say a method does not keep its receiver, and a check of the method's body. | README "borrowed"; `ownership.md` section 12 |
| H5 | **Spans: staleness is partial.** A span always holds its owner (so it never views freed memory), but the warning that it shows old contents is not given for: a span of a class field reached through another object's field (`A.B.Buf[0..1]`), a change in another routine, or a change later in the same loop body than the span's use. | README "Spans"; `lifetime.md` section 3 |
| H6 | **Arenas and threads.** An arena is not thread-safe and nothing checks that one is not shared between tasks. (Closed 2026-12-22: a callee that resets an arena it also got a pointer into; a nested routine or lambda that resets an outer arena; calls through procedural values; an arena in a field or global, which is rejected.) | `ownership.md` sections 12, 13 |
| H7 | **No exclusivity.** Two mutable references to one object are not checked. Deliberate (`lifetime.md` section 5). Iterator invalidation is partly caught: a variable that a `for x in V` loop goes through (a dynamic array, an `AnsiString` or a class with `GetEnumerator`) and that the body assigns, passes as a `var` argument or changes with `SetLength`, `Delete` or `Insert` is reported under `--Wunsafe` (`--safe=checked`), unless a `Break` or `Exit` follows at once; the loop holds the array as it was when it began, so a reallocation leaves it reading freed memory. **Not caught:** a method that changes a collection (`for x in L do L.Delete(...)`), and the same variable reached through a field, a pointer or another name. | `ownership.md` section 12 |
| H8 | **Cycles and double free by other means.** Owned fields that form a cycle (`A.Other := B; B.Other := A`, or `A.Next := A`), or one object with two owners, are not caught when they are built. Freeing a cycle is a runtime error ("owned fields form a cycle: an object would be freed twice"; it was a glibc `double free` abort), because the runtime keeps the set of objects whose owned fields are being freed. An object with two owners is a runtime error at the second assignment ("an object that has an owner cannot be given to a second one"): every object has an owner word after its VMT pointer, set when an owned variable, field or array element takes it, cleared by `move` and when the owner lets go. **Not caught:** a cycle that is never freed, an owner kept through an unchecked store (`unsafe` pointer writes, `absolute`), and a check at compile time (it is a run-time error). An owned class field named `Parent`, `Owner`, `Prev`, `Previous`, `Back`, `Container` or `Outer` is warned about at its declaration (`--Wno-owned-backref`); it guesses from the name only. A class that owns its own type (a list, a tree) is fine; only a cycle between objects, or a shared owner, is the bug. `FreeMem` of a block C allocated is a user error. | `ownership.md` section 12 |
| H10 | **Shared compiler back end.** A code-generation bug common to `p3` and `p3-self` is invisible to comparing them. Free Pascal is the independent opinion today (`utils/random-programs.py --fpc`): 20,000 random programs (10 seeds of 2,000; 16,955 ran to the end under `p3 -O0`, almost all of them compared) gave no difference. That covers what the generator makes (`longint`, `int64`, `byte`, a subrange, `char`, enumerations, arrays, records, `case`, `div`/`mod`, `abs`, `sqr`, calls) and stops where Free Pascal's wider arithmetic differs from p3's (T2, T4: narrow unsigned operands, the width of the destination), which it avoids, so those rules have no independent check outside `--audit`. `utils/p3-reference.py` (H10b) is that third opinion for those rules: its own parser and evaluator of the integer rules of `docs/verification-semantics.md`, compared with both compilers on random programs aimed at them, and run on 80 random programs in the test suite (`tests/codegen/reference-fuzz.test`; a bug planted in the type of a `Cardinal` with a signed operand made 35 of 400 differ), and checked against the examples of the rules (`tests/codegen/reference.test` runs it on `tests/run/semantics-*.pas`: it must reproduce every one it can run, and says which are outside its subset). Its first run found four behaviours the document stated wrongly or not at all (T3 with a `Word` or a constant, unary minus of an unsigned type, `Inc`/`Dec` under `{$Q-}`), now rules T3, A12 and A13 with tests. Its programs include subranges (rule T7). On 21,000 random programs with edge literals it agrees with both compilers on every one (the constant folding it first disagreed with is rule T6). | `rattle-comparison.md` |
| H11 | **`p3 verify` is partial.** Floating-point values and `case`-like constructs are `unknown` (nothing is claimed about them); integer casts, `and`/`or`/`xor`/`not` and `shl`/`shr` are encoded (rules T5, A8-A11), and tested against compiled runs. A routine reported `proved` is proved only for what it lists. | `docs/verification.md` |
| H12 | **Caches.** Audited (R8, 2026-12-22): a source generator's build is keyed on its source, every unit and include it read, the `-I` directories and the compiler's bytes; its output on the model and the generator's bytes. `p3 verify` answers are keyed on the script, the solver's path and `--version`, and a format number (no readable version: nothing is kept). A separately compiled unit's object is keyed on the compiler's version, the language, target and code generation options (including the runtime-inlining ones) and, from `-O1`, a hash of the runtime IR. `compiletime` results are keyed on the program, its arguments, every source it read and the compiler's bytes. An object's stamp also has a hash of the compiler's bytes (not only its version string), so a rebuilt compiler does not keep old objects. (`P3_COMPILER_ID`, if set, stands in for the bytes: the test suite gives the C++ compiler and the self-hosted one the same name to compare the stamps they write.) **Still open:** the language server's caches were not audited. A stale entry can make a check pass that should not. | `src/driver/Generators.cpp`, `Verify.cpp`, `Driver.cpp` (`objectFlags`), `Compiletime.cpp`, `Linker.cpp` (`compilerHash`) |
| H13 | **Tracking limits.** More than 32 `owned` variables or 8 arenas in one routine is a compile error, not a silent skip; this one is safe but rejects programs. | `ownership.md` section 12 |

## What this page does not claim

- That a program accepted under `verified` has no undefined behaviour. It
  has none of the specific errors listed in the table, outside `unsafe`, and
  none in H1 to H8 that are not named there.
- That `p3 verify` makes a build safe. It reports; a build removes nothing for it
  unless `-felide-proved-checks` is given, and is then no safer, only faster.
- That the C runtime is free of bugs. It is tested (`tests/run`, ASan and
  UBSan runs in CI), not proved.

## How to read a build's reliance

`p3 --report-unsafe` (or `--report-unsafe=json`) prints, on the standard
error, each place the build relied on something this page lists as trusted:

| Kind | What it is |
|---|---|
| `unsafe` | an `unsafe` block or `unsafe(...)` expression |
| `unchecked` | an `unchecked` block or expression |
| `escape` | an escape-hatch construct used *outside* `unsafe` (the text says which): pointer arithmetic and indexing, an untyped `@`, `absolute`, variant records, `GetMem`/`FreeMem`/..., untyped casts, an `external` variable used |
| `external` | an `external` declaration |
| `range-off`, `overflow-off` | `{$R-}` and `{$Q-}` |
| `pointermath-unchecked` | `{$pointermath unchecked}` |
| `memtracking-off` | `{$memtracking off}` |
| `asm` | an `asm` block, in `unsafe` or not: its routine, processor and the registers it says it changes. Nothing checks that what it does to memory and registers is what it says. Also each routine whose body is asm, with the registers it uses: nothing checks that it keeps those it must, beyond a warning |
| `checks-proved` | a routine whose checks `-felide-proved-checks` left out (only when it is given) |

It also states the settings that decide the rest: the `--safe` level, whether
`--fno-range-checks` or `--fno-overflow-checks` were given, and `--memtracking`.
Every unit the build read is included, the library's too, each with file, line
and column; `--report-unsafe-exclude=rtl/` (repeatable) leaves out the files
whose path starts with the text or has it after a `/`. The report can be set
in `p3.json` (`"reportUnsafe": true` or `"json"`, also in a task). The JSON has
`totals` by kind; a job can fail when a total grows:

```
p3 --report-unsafe=json app.pas 2>&1 >/dev/null | jq -e '.totals.all <= 12'
```

`--verbose` lists the `unsafe`, `unchecked` and `checked` regions and the
`asm` blocks. `--report-checks` lists the run-time checks that remain (and,
with `-felide-proved-checks`, those left out as proved). Not listed
as entries: a `--memtracking=off` on the command line (it is in the settings),
and `{$R-}`-like settings given in a `p3.json` or a task (`rangeChecks`,
`overflowChecks`; they are in the settings).
