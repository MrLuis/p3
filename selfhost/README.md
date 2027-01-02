# The self-hosted p3

p3 written in Pascal (the dialect in [DIALECT.md](DIALECT.md)); the plan is
[../localdocs/SELFHOST.md](../localdocs/SELFHOST.md). It links with libLLVM (its back end calls
the LLVM-C API), so it needs three things from the CMake build: the target
initializers of that LLVM (`build/selfhost/llvmtargets.inc`, written by
`cmake/GenLlvmTargets.cmake`, so building needs no Python; `utils/seed.py`, which has no
CMake, uses `utils/gen-llvm-targets.py`, and a test checks that they agree), `libp3LatePasses.a` next to it, and the link
options, in `build/selfhost/flags.txt` (e.g. `-I build/selfhost
-Lbuild/selfhost -lp3LatePasses -L/usr/lib/llvm-23/lib -lLLVM-23
-lstdc++`; `-lc++` on macOS).

One part of it is not Pascal: the optimizer
([../src/codegen/LatePasses.cpp](../src/codegen/LatePasses.cpp), the library
`p3LatePasses`), which runs LLVM's pipeline and then, at `-O2` and above,
p3's own passes. Those use LLVM's C++ analyses, which the C API does not
offer; and the C API can only ask for a pipeline by name, which at `-O1`
(and so `-Oz`) turns vectorization off. So the two compilers share the code,
and `pcllvm.pas` calls it through one C function. It must not depend on
anything else in `src/`.

At `-O1` and above the two compilers' IR is not byte for byte the same, as it
is at `-O0`. The C++ p3 optimizes the module it built in memory, the
self-hosted one the same module read from IR text. Reading it changes the
names, and the order in which LLVM lists each value's uses, which passes
visit in turn. So `phi` operands may come in another order, and now and then
an inferred flag (`nsw`, `nonnull`) is on one side only. (Checked on
2026-11-30: a C++ p3 changed to read its own IR back wrote the
self-hosted compiler's output byte for byte; one that also kept the use order
matched the normal C++ p3 except for names.) Compare with
`opt -passes=strip`, and expect a few such differences in large programs.

On Linux and macOS, `ninja -C build p3-self` builds it with p3 and those
options. On Windows the same target works another way: p3 compiles it to an
object (`build/selfhost/p3-self.obj`) and CMake links that, so there is no
`flags.txt`, and what needs it (the `selfhost-build` tests, `seed`, the
bootstrap's separate-units path) is left out. The rest of
the test suite runs with it (`P3_UNDER_TEST`). `check-bootstrap` works
there too: CMake builds stages 2 and 3 as it builds stage 1, and
`utils/bootstrap.py` compares them (their objects, not the executables,
which hold the time they were linked). Running programs and asking about paths go
through C++ there too
([../src/selfhost/HostSupport.cpp](../src/selfhost/HostSupport.cpp), the
library `p3HostSupport`), which uses the LLVM functions the C++ p3 uses;
`-dP3_HOST_SHIM` builds that variant on Linux, to test it (add
`-lp3HostSupport -lp3LLD` before `-lp3LatePasses`). With
`-DP3_EMBED_LLD=ON`, both compilers link Windows programs with lld inside
them (the library `p3LLD`). Windows CI builds and tests this configuration
only.

The build, the bootstrap and the seed compile it with `-O2
-fno-inline-runtime`: with the runtime inlined, building it takes two to
three times the time and memory, and it compiles about 10% faster at `-O0`.

It is built by p3 (the C++ p3, or a stage 1 from a seed). It does not have to
build with Free Pascal any more (SH5, [DIALECT.md](DIALECT.md)), and nothing
builds it with Free Pascal:

```sh
build/bin/p3 --mode=tp $(cat build/selfhost/flags.txt) -I selfhost selfhost/p3.pas -o build/p3-self
```

| File | Contents |
|------|----------|
| `pcsys.pas` | the only unit calling C: files, output, environment, processes |
| `pcsysposix.inc`, `pcsyshost.inc` | its processes and paths: Linux and macOS, and Windows |
| `pcutil.pas` | arena, interned names, lists, maps, buffers, `%g` formatting |
| `pcdiag.pas` | source manager and diagnostics (same output as the C++ p3) |
| `pclex.pas` | lexer, directives, `{$I}` includes, conditional compilation |
| `pcast.pas` | the syntax tree (variant records in the arena) |
| `pcparse.pas` | recursive-descent parser with the C++ parser's error recovery |
| `pcprint.pas` | tree dumps (`--emit-ast`, `--emit-parse-tree`) |
| `pctypes.pas` | semantic types: constructors, predicates, names |
| `pcscope.pas` | name scopes (with scopes, unit imports) |
| `pcsema.pas`, `pcsemastmt.inc` | semantic analysis (Sema.cpp) |
| `pcsemaasm.inc`, `pcasm.pas` | `asm` blocks (SemaAsm.cpp) and the facts about x86 (64 and 32-bit) and ARM64 they need (AsmX86.h, AsmArm64.h) |
| `builtins.inc` | generated from `include/p3/AST/Builtins.def` |
| `tokens.inc` | generated from `include/p3/Lexer/TokenKinds.def` by `utils/gen-selfhost-tables.py` |
| `pcir.pas` | a builder for textual LLVM IR that prints exactly as LLVM 23 prints the C++ p3's module: constant folding, names, block order, alignments, metadata. Checked against LLVM itself (below) |
| `pclayout.pas` | how types lie in memory: sizes and field offsets, for `pcgen` and Sema's `SizeOf` (TypeLayout.cpp) |
| `pcgen.pas`, `pcgenstmt.inc`, `pcgendbg.inc` | code generation and debug information (CodeGen.cpp) |
| `pcdriver.pas` | the back end of the driver: clang for `-S`, `-c` and `-O`, linking with the runtime, `--target`, `--version` |
| `pcllvm.pas` | the LLVM-C API: parse, verify, optimize and emit in process (Backend.cpp) |
| `version.inc` | generated from `CMakeLists.txt` |
| `p3.pas` | the driver: options (as llvm::cl parses them), unit loading, the dumps, code generation |

It accepts the same languages as the C++ p3, including classes and
exceptions with `--mode=objfpc` (PLAN.md M13, M14), though it is itself
written without them (DIALECT.md).

The Pascal compiler writes LLVM IR as text, then libLLVM parses, verifies,
optimizes (with the C++ p3's own code, see above) and compiles it
in process, with a target machine set up like the C++ p3's; the default
triple, data layout, host CPU and target checks come from LLVM too. It
links like the C++ p3 (`$P3_CC`, else clang-23, clang, cc or gcc) with
`$P3_RUNTIME_LIB`, else `../lib/libpascalrt.a` next to its executable; `-L`
and `-l` add libraries. The unit library is `$P3_UNIT_DIR`, else
`../lib/pascal` next to its executable. Its `--emit-llvm` output at `-O0` is byte-identical
to the C++ p3's (SELFHOST.md S10), and so are `-S` and `-c` at `-O0`. At
`-O1`-`-O3` the code can differ slightly: the C++ p3 optimizes the module it
built in memory, the Pascal compiler one parsed from text, whose use lists
are in another order (which a few passes depend on) and whose name counters
start at zero.

Testing:

- `tests/run.sh p3`: unit tests (`t_*.pas`).
- `pcir.pas` against LLVM (`tests/ircheck.pas`; see the next section).
- `utils/selfhost-diff.py --ref build/bin/p3 --new build/p3-self tests selfhost`:
  compares output, diagnostics and exit status with the C++ p3
  (`--action=--emit-parse-tree` for the parser). Add `--all-files <fuzz
  corpus>` for fuzzer inputs.
- `utils/selfhost-lint.py selfhost/*.pas`: dialect rules.
- `P3_UNDER_TEST=build/p3-self lit -sv build/tests/sema`: the C++ test
  suite run against the Pascal compiler (sema, lexer and parser pass).
- `P3_RUNTIME_LIB=$PWD/build/lib/libpascalrt.a P3_UNDER_TEST=build/p3-self
  lit build/tests`: the whole suite against the Pascal compiler (all pass);
  `utils/iso7185pat.py build/p3-self` runs the ISO conformance test
  (793/793).
- IR parity: `utils/gen-pascal.py --mode iso|tp --count N --seed S --out DIR`
  writes random valid programs; `utils/selfhost-diff.py --ref build/bin/p3
  --new build/p3-self --action=--emit-llvm --extra="-g -o -" --modes=iso DIR`
  must report 0 differences (also without `-g`, and on the repository and
  the fuzz corpora). A Pascal compiler built at `-O0` needs a large stack for
  deeply nested sources (`ulimit -s unlimited`).
- The bootstrap: `ninja -C build check-bootstrap` runs `utils/bootstrap.py`,
  which builds stage 1 (by p3), stage 2 (by stage 1) and stage 3 (by stage
  2) into `build/bootstrap/stageN/{bin,lib}` and checks that stages 1-3
  write the same IR for `p3.pas`, that stages 2 and 3 write the same IR
  for every `.pas` file of the repository in both modes, that the stage 2
  and stage 3 executables are identical, and that stage 3 builds a working
  program. `utils/selfhost-diff.py --ref A --new B
  --action=--emit-llvm --extra="-o -" ...` compares any two compilers' IR
  on more inputs (fuzz corpora).
- The stage-1 seed: `ninja -C build seed` writes `build/seed/p3-seed-*`;
  `utils/seed.py bootstrap --seed <seed> [--from ir]` bootstraps from it
  without the C++ p3 (needs `cc`, `c++`, libLLVM 23 with its headers and
  `llvm-config`, and clang for `--from ir`). See SELFHOST.md S11.
- Separate units: `utils/bootstrap.py --separate` also builds the compiler
  from its separately compiled units (each unit with `-c`, then `p3.pas`
  with `-fseparate-units`; objects are written next to the sources, so it
  works on a copy of `selfhost/`).
- Memory: `utils/selfhost-asan.py --build build` builds `build/bin/p3-self-asan`,
  the Pascal compiler with AddressSanitizer (run it with
  `ASAN_OPTIONS=detect_leaks=0`). It is built with `-dP3_CHECKED_ARENA`, so
  that each arena block is a heap allocation of its own: in the normal arena
  running past a block is not seen. The optimizer and libLLVM are not
  instrumented, and AddressSanitizer does not find reads of uninitialized
  memory.
- Fuzzing: `utils/selfhost-fuzz.py --ref build/bin/p3 --new
  build/bin/p3-self-asan` gives both compilers the same mutated programs and
  reports crashes, hangs, and different diagnostics or IR (`--seed`,
  `--count`; `--corpus` runs files as they are, e.g. a p3-fuzz corpus).
  An input over the time limit (`--timeout`, 60 s) is compiled again at the
  end, by itself, with a longer one (`--alone-timeout`, 300 s), and its times
  are printed: it is a hang if it passes that one too.
  Programs with compiletime routines or generators are left out, as
  compiling them runs code. CI runs both (the `selfhost-safety` job).
- Deep nesting: both compilers accept trees of expressions, statements and
  routines 5000 levels deep (`maxTreeDepth`; brackets, blocks and types
  within one another: 256, as the parser counts them) and report an error
  beyond that. Both compile on a thread with a 1 GB stack, of which only
  what is used takes memory
  ([../src/support/LargeStack.cpp](../src/support/LargeStack.cpp)): the
  self-hosted compiler's code generator takes up to 170 KB a level (measured
  on Linux ARM64). A new recursive pass must go through the checker's
  counted entry points or count its own levels, and frames that grow past
  200 KB a level would not fit. If the system refuses such a stack (a limit
  on virtual memory), the compiler runs on its usual one.
- The sources' strings have no length limit (`{$H+}`, DIALECT.md): with
  short strings the compiler cut names, paths and messages at 255
  characters, and could hang. `tests/driver/long-text.test` covers them.
- Compiletime constants and generators share a cache next to the source, so a
  sweep over their test inputs must run with `--jobs=1`.
- lit runs all of these: `tests/run/selfhost.test`, `tests/selfhost/*.test`.

## The IR builder and LLVM

`pcir.pas` is a second implementation of parts of LLVM: the data layout
rules, `IRBuilder`'s constant folding and the printer. Comparing the two
compilers' IR only covers what the test programs make them write, so
`tests/ircheck.pas` compares `pcir` with the linked libLLVM directly. The
C++ p3 takes no part: **for what `pcir` does, the reference is LLVM**,
whichever compiler leads.

For what the compilers should emit, neither is the reference by default, also
if new features start in Pascal: while both exist their output is compared,
the language documentation and the tests settle a difference, and a feature
written in one is ported to the other and compared the same way. LLVM alone
cannot settle it: a code generator may rightly differ from what `IRBuilder`
would fold (a pointer difference is instructions even of constant addresses).

- Without arguments it builds the same IR with `pcir` and with `IRBuilder`
  (the C API) and compares the printed modules: every operation in `pcir`'s
  tables over edge values (integers of 1 to 256 bits, NaNs and the other
  special doubles), casts, selects, aggregates, addresses, memory
  instructions, calls, control flow and names. Sizes, alignments and field
  offsets of a few hundred types are compared with `TargetData`, for the
  targets p3 supports and, where this LLVM has them, i686, 32-bit ARM,
  RISC-V and WebAssembly. (Constant folding is compared on the host only:
  `IRBuilder`'s does not depend on the target.)
- The C API cannot build debug information or attribute groups as
  `IRBuilder` does. `ircheck --reprint` covers them: LLVM reads modules the
  compiler wrote at `-O0` and must print the same text. The order of a
  block's predecessors is left out there (reading changes it); the first
  part checks it.
- `utils/selfhost-ircheck.py coverage` fails if a routine or table of
  `pcir`'s interface is not in `ircheck.pas`.

**Adding IR.** An operation, cast or predicate goes in the table in
`pcir`'s interface; `pcir` stops with an internal compiler error on any
other, and the check runs over the tables. A new routine needs cases in
`ircheck.pas` (the coverage test says so). Neither notices a new path inside
an old routine, such as another kind of constant operand: add its cases by
hand. Do not write operand text outside `pcir`.

**On a new LLVM**, run `lit build/tests/selfhost/ircheck.test` before
looking at parity: it says where `pcir` no longer does what that LLVM does,
without the C++ p3. By hand:

```sh
build/bin/p3 --mode=tp -O2 $(cat build/selfhost/flags.txt) -I selfhost selfhost/tests/ircheck.pas -o build/ircheck
IRCHECK_DUMP=/tmp/ircheck build/ircheck   # keeps both texts of what differs
utils/selfhost-ircheck.py reprint --compiler build/bin/p3-self --check build/ircheck --extra="-g" tests selfhost examples bench rtl
```

A passing run says the two agree on what is listed, not on all of LLVM. It
does not cover the C++ the compilers share (the optimizer), which is LLVM's
own.
