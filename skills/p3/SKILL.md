---
name: p3
description: Write and fix programs in p3, a modern Pascal (ISO 7185, Turbo/Free Pascal, plus its own features). Use when the user asks for Pascal/Delphi/Free Pascal code that p3 will compile, or when a .pas file or p3.json is involved. p3 is not Delphi or FPC: read this before writing code from habit.
---

# Writing p3 programs

p3 compiles Pascal. Models default to Delphi/Free Pascal idioms; p3 has its
own, often safer, ones. Prefer them, and check the
[README](https://github.com/MrLuis/p3#readme) or
[the options and directives](https://github.com/MrLuis/p3/blob/main/docs/compiler-params-and-directives.md)
before assuming a feature exists or does not.

The links here go to p3's repository; in a checkout of it, read the files
there instead. They describe `main`, which can be ahead of the p3 that is
installed: see `p3 --version`, and compile a small program that uses a
feature before relying on it. The source of the unit library comes with the
compiler, in `../lib/pascal` from the directory of the `p3` executable (follow
the link if it is one).

## Compile

```sh
p3 hello.pas -o hello                 # ISO 7185
p3 --mode=tp hello.pas                # Turbo/Free Pascal extensions
p3 --mode=objfpc hello.pas            # plus classes, exceptions, p3's own features
p3 init                               # a project: p3.json, then plain `p3`
p3 test | p3 fmt | p3 verify          # unit tests, formatter, SMT proofs
```

p3's own features need `--mode=objfpc` (or `"mode": "objfpc"` in `p3.json`).
Read the compiler's error: its text is meant to be acted on.

## Use these, not the Delphi habit

```pascal
// the mode is a flag (--mode=objfpc) or "mode" in p3.json: `{$mode objfpc}` is ignored
// (`{$mode delphi}` in objfpc mode, or --mode=delphi: records with methods, `string` = AnsiString, no more)

var Total := 0;                          // inferred type; anywhere among statements
for var i := 1 to 10 do Total += i;      // loop variable declared in the loop

var Name := 'Ada';
WriteLn(`Hello ${Name}, total ${Total}`);  // template string (also multi-line); `${X:0:2}` formats a real

var (q, r) := DivMod(17, 5);             // tuples: function DivMod(...): (Quot: Integer, Rem: Integer)

var L := if Total > 0 then 'pos' else 'neg';   // conditional expression
var Code := case Method of 'GET': 200; else 405; end;  // case expression; string case works

OpenFile('a.txt', CreateNew := True);    // named arguments; defaults may be anywhere

type TIntFn = reference to function(x: Integer): Integer;
var Add5: TIntFn := function[k](x) => x + k;   // lambda; [k] copies k, so it needs a `reference to` type
```

Number literals: `$FF`, `%1010`, `&17`, and `1_000_000`.

### Ownership instead of try/finally

```pascal
var Log: TLogger owned;          // freed at scope end, also on exceptions
Backup := move Log;              // hand it over; Log is nil, use-after-move is an error
var T: TTemp autofree := TTemp.Create;   // freed when reassigned or at scope end; not tracked
defer Close(src);                // runs when the block ends, however it ends; last deferred runs first
```

- Prefer `owned` + `move` for an object one variable is responsible for.
  `autofree` is for an object private to a routine; do not also call
  `Free` on either (double free).
- `borrowed` / `scope` before a parameter's name: it is only used during the
  call and cannot be stored or returned.
- `record moveonly` for handles that must not be copied.
- A record with `Finalize`/`AddRef`/`Copy` management operators is released
  by the compiler; do not write the release by hand.

### Checks

```pascal
Assert(Count > 0, 'nothing to average');   // on with {$C+} / --fassertions
static assert(SizeOf(TRec) = 16);          // at compile time
procedure Withdraw(A: Integer); requires A > 0; ensures Balance = old(Balance) - A;
checked Total := A + B; end;               // overflow raises EIntOverflow
```

Contracts run with `--fcontracts`; `p3 verify` tries to prove them (below).

## Proving things: `p3 verify` (experimental)

`p3 verify file.pas` asks an SMT solver (z3 or cvc5, which the user installs;
`--solver=PATH` picks one) to prove, for every input and without running
the code, that a routine cannot overflow, divide by zero, leave a type's
range, index out of bounds or fail an `Assert`, and that its `ensures` hold
where its `requires` do.

```pascal
function Count(n: Integer): Integer;
  requires (n >= 0) and (n < 1000);
  ensures Result = n;
var i: Integer;
begin
  i := 0;
  while i < n do
  begin
    invariant (i >= 0) and (i <= n);   // holds on entry and after each pass
    decreases n - i;                   // why the loop ends
    Inc(i);
  end;
  Result := i;
end;
```

- Results: `proved` (given what is listed under `assumed`), `failed` (it
  shows values that break a check) and `unknown` (an unsupported construct,
  named, or the solver gave up: not a failure).
- A routine without `requires` is checked for every value of its
  parameters, so `n + 1` fails: write the `requires` callers can meet.
- A call is not followed: its `requires` must hold and its `ensures` are
  trusted, so contracts are only as good as their own proofs. Add `modifies`
  to say which globals a routine changes, and in a method which fields.
- Fix a `failed` by fixing the code or stating the true precondition. Do not
  delete the contract, weaken it until it is trivial, or pass `--checks-only`
  to hide a failing `ensures`.
- `--timeout=SECONDS`, `--json`, `--no-cache`; answers are cached, so a rerun
  of an unchanged routine is fast. The details are in
  [verification.md](https://github.com/MrLuis/p3/blob/main/docs/verification.md),
  and the Pascal rules it relies on in
  [verification-semantics.md](https://github.com/MrLuis/p3/blob/main/docs/verification-semantics.md).

## Units

These are all of them (and `p3gen`, for writing source generators). A unit's
source starts with what it does and how to use it: read it for the routines.

| For | `uses` |
|---|---|
| Free Pascal's names | `sysutils`, `strutils`, `math`, `classes`, `contnrs`, `inifiles` |
| data formats | `json`, `xml`, `toml`, `yaml`, `protobuf` (the wire format; `lib/pascal/tools/p3proto.pas` translates `.proto` files to units: README, "Protocol Buffers"), `google_protobuf_*_pb`, `google_rpc_status_pb` |
| collections, results, text | `sequences` (lazy), `slotmap`, `results` (`TResult`, `TOption`), `runes` (UTF-8), `uuid`, `arena` |
| hashes, base64, encryption | `hashes`, `crypto` |
| compression | `gzip` (gzip and DEFLATE, of strings) |
| network | `nethttp`, `netrouter`, `netws` (WebSockets), `nettls` (TLS 1.3), over `netasync` or `netloop`; `nethttp2` (HTTP/2 server and client, trailers, streaming both ways), `httpstream` (`THttpStream`, what its streams are); `netgrpc` (gRPC server and client; `p3proto` writes the classes of a service), `grpchealth` (its health service) |
| databases | `sqlite3`, `libpq` (PostgreSQL), `odbc` |
| async, tests, timing | `threading`, `testing`, `benchmarking` |
| other | `cpu` (CPU features), `raylib` (graphics) |

```pascal
uses json;
var Doc: TJsonDocument owned := JsonParse('[{"name": "Ada", "age": 36}]');
for var P in JsonItems(Doc.Root) do
  WriteLn(P['name'].AsString, ' ', P['age'].AsInt64);
```

## `--safe` levels

| Flag | Meaning |
|---|---|
| `--safe=standard` (default) | plain Pascal rules |
| `--safe=checked` | warns (`--Wunsafe`) for each escape hatch outside an `unsafe` region; adds no run-time check |
| `--safe=verified` | also rejects, at compile time, untyped `@x`, borrowed values escaping, stale spans, pointers outliving an `Arena` |

Escape hatches (`@`, `GetMem`, pointer arithmetic, `external`) go in an
`unsafe` region. Do not turn a check off (`{$R-}`, `{$Q-}`, `--safe=standard`)
to make a program compile or run: fix the program. If one really must be off,
keep it as narrow as possible and say why in a comment.
`p3 --report-unsafe` lists what a build relied on.

`asm ... end ['EAX', ...]` is x86-64's, in AT&T syntax or, after
`{$asmmode intel}`, Intel's (32-bit x86's with `--target=i686-w64-mingw32`), or ARM64's when that is
the target, in `tp` and
`objfpc` ([README, "Inline assembly"](https://github.com/MrLuis/p3#inline-assembly-asm)).
List every register the block changes, and put it between `{$ifdef CPUX86_64}`
and `{$endif}` with Pascal in the `{$else}`. In a routine whose body is asm
(`assembler`, `nostackframe`) parameters are where C's calling convention has
them, which differs on Windows: use their names, not registers.

## Do not

- Do not write Delphi-only syntax (inline `var` with generics from Delphi's
  RTL, `TArray.Sort` and other `TArray` helpers, `TList<T>` without
  `specialize`, `for ... in` over RTL types you have not checked) without
  confirming p3 accepts it. Compile and see. (`TArray<T>` as a type and
  `System.SysUtils` for a unit p3 has are accepted, and so are units of your
  own with dots in their names: `unit Acme.Net;` in `acme.net.pas`.)
- Do not `try ... finally Free; end` where `owned`/`autofree`/`defer` fits.
- Do not use a unit of the Delphi/FPC RTL that is not in the list above:
  `fpjson`, `jsonparser`, `DOM`, `XMLRead`, `fphttpclient`, `DateUtils`,
  `RegExpr`, `Variants` and `Generics.Collections` do not exist here.
- Do not write to `StdErr` or `ErrOutput`: p3 does not have them yet. Print the
  error with `WriteLn` and end with `Halt(1)`.
- Do not get a program to pass by weakening a test, deleting an assert or
  contract, or loosening a check.

## Workflow

1. Write the code, compile it with the mode above, run it.
2. If the compiler rejects something, read the message and fix the cause.
3. Add a test (`p3 test`, `unit` / `[Test]` per
   [README, "Unit tests"](https://github.com/MrLuis/p3#unit-tests-p3-test)) for
   what you wrote and run it.
