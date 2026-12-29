# Working on p3

p3 is a Pascal compiler (LLVM 23) with two implementations that must behave
the same: the C++ `p3` (`src/`, `include/`) and the self-hosted `p3-self`
(`selfhost/*.pas`, written in the Pascal subset of `selfhost/DIALECT.md`).
This file is for agents changing the compiler. For writing programs *in* p3,
see [skills/p3/SKILL.md](skills/p3/SKILL.md).

## Rules that matter most

1. **Never get a pass by weakening a test or a check.** If a test fails, find
   out why and fix the cause. Do not loosen an expectation, delete or skip a
   test, widen a `CHECK`, turn a check off, or add a special case that makes
   the failing input pass. If you think the test is wrong, say so and show
   why; do not edit it quietly. The same goes for compiler checks (range,
   overflow, nil, ownership, `--safe` rules): a program that trips one is
   fixed, not given an escape hatch.
2. **Parity.** Every change to the language, a diagnostic, a flag, a
   `.p3i`/stamp/cache format or generated code goes into **both** compilers,
   with a test that runs under both (below). A difference between them is a
   bug. Do not suggest dropping one.
3. **Read before you write.** Find the existing code that does the nearest
   thing and follow it, in both compilers. Check `README.md` and `docs/`
   before claiming a feature does or does not exist.
4. **Say what you ran.** Report test failures with their output; do not report
   work as done that you did not build and run.

## Build

Needs CMake 3.20+, Ninja, a C++20 compiler, LLVM 23, `lit` and `FileCheck`
(see [docs/build.md](docs/build.md)).

```sh
cmake -G Ninja -S . -B build
ninja -C build p3 p3-lsp p3-self p3-lsp-self   # plain `ninja` does not build p3-self
```

## Test

Tests are lit files under `tests/` (`lexer parser sema codegen driver run
verify lsp selfhost unit windows`).

```sh
lit -s build/tests                                                # C++ p3
P3_UNDER_TEST=$PWD/build/bin/p3-self lit -s build/tests          # self-hosted
lit -sv build/tests/driver --filter name                         # one test
```

(Use your build directory's name in place of `build`.)

- Run the whole suite with **both** compilers after your last edit to
  anything other code depends on. If that is too slow, run the affected
  directories and say so.
- In a `RUN:` line `%p3` is the compiler under test (C++ or self-hosted by
  `P3_UNDER_TEST`), `%p3-project` honours `p3.json`, `%t` is a scratch path,
  `%S` the test's directory. A bare `p3` means the C++ compiler only.
- lit expands `%s`: write `\047` for a quote inside `printf`.
- Windows CI runs the whole suite. Paths there have a drive letter (a colon)
  and backslashes: do not write a regex or a `CHECK` that assumes `/` or a
  colon-free path.
- A bug fix comes with a test that fails without it. Run it before and after.

## Verification (`p3 verify`)

`p3 verify` turns routines into SMT-LIB and asks z3 or cvc5
([docs/verification.md](docs/verification.md)). A wrong assumption about what
compiled Pascal does lets it "prove" something false, so the rules it relies
on are listed in [docs/verification-semantics.md](docs/verification-semantics.md),
each shown by a `tests/run/semantics-*.pas` test.

- Change what is encoded (an operator, a type's width, a construct) only
  together with that page and a test that runs the compiled program and
  agrees with the proof. Both compilers must encode the same text
  (C++: `src/verify/`, runner `src/driver/Verify.cpp`; self-hosted:
  `selfhost/pcverify.pas`, runner `selfhost/pcverifyrun.pas`); an unsupported
  construct is `unknown`, never skipped silently.
- `tests/verify/` needs z3 (`REQUIRES: z3`) and some tests cvc5; they are
  unsupported without them, not passing. Install the solvers before relying
  on a green run.
- `tests/verify/rtl.test` and `selfhost.test` list the routines of `rtl/` and
  `selfhost/` that must stay `proved`: a unit that gets contracts goes there.
- Answers are cached under a key with the solver's path and version: a
  test of the cache must change the key's inputs, not only the program.
- Never make a proof pass by adding an `assume`-like escape, weakening a
  contract or marking a routine `unknown` to quiet a failure.

## Pascal pitfalls in `selfhost/`

- `{$R-}` inside a `{ }` comment ends the comment: word it differently.
- `file` is a keyword: not a parameter name.
- Stay inside `selfhost/DIALECT.md`; `utils/selfhost-lint.py` checks part of it.

## Git

- Stage explicit paths. Never `git commit -a` / `git add -A`: the working tree
  may hold someone else's uncommitted edits.
- Do not push, open or merge a PR without being asked. The remote is public.
- One change per branch and PR.
- A release or its rehearsal goes by [docs/releasing.md](docs/releasing.md): the
  summary for users, `docs/releases/<version>.md`, is written before the rehearsal.

## Where things are

| Path | Contents |
|---|---|
| `src/`, `include/` | C++ compiler: lexer, parser, sema, codegen, driver (`src/driver/`) |
| `selfhost/` | the self-hosted compiler (`p3.pas` is the entry point) |
| `runtime/`, `rtl/` | the C runtime and the Pascal unit library |
| `tests/` | lit tests; `tests/*/Inputs` are their fixtures |
| `docs/` | published docs: `build.md`, `compiler-params-and-directives.md`, `threat-model.md`, `verification.md`, ... |
| `utils/` | helper scripts (`random-programs.py` fuzzes both compilers) |

Read first: `README.md` (features), `docs/compiler-params-and-directives.md`,
`selfhost/README.md` and `selfhost/DIALECT.md`, for anything about `--safe`
or caches `docs/threat-model.md`, and for contracts or proofs
`docs/contracts.md`, `docs/verification.md` and `docs/verification-semantics.md`.
