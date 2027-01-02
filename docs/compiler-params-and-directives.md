# Compiler parameters and directives

For building and installing, see [docs/build.md](build.md) and the
[README](../README.md).

## Compiler directives

All handled in `selfhost/pclex.pas` (the C++ compiler recognizes the same set).

**Conditionals**

- `$IF <expr>` — compile the following block if the compile-time conditional
  expression `<expr>` evaluates to true (supports macros, `defined(...)`,
  `declared(...)`, arithmetic/boolean operators, and `in [values]`)
  The values are integers, reals (`18.5`), strings and booleans. `CompilerVersion`
  and `RTLVersion` are 18.5, those of Delphi 2007 (the last Delphi with one-byte
  strings, as p3's are), so a library written for several Delphis takes its code
  for that one; they exist only in `$IF` and are declared, not defined
- `$IFDEF <sym>` — compile the following block if symbol `<sym>` is defined
- `$IFNDEF <sym>` — compile the following block if symbol `<sym>` is not defined
- `$IFOPT <letter>+` / `$IFOPT <letter>-` — compile the following block if that
  switch is on (off) here. `R`, `Q`, `C`, `T`, `H` and `A` follow the directives
  so far (`$push` and `$pop` too) and otherwise the command line or the project
  (`-fno-range-checks`, `-fno-overflow-checks`, `--fassertions`,
  `--safe=verified`); in an included file the first four start from the command
  line's, as its code does. `D` and `L` are `-g`, `O` is `-O1` and up. The other
  letters have no effect in p3, so they are off, except those that say what it
  always does: `I`, `J`, `V`, `X` and `Z` are on
- `$ELSEIF <expr>` — continue an `$IF` block with another conditional expression
- `$ELSE` — fallback branch when preceding conditional branches were false
- `$ENDIF` — close the current conditional block
- `$IFEND` — synonym for `$ENDIF`
- `$DEFINE <sym>` / `$DEFINE <sym> := <value>` — define a conditional symbol
  (or, when `{$macro on}` is active, a macro whose value expands in code and
  `$IF` expressions)
- `$UNDEF <sym>` — undefine a conditional symbol (and any macro with that name)

**Files / interfaces**

- `$I <file>` / `$INCLUDE <file>` — insert the contents of `<file>` at this
  point in compilation (quotes optional; single-letter `$I+`/`$I-` is treated
  as a switch rather than an include)
- `$interfaces <com|corba>` — choose whether interfaces declared after it use
  reference-counted COM interfaces (`com`, default) or plain CORBA-style
  interfaces (`corba`)

**Switch-like directives**

Single-letter switches (`$H+`, `$R-`, `$Q+`, `$T+`, `$A4`) can also be combined
in comma-separated lists like `{$R-,Q+,T+}`.

- `$H+` / `$H-`, `$longstrings on|off` — treat `string` as an `AnsiString`
  (`+`/`on`) or a `ShortString` (`-`/`off`)
- `$R+` / `$R-` — enable or disable runtime range checks (subranges, array
  indices, etc.) for code after the directive (default: on unless disabled via
  `--fno-range-checks`)
- `$Q+` / `$Q-` — enable or disable runtime integer overflow checks for code
  after the directive (default: on unless disabled via `--fno-overflow-checks`)
- `$C+` / `$C-`, `$assertions on|off` — check `Assert` statements (default: off
  unless enabled via `--fassertions`)
- `$contracts on|off` — check `requires` and `ensures` (default: off unless
  enabled via `--fcontracts`)
- `$T+` / `$T-`, `$typedaddress on|off` — enable or disable typed `@` addresses:
  when on, `@x` yields `^typeof(x)` instead of untyped `pointer` (in `tp` and
  `objfpc` modes; forced on by `--safe=verified`)
- `$pointermath unchecked|checked|off` — control pointer arithmetic (`p + n`,
  `p[i]`, `Inc`/`Dec`, `p - q`): `unchecked` allows raw pointer math, `checked`
  adds runtime heap allocation bounds checks, and `off` rejects pointer math
  and indexing at compile time while still allowing comparisons
- `$A+` / `$A-`, `$A1|2|4|8|16|32`, `$align 1|2|4|8|16|32|on|off` — set the
  maximum field alignment (in bytes) for records declared afterward (`on`/`+`
  sets 4-byte alignment; `off`/`-` sets 1-byte alignment)
- `$packrecords 1|2|4|8|16|32|C|DEFAULT|NORMAL` — set record field packing/alignment
  for records declared afterward (`C`, `DEFAULT`, and `NORMAL` select natural C
  layout)
- `$scopedenums on|off` — when on, values of enumerations declared afterward
  must be qualified by their type name (for example `TColor.Red`)
- `$inline on|off` — enable or disable `inline` expansion for routines marked
  `inline` (default: on in `objfpc` mode)
- `$coperators on|off` — enable or disable C-style compound assignment
  operators (`+=`, `-=`, `*=`, `/=`; default: on in `tp` and `objfpc` modes,
  off in `iso` mode; not saved/restored by `$push`/`$pop`)
- `$macro on|off` — enable or disable `$DEFINE NAME := value` macro expansion
  (default: off; not saved/restored by `$push`/`$pop`)
- `$nullsafe on|off` — enable or disable null-safe classes/interfaces in
  routines declared afterward (`T?`, `?.`, `??`; `p3`-specific, `objfpc` mode)
- `$nilpointers on|off` — enable or disable non-nil pointer checking in routines
  declared afterward (`^T?`, `P?`, `??`; `p3`-specific, `tp` and `objfpc` modes)
- `$asmmode att|gas|default|intel` — the syntax of `asm` blocks after it: AT&T's
  (default) or Intel's. ARM64 has one
  syntax, whatever the mode.
- `$push` / `$pop` — save and restore local switch settings (`$H`, `$interfaces`,
  `$inline`, `$scopedenums`, `$nullsafe`, `$nilpointers`, `$packrecords`/`$align`,
  `$R`, `$Q`, `$T`, `$asmmode`, and `$pointermath`; up to 21 nested
  levels; mode switches and `$macro` are not local)

**Mode** — `$mode delphi`

- The language is chosen by `--mode`, not in the source. In `objfpc` mode
  `{$mode delphi}` turns on a part of what it does in Free Pascal, from there to
  the end of the file (also if it is in an included file): records have methods,
  visibility sections and properties (`advancedrecords`), a `record helper`
  extends any type but a class or an interface, `type helper` is off, and
  `string` is an AnsiString (`{$H+}`). Switches after it change that. The rest is
  as in `objfpc` mode: generics need `generic` and `specialize`, and a routine is
  assigned with `@`. A warning in each file says so
- For code without the directive (written for Delphi only): `--mode=delphi`, or
  `"mode": "delphi"` in `p3.json`
- `{$mode objfpc}` after it ends it
- In `iso` and `tp` mode it is ignored, with a warning; so is every other
  `$mode`, in every mode

**Mode switches** — `$modeswitch NAME[+|-| on|off]`

- Effective switches (toggle behavior in `p3`):
  - `advancedrecords` — allow methods, visibility sections, properties, and
    class operators (`Finalize`, `AddRef` and `Copy` too) inside records (`objfpc`)
  - `typehelpers` — allow record and type helper declarations (`objfpc`)
  - `racechecks` — enable compile-time data-race checking on `spawn` blocks
    with `shared`/`isolated` qualifiers (`p3`-specific)
  - `result` — enable the implicit `Result` variable in functions in any mode
    (on by default in `objfpc`)
  - `out` — enable `out` parameters in any mode (on by default in `objfpc`)
  - `defaultparameters` — enable default parameter values in any mode (on by
    default in `objfpc`)
- Accepted when matching the active compiler mode (otherwise warned and ignored):
  - `class`, `objpas`, `properties`, `exceptions` — tied to `--mode=objfpc`
    (on in `objfpc`, off in `tp`/`iso`)
- Accepted when enabled (cannot be turned off; warned and ignored if disabled):
  - `cvar`, `initfinal`, `hintdirective`, `allowinline`
- Known-and-ignored (accepted when turned off, warned as unsupported if turned
  on):
  - `pchartostring`, `nestedcomments`, `classicprocvars`, `macprocvars`,
    `repeatforward`, `pointertoprocvar`, `autoderef`, `ansistrings`,
    `duplicatelocals`, `objectivec1`, `objectivec2`, `nestedprocvars`,
    `nonlocalgoto`, `isounaryminus`, `systemcodepage`, `finalfields`,
    `unicodestrings`, `cblocks`, `isoio`, `isoprogramparas`, `isomod`,
    `arrayoperators`

Any other single-letter switch (such as listing or short-circuit boolean
evaluation switches) is ignored. Unsupported multi-character directives emit a
warning and are ignored.

## Compiler parameters

As printed by `p3 --help` (parsed in `selfhost/p3.pas`, same set in the C++
compiler).

**Output and actions** (default: a linked executable named after the input)

- `-o <file>` — write output to `<file>` (default: input name without `.pas`)
- `-S` — emit target assembly (`.s`)
- `-c` — emit an object file (`.o`)
- `--emit-llvm` — emit LLVM IR (`.ll`)
- `--check` (also `-fsyntax-only`) — check syntax and types of a program or unit
  without generating code or writing output files
- `--emit-ast` — dump the parsed AST
- `--emit-parse-tree` — dump the parse tree (no semantic analysis; for testing)
- `--emit-tokens` — dump lexer tokens
- `--emit-model=<attr>` — print the source generator model of the types marked
  `[attr]` (for testing)

**Language**

- `--mode=<iso|tp|objfpc|delphi>` — language dialect (default: `iso`). `delphi`
  is `objfpc` where the program and its units start as after `{$mode delphi}`
  (above): only that part of Delphi mode. p3's own units stay as they are, a file
  with `{$mode objfpc}` is in `objfpc` mode from there on, and there are no
  warnings about it. `P3_OBJFPC` is defined, as in `objfpc` mode
- `--safe=<standard|checked|verified>` — safety level (default: `standard`).
  `checked` turns on the `unsafe` warning (`--Wunsafe`) and nothing else: it
  adds no run-time check. `verified` is `checked` plus compile-time rules (it
  forces `{$T+}` typed addresses on). What each level promises, and what it
  does not, is in [threat-model.md](threat-model.md).

**Source generators**

- `--generator=<file>` — build and run a source generator first (repeatable;
  the code it writes is included in the units that declare its types)
- `--generated-dir=<dir>` — where that code goes (default: `gen` next to the
  input)
- `--generator-timeout=<seconds>` — how long a generator, or the program
  computing a compiletime constant, may run (default 30)

**Optimization and code generation**

- `-O <level>` — optimization level 0-3 (default: `0`)
- `-Os` — optimize for size (like `-O2`, SLP vectorization on)
- `-Oz` — optimize aggressively for size (like `-Os`)
- `--ffast-math` — fast-math flags on floating-point instructions (off by default)
- `--fkeep-unused` — keep routines and data nothing reachable refers to (off by
  default: such code is pruned, also at `-O0`)
- `--fseparate-units` — link separately compiled units (each compiled with
  `-c` to `<unit>.o` next to its source; off by default)
- `--fwhole-program` — with `--fseparate-units`, from `-O1`: optimize the
  units' code (the `<unit>.ll` each `-c` compile at `-O1`+ leaves next to its
  object) as part of the program and link no unit objects, so unused unit
  code is dropped and every unit routine can be inlined. A unit compiled at
  `-O0` has no `.ll`; then p3 warns and links the objects. Off by default:
  each program re-optimizes its units, which costs the compile time
  separate units save
- `--fprofile-instr-generate[=<file>]` — build with LLVM's profile counters;
  the program writes `<file>` (`default.profraw` without one) when it ends.
  Needs LLVM's profile runtime (`libclang_rt.profile`, set
  `P3_PROFILE_RUNTIME` to name it). Routines inlined at `-O1`+ have no
  counters of their own. C++ `p3` only
- `--fprofile-instr-use=<file>` — optimize with such a profile, merged by
  `llvm-profdata merge` and taken at the same `-O` level. C++ `p3` only
- `--fno-omit-frame-pointer` — every routine of the program and its units
  keeps its frame pointer, so that profilers (`perf record -g`, samply, eBPF
  tools) can walk the stack (off by default). Routines of the runtime that are
  not inlined, and C libraries, are as they were built. With `-g`, a unit's
  routine also gets the linkage name `unit.routine`, for tools that read
  DWARF; gdb then shows and matches that name (`break mathu.fib`, not
  `break fib`). Tools that name functions from the symbol table (`perf`) do not
  use it
- `-g` — generate debug information (off by default)
- `--debug-format=dwarf|codeview` — the format of the debug information
  (`dwarf` by default; it implies `-g`). `codeview` is for Windows targets:
  the object carries CodeView, and linking writes `<program>.pdb` next to the
  executable, which WinDbg, Visual Studio, `cppvsdbg` and the Windows
  profilers (WPA, Superluminal) read; DWARF they cannot. lld writes the
  `.pdb`: the Windows `p3` has it inside; from another host, p3 links through
  `clang` (GNU ld, which `x86_64-w64-mingw32-gcc` uses, cannot), so that host
  needs `clang` and `lld` (on macOS, Homebrew's `lld` is a formula of its own:
  `brew install lld`). The Pascal
  runtime's own code has no CodeView, so the debugger shows source for your
  program and its units only. A CodeView `.pdb` does not carry typedef
  names, so a string and a dynamic array are pointers to structures named
  `ansistring` and `array of T`, which `editors/vscode/debug/p3.natvis` shows
- `--target=<triple>` — target triple (default: host), written as
  `x86_64-pc-linux-gnu`, `aarch64-apple-darwin`, ... The release packages
  (archives, Scoop, winget) have LLVM's X86 and AArch64 targets; a p3 built
  from source, or Homebrew's, has every target LLVM 23 was built with (X86,
  AArch64, ARM, RISCV, Mips, PowerPC, WebAssembly, AMDGPU, NVPTX, AVR,
  MSP430, BPF, Hexagon, Lanai, LoongArch, M68k, Sparc, SystemZ, VE, XCore,
  Xtensa), unless configured with `-DP3_LLVM_TARGETS` ([docs/build.md](build.md)). For a
  non-host triple `-S`, `-c` and `--emit-llvm` always work; linking an
  executable needs the runtime built for that target (see Cross-compiling:
  Windows has it).
- `-mcpu <cpu>` — target CPU (default: `generic`; `native` selects the host
  CPU and its feature set). Other names are the target's LLVM CPU names —
  e.g. for x86 `x86-64-v3`, `skylake`, `znver4`; for AArch64 `apple-m1`,
  `neoverse-n2` — passed to LLVM, which rejects unknown ones.
- `-mattr <features>` — target features, e.g. `+avx2,-sse4.2`. With `-mcpu` they
  decide the width of the vector instructions (SSE2, AVX2, AVX-512, NEON) and
  the program needs them: see "SIMD vectors" in the README. In `p3.json`: `cpu`
  and `features`; the command line wins. A single routine can ask for features
  with the attribute `[Target('avx2')]` (README, "One executable for old and
  new CPUs"); no option is needed for that. `[NoInline]` on a routine keeps LLVM
  from expanding calls to it, and `[AlwaysInline]` makes it expand them all
  (`inline` is only a hint). `[Verified]` is for `p3 verify`: its exit status
  is 1 unless the routine is proved.

**Cross-compiling**

Compilation to a non-host triple works as usual (`-S`, `-c`, `--emit-llvm`),
and the unit library takes the target's branches (`MSWINDOWS`, `LINUX`,
`DARWIN`).

Windows executables (64-bit x86) come from any host. Install MinGW-w64
(`brew install mingw-w64`, or the distribution's `mingw-w64` package); a
build of p3 then includes the runtime for Windows programs
([docs/build.md](build.md#the-runtime-for-windows-programs)), as do the
release archives. Then:

```sh
build/bin/p3 --mode=objfpc --target=x86_64-w64-mingw32 hello.pas   # hello.exe
```

p3 links with the target's own toolchain (`x86_64-w64-mingw32-gcc`, or
`P3_CROSS_CC`), statically: the program needs no DLL but Windows' own. Which
C library that is depends on the toolchain: UCRT (Windows 10 and later; for
example Homebrew's MinGW-w64) or msvcrt.dll (any Windows; for example
Debian's and Ubuntu's). p3 asks the toolchain's headers which one it links
and uses the runtime built for it; `P3_WINDOWS_CRT=ucrt` or `msvcrt` says
so instead. The whole unit
library works there, tasks, iterators and the network units included:
`netasync`, `netloop` and `nethttp` use Winsock, and wait on sockets with
the bundled [wepoll](https://github.com/piscisaureus/wepoll) (epoll over
the AFD driver's polling, BSD-2-Clause, in `runtime/wepoll`), as on Linux.
Two things differ: `TNetListenOpts.ReusePort` raises `ENetError` (Windows
has no `SO_REUSEPORT`; `netloop` shares one listener among its loops, as on
macOS), and `TNetLoop.WatchFd` takes sockets only.

32-bit Windows is `--target=i686-w64-mingw32`, with the toolchain
`i686-w64-mingw32-gcc` (Homebrew's and the distributions' `mingw-w64` have it; the
release archives do not have its runtime, so build p3). Its defines are `CPU32`,
`CPUX86`, `CPU386`, `CPUI386`, `WIN32`, `WINDOWS` and `MSWINDOWS`. The processor must
have SSE2. What to know there:

- A pointer has 4 bytes, but `SizeInt`, `PtrInt`, `NativeInt` and the like have 8 on
  every target, so a C `size_t` or `long` is declared as `LongWord` or `LongInt`.
- An `external` routine declared `stdcall` is called as the Windows API needs it
  there (elsewhere `stdcall` is C's convention). A callback is always `cdecl`.
- The network units (`netloop`, `netasync`, `nethttp`, `nethttp2`, `netgrpc`, `grpchealth`, `nettls`,
  `netws`) and `odbc` are for 64-bit targets.

Without the runtime for a target, p3 says how to build it; the MSVC triple
(`x86_64-pc-windows-msvc`) and other targets compile but do not link yet.

**Runtime checks**

- `--fassertions` — check `Assert` statements (off by default)
- `--fcontracts` — check `requires` and `ensures` (off by default)
- `p3 verify <files>` — prove with z3 or cvc5 that routines cannot fail a check
  and that their `ensures` hold (experimental)
- `-felide-proved-checks=<file>` — leave out the checks of the routines that
  `p3 verify --write-elision=<file>` proved and that have not changed since; what
  the proofs assume is checked where other code calls them (see
  [verification.md](verification.md#a-build-without-the-proved-checks))
- `--report-kept-locals` — list the local variables that a `try` keeps in memory
  instead of in registers, by the place of the `try`: those written in it and
  read after an exception, in its `except` or `finally` part or further on.
  They cost a store for each write, which can matter in a hot loop inside a
  `try`; a local copy for the loop avoids it
- `--emit-smt` — print what a verifier must prove of each routine, as SMT-LIB
  (experimental)
- `--fno-overflow-checks` — disable runtime integer overflow checks (on by default)
- `--fno-range-checks` — disable runtime range checks (subranges, array
  indices, ...; on by default)
- `--fno-zero-init` / `--fzero-init` — local arrays, records and strings start
  zeroed at `-O0` (the default there); from `-O1` they are not (use
  `--fzero-init` to ask for it)
- `--fno-inline-runtime` — do not inline the runtime's functions (from `-O1`
  they are, when compiling for the host)

**Searching and linking**

- `-I <dir>` — add a directory to the unit search path
- `-L <dir>` — add a directory to the library search path (linking)
- `-l <name>` — link with library `<name>`
- `--project=<file>` — read project settings from `<file>` (default: the first
  `p3.json` in the input file's directory or its parents)
- `--no-project` — do not read a project file

A project file's (or task's) `params` string is read as more options after the
command line's: see "The project file" in the [README](../README.md).

**Diagnostics**

- `--Werror` — treat warnings as errors (off by default)
- `--Wno-deprecated` — do not warn about uses of deprecated declarations
- `--Wno-owned-backref` — do not warn about an owned class field named `Parent`, `Owner`, `Prev`, `Previous`, `Back`, `Container` or `Outer` (an owner that points back at what owns it makes a cycle; make it a plain reference)
- `--Wno-unused-variable` — do not warn about unused variables
- `--fdiagnostics-color=<auto|always|never>` — colorize diagnostics (default: `auto`)
- `-d <name>` — define a symbol for conditional compilation (`{$IFDEF}`)
- `-d <name>=<value>` (or Free Pascal's `-d <name>:=<value>`) — define it with a
  value that `$IF` sees, as it sees a macro's; `{$macro on}` is not needed, and
  the name does not expand in code. Of two values the last counts, and the
  command line's replaces the one in the project's `defines`. `$DEFINE` and
  `$UNDEF` of the name drop the value. p3 gives no value by itself to the names
  of other compilers' versions: a program that tests `FPC_FULLVERSION` needs
  `-d FPC -d FPC_FULLVERSION=30301` or the like
- `--ferror-limit=<N>` — stop after N errors (default: `20`; `0` = no limit)

**Information**

- `--help` — display available options
- `--version` — display the version of this program
