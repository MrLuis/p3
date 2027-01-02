<p align="center">
  <a href="https://p3-compiler.org"><img src="docs/images/coqui.webp" alt="El Coquí, the p3 mascot" width="220" height="220"></a>
</p>

# p3 — a modern implementation of a Pascal compiler

**Website: [p3-compiler.org](https://p3-compiler.org)**

Why another pascal compiler? Well it I had some extra tokens to spare... actually the 
story is a bit larger than that, but boring neverthe less. Antway, I'm not thinking about
replace Delphi, nor Free Pascal. I was more looking towards server side coding, with
a bit more modern features that current compilers might not care to implement. You will 
be able to see ownership management (basic implementation of rust owner/borrow), SIMD
as a first class feature, better Lamda implementations, and so on... We are even moving
towards to memory safe implementations (althou there is a lot of work there). We would like 
to also support more platform, right now is Linux, MacOS, and Win64... LLVM does provide
more way to extent to other platform, however more work need to be done in that direction.

`p3` compiles Pascal to native executables through LLVM. It starts from
ISO 7185 and adds Turbo/Free Pascal extensions (units, strings, classes,
exceptions, ...) plus a few features of its own (null-safe references,
owned variables, template strings, iterators with `yield`, lazy sequences).

For quality control (and a bit of self insecurity), there are two compilers, kept in parity:

- **C++ `p3`** (`src/`, `include/`): the original compiler, built with CMake.
- **Self-hosted `p3`** (`selfhost/`): the same compiler written in Pascal,
  which can compile itself.

## Building and installing

- **From source:** CMake and LLVM 23; [docs/build.md](docs/build.md) has the
  requirements, the steps for Ubuntu, macOS and Windows, installing, and
  running the tests. In short:

  ```sh
  cmake -G Ninja -S . -B build
  ninja -C build
  ```

- **Homebrew** (macOS ARM64, Linux x86-64): `brew install mrluis/p3/p3`
  ([the tap](https://github.com/MrLuis/homebrew-p3)).
- **Release archives** for Linux x86-64 and ARM64 and macOS ARM64, with
  LLVM linked in: [Releases](https://github.com/MrLuis/p3/releases).
- **Windows** (x86-64, Windows 10 and later): it needs nothing else
  installed, because it links programs itself (lld, with the MinGW-w64
  libraries it carries). Any of:
  - **Scoop** ([the bucket](https://github.com/MrLuis/scoop-p3)):

    ```powershell
    scoop bucket add p3 https://github.com/MrLuis/scoop-p3
    scoop install p3/p3
    ```

  - **winget** (`MrLuis.p3`):

    ```powershell
    winget install MrLuis.p3
    ```

  - **The zip**: the release's `p3-<version>-windows-x86_64.zip`. Unzip it
    anywhere and run `bin\p3.exe` (or put that `bin` directory on `PATH`).

  A Windows program built by p3 contains the MinGW-w64 runtime and
  winpthreads: distribute it with their notices
  ([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md#programs-for-windows)).

Homebrew's p3 and the Linux and macOS archives need a C compiler on the
machine to link programs.

### p3 in Claude

[skills/p3](skills/p3/SKILL.md) is a skill that teaches Claude to write p3
instead of Delphi or Free Pascal from habit. You do not need a checkout of this
repository to use it.

- **Claude Code**, as a plugin. In a session:

  ```
  /plugin marketplace add MrLuis/p3
  /plugin install p3@p3
  ```

  Then restart Claude Code, or run `/reload-plugins`. To get later versions, turn
  on auto-update for `p3` under **Marketplaces** in `/plugin`, or run both of
  these in a shell and restart:

  ```sh
  claude plugin marketplace update p3     # what is there
  claude plugin update p3@p3              # and take it
  ```

- **Claude Code**, by hand: the skill is one file. This installs it for all your
  projects, and updates it when run again:

  ```sh
  mkdir -p ~/.claude/skills/p3
  curl -fsSL https://raw.githubusercontent.com/MrLuis/p3/main/skills/p3/SKILL.md -o ~/.claude/skills/p3/SKILL.md
  ```

  With `.claude/skills/p3` in place of `~/.claude/skills/p3` it is for one
  project; commit it, and everyone who works there has it.

- **The Claude app and claude.ai**: put `SKILL.md` in a folder named `p3`, zip the
  folder, and upload it in the Skills section of the settings.

## Usage

```sh
build/bin/p3 hello.pas -o hello          # ISO 7185
build/bin/p3 --mode=tp hello.pas         # Turbo/Free Pascal extensions
build/bin/p3 --mode=objfpc hello.pas     # plus classes, exceptions, ...
```

See
[docs/compiler-params-and-directives.md](docs/compiler-params-and-directives.md)
for the full list of modes, options and directives.

## Features

Beyond ISO 7185 and the Turbo/Free Pascal extensions, p3 has features of its
own. They need `--mode=objfpc` unless noted; each works in both compilers
(most come from the "Modernizing Pascal" proposals). The details and
examples are in the reference.

### Formal verification: `p3 verify`

`p3 verify` (experimental) proves that a routine cannot fail a check, for
**every** input, without running it. You say what callers must pass
(`requires`) and what they get back (`ensures`); it checks that, and also
integer overflow, division by zero, ranges and `Assert`:

```pascal
unit middle;
interface
function Mid(Lo, Hi: Integer): Integer;
implementation

function Mid(Lo, Hi: Integer): Integer;
  requires (0 <= Lo) and (Lo <= Hi);
  ensures (Lo <= Result) and (Result <= Hi);
begin
  Result := (Lo + Hi) div 2;
end;
end.
```

```
$ p3 verify middle.pas
middle.pas:10:17: failed   Mid: overflow in '+'
    when Lo = 1073741824, Hi = 1073741824
assumed: parameters and globals start with values of their types
p3 verify: 0 proved, 1 failed, 0 unknown
```

With `Result := Lo + (Hi - Lo) div 2` it is proved:

```
$ p3 verify middle.pas
middle.pas:3: proved   Mid (5 checks)
assumed: parameters and globals start with values of their types
p3 verify: 1 proved, 0 failed, 0 unknown
```

A routine that uses something it does not support yet is reported as
`unknown`, never skipped silently. It needs an SMT solver, z3 or cvc5, which
you install yourself. See [docs/verification.md](docs/verification.md), and
[Contracts](#contracts) for checking the same clauses while the program runs.

### Testing: `p3 test`

`p3 test` runs unit tests, with nothing to install or set up. A test is a
procedure marked `[Test]` in the interface of a unit, and the `testing` unit
has the checks. These are for the first `Mid` above:

```pascal
unit middletests;
interface
uses testing, middle;
procedure FindsTheMiddle;
procedure StaysInRange;
implementation

[Test]
procedure FindsTheMiddle;
begin
  CheckEquals(15, Mid(10, 20));
end;

[Test]
procedure StaysInRange;
begin
  CheckEquals(MaxInt - 1, Mid(MaxInt - 2, MaxInt));
end;
end.
```

```
$ p3 test middletests.pas
ok    middletests.FindsTheMiddle
FAIL  middletests.StaysInRange: Arithmetic overflow
p3 test: 1 passed, 1 failed
```

`--coverage` shows the lines no test ran, `--leaks` fails a test that leaves
memory allocated, and `--filter`, `--list` and `--json` are there for picking
tests and for tools. All of it is in
[Unit tests: `p3 test`](#unit-tests-p3-test).

### Benchmarks: `p3 bench`, and profiling: `p3 profile`

`p3 bench` times the procedures marked `[Bench]`, and counts what they
allocate. It decides how often to call them, and `Keep` stops the optimizer
from removing work whose result nobody uses:

```pascal
unit joinbench;
{$H+}
interface
uses benchmarking;
procedure Append;
procedure Fill;
implementation

[Bench]
procedure Append;
begin
  var S := '';
  for var I := 1 to 1000 do
    S := S + 'x';
  Keep(S);
end;

[Bench]
procedure Fill;
begin
  var S: string;
  SetLength(S, 1000);
  for var I := 1 to 1000 do
    S[I] := 'x';
  Keep(S);
end;
end.
```

```
$ p3 bench joinbench.pas
bench               time/op     spread  allocs/op       B/op
joinbench.Append    2.39 us    +/-1.8%          8       4025
joinbench.Fill      1.04 us    +/-2.1%          1       1025
```

To see whether a change helped, run it with `--save=before.json`, make the
change, and run it with `--compare=before.json`: it tells a real difference
from noise. See [Benchmarks: `p3 bench`](#benchmarks-p3-bench).

`p3 profile` shows where the time goes. It builds the program for profiling
and runs it under [samply](https://github.com/mstange/samply), or `perf` on
Linux, which you install yourself:

```sh
p3 profile app.pas -- 8080                  # after "--", the program's arguments
p3 profile --bench=Append joinbench.pas     # one benchmark
```

See [docs/profiling.md](docs/profiling.md).

### Variables among the statements

`var x := e;` anywhere in a block, and `for var i := 1 to n do`:

```pascal
var Total := 0;
for var i := 1 to 10 do
begin
  var Sq := i * i;
  Total := Total + Sq;
end;
```

### Number literals

`$FF` (hex), `%1010` (binary) and `&17` (octal), and a `_` between two digits
as a separator, in any of them and in reals (`--mode=tp` and `objfpc`; ISO
Pascal has neither):

```pascal
const
  Million = 1_000_000;
  Mask    = %1111_0000;
  Magic   = $DEAD_BEEF;
  Avogadro = 6.022_140e23;
```

### Enumeration values with a number

`(A = 5, B, C = $10)`, as in Free Pascal and Delphi (`--mode=tp` and
`objfpc`; `:=` works too):

```pascal
type
  TStatus = (stNone = -1, stReady = 10, stBusy, stDone = 100);
```

A value without a number has the next one (`stBusy` is 11). A number is any
integer constant that fits in 32 bits, and can use the values before it
(`B = Ord(A) * 2`). Numbers can be in any order and repeat; `Write` then
writes the first name with that number. `Low` and `High` are the values with
the least and the greatest number.

Numbers can leave gaps. An array over such a type has an element for each
number from `Low` to `High`, and `for S := Low(TStatus) to High(TStatus)`
goes through the gaps too, so `Succ`, `Pred` and `for S in TStatus` are
errors when there are any. Writing a variable whose number is no value's is a
runtime error. A set needs numbers in 0..255. The JSON, XML, TOML and YAML
generators do not take an enumeration where two values share a number (a
duplicate `case` label in the generated code).

### Type inference

`var x := e`, `const x := e`, generic calls, array literals and lambda
parameter types are worked out by the compiler:

```pascal
generic function Largest<T>(a, b: T): T;
begin
  Result := if a > b then a else b;
end;

var N := Largest(3, 7);   // Integer
const Tag := 'p3';        // string
var Nums := [1, 2, 3];    // array of Integer
```

### Owned variables and `move`

`x: TFoo owned` frees its object when the scope ends (also on exceptions);
`move x` hands it to someone else, checked at compile time:

```pascal
procedure UseLog(const Path: string);
var
  Log: TLogger owned;
  Backup: TLogger owned;
begin
  Log := TLogger.Create(Path);
  Backup := move Log;  // Log is now nil; ownership moves to Backup
end;                   // Backup is freed here (even on exception)
```

#### Owned fields

A field of a class can own its object too: `F: TFoo owned`. The object is
freed when the class's own object is freed, after its destructor has run
(none needs to be written), the last declared field first, a derived
class's fields before its parent's:

```pascal
type
  TDocument = class
    Header: THeader owned;   // freed with the TDocument
    Body: TBody owned;
    Parent: TFolder;         // a plain reference: not owned
    constructor Create;
  end;

constructor TDocument.Create;
begin
  Header := THeader.Create;
  Body := TBody.Create;      // if this raised, Header would be freed
end;
```

- Fields start nil, so a constructor that raises frees what it had made.
- Assigning to the field frees the object it had (`Header := nil` frees it
  now); `Free` and `Destroy` on an owned field are errors, as for an owned
  variable.
- `move Header` (or `move Doc.Header`) gives the object up and leaves nil;
  an owned field's object can be kept by another owner only with `move`.
  Reading the field as a plain reference, passing it on or calling its
  methods is fine; those references are not tracked, so one kept past the
  owner's life dangles.
- A destructor that raises does not stop the other fields being freed; its
  exception is raised once the object is freed.
- A static array field owns each element: `Items: array[1..3] of TFoo
  owned` frees the elements that are not nil, the last first, and a
  two-dimensional one too. Elements are assigned and moved one at a time
  (`Items[2] := TFoo.Create`, `move Items[2]`); the array is not assigned or
  copied as a whole, and `Free` on an element is an error.
- A dynamic array field owns its elements too: `Items: array of TFoo
  owned`. `SetLength(Items, n)` frees the elements that go (the last
  first), when the object is freed all of them are freed and then the array
  is let go; elements are assigned and moved one at a time as above. The
  array is not assigned or copied as a whole (`SetLength(Items, 0)` empties
  it), and only one dimension can be owned. Code that took the array as an
  argument (an open array, a `const` parameter) only borrows it: its
  elements are freed with the owner, and become nil, even if the borrower
  still has the array.
- Records can have owned fields too (`A: TFoo owned`, also arrays of them).
  The objects are freed when the record's life ends: a local record when its
  routine ends (its owned fields last declared first), a global one at exit,
  a record in a class or in an array when that is freed. Because that would
  free an object twice if the record were copied, a record with owned fields
  (or one that holds such a record) is not copied: it cannot be assigned,
  passed by value, returned, or the element of a dynamic array; pass it as
  `var` or `const`, and assign or `move` its fields one at a time. Owned
  fields are not allowed in the variant part of a record, or on class vars.

### `autofree`

`x: TFoo autofree` (objfpc; a routine's variable, also one declared among the
statements: `var x: TFoo autofree := TFoo.Create;`) frees its object as an
`owned` variable does: when it is given another object or `nil`, and when its
routine or block ends, however it ends. What it leaves out is the checking:
no `move`, no use-after-move errors, no escape analysis. The object can be
stored in other variables, fields and lists, passed on, returned and
passed by `var`; none of that is tracked, so one kept past the variable's
life dangles and one freed by hand is freed twice. Use it where the
object is private to the routine and `owned`'s rules only get in the way;
use `owned` when you want the compiler to prove the rest.

```pascal
procedure Report(const Path: string);
var
  Log: TLogger autofree;       // freed when Report ends
begin
  Log := TLogger.Create(Path);
  Fill(Log);                   // no 'move', no borrow rules
  Log := TLogger.Create(Path); // the first logger is freed here
end;
```

`Free` and `Destroy` on it are still errors (the object would be freed
twice): assign `nil` to free it now. It is for variables of a class type
only, not for fields (a field that owns its object is `owned`) or globals,
and it takes no `absolute` or initializer in a `var` section.

### `defer`

`defer S` (objfpc; `defer` is not a reserved word) runs the statement `S`
when the statement sequence it is in ends, however it ends: the last
statement, `exit`, `break`, `continue`, or an exception. Pair a resource with
its release where it is acquired; with several, the last runs first:

```pascal
procedure Copy(const From, To_: string);
begin
  var src := OpenRead(From);
  defer Close(src);                 // runs second
  var dst := OpenWrite(To_);
  defer begin Flush(dst); Close(dst); end;   // runs first
  if not Transfer(src, dst) then
    exit;                           // both deferred statements still run
end;
```

`defer S; rest` is `try rest finally S end`: the sequence is a `begin..end`
(a routine's body, a loop's body, the main block), so in a loop the deferred
statement runs at the end of each iteration, not once at the routine's
end. It runs after the statements that follow it and before any `owned`
variable (or other variable that is released at the scope's end) declared
before it is freed, so it can still use them; one declared after it is
already gone. It can only name what is declared before it. It is an error
as the only statement after `then`, `do` or a case label (nothing follows
it there: use `begin defer ...; ... end`).

### Template strings

`` `Hello ${Name}, ${Total:0:2}` `` (available in `--mode=tp` and `objfpc`)
spans lines and takes values; `` r`...` `` is raw, and routines can tag a
template:

```pascal
var Name := 'Ada';
var Total := 12.5;
WriteLn(`Hello ${Name}, total: ${Total:0:2}`);

var Query := `
  SELECT id, name
  FROM users
  WHERE name = :name
`;
```

### Tuples and destructuring

Several values as one, returned from a routine and unpacked on assignment:

```pascal
function DivMod(a, b: Integer): (Quot: Integer, Rem: Integer);
begin
  Result := (a div b, a mod b);
end;

var (q, r) := DivMod(17, 5);  // q = 3, r = 2
```

### Readonly records and `with` copies

A `readonly` record's fields are set only when it is made (in an initializer,
in a constructor of an advanced record, or by `with`); anywhere else assigning
to one, passing it as a `var` argument or using `Inc` on it is an error. A
`with` expression gives a copy with some fields changed, so the way to
"change" one is to assign the copy (`--mode=tp` and `--mode=objfpc`):

```pascal
type
  TPoint = record readonly
    X, Y: Integer;
  end;

const
  Origin: TPoint = (X: 0; Y: 0);

var
  p, q: TPoint;

p := Origin with (X: 3);              // (3, 0)
q := p with (Y: 4);                   // (3, 4); p is unchanged
p := p with (X: p.Y; Y: p.X);         // the values see the old p: (0, 3)
p := p with (X: 1) with (Y: 2);       // chained
Writeln((q with (X: 9)).X);           // parenthesize to select from a copy
// p.X := 1;                          // error: cannot modify field 'X' of
//                                    // readonly record 'TPoint'
```

`with` works on any record (not tuples), sets each field as an assignment
would (the same conversions and range checks), and strings and other managed
fields are counted as usual. A field named `readonly` is still a field.

### `moveonly` records

A value that owns something outside the program, such as an OS handle, should
not be copied: both copies would close it. `record moveonly` makes a record
move-only, with no heap allocation (`--mode=objfpc`, with advanced records):

```pascal
type
  THandle = record moveonly
    Fd: Integer;
    class operator Finalize(var H: THandle);
  end;

class operator THandle.Finalize(var H: THandle);
begin
  if H.Fd <> 0 then
    FileClose(H.Fd);
end;

var
  A, B: THandle;

A := Open('data.txt');   // a call makes a new value
B := A;                  // error: 'THandle' is a 'moveonly' type, so its
                         // values cannot be copied; use 'move' to take it
B := move A;             // B has it now, and A is left zeroed
Take(move B);            // passed by value: the callee closes it
```

A value in a variable, field or array element is moved with `move`, which
leaves the place zeroed; a value made by a call, or by `move`, is assigned and
passed by value without it. `const` and `var` parameters borrow, so `Peek(A)`
needs no `move`. `Finalize` runs once for each handle: when its variable goes
out of scope (also on an exception), and when an assignment overwrites it, so
it should do nothing for a zeroed value, as above. A record that holds a
`moveonly` field is not copied either, and `moveonly` records cannot be the
elements of a dynamic array. A field named `moveonly` is still a field.

### Named arguments and defaults anywhere

Pass arguments by name (`Name := value`) and skip parameters that have default
values anywhere in the parameter list:

```pascal
procedure OpenFile(const Path: string; Mode: Integer = 0; CreateNew: Boolean = False);
begin
  ...
end;

OpenFile('data.txt', CreateNew := True);
OpenFile('data.txt', Mode := 2);
```

### Lambdas and closures

`function(x) => x * 2`, block bodies, capture by copy (`function[k](x) => ...`),
and `reference to` closures that outlive their routine:

```pascal
type
  TIntFn = reference to function(x: Integer): Integer;

function MakeAdder(k: Integer): TIntFn;
begin
  Result := function[k](x) => x + k;  // captures k by copy; outlives MakeAdder
end;

var Add5 := MakeAdder(5);
WriteLn(Add5(10));  // 15
```

### `borrowed` and `scope` parameters

`borrowed` and `scope` (objfpc; not reserved words) go before a parameter's
name. A `borrowed` parameter of a class, interface, pointer, span, dynamic
array or closure type is only used during the call: it cannot be stored in a
global, a field or a variable of an outer routine, returned (`Result := P`,
`Exit(P)`, `yield`), or used by a closure, which would keep it. This closes
the gap an `owned` object leaves open, where a plain reference could be kept
after the owner frees the object. Copying it to a local variable is fine.

`const scope F: TCallback` (a `const` parameter of a `reference to` type)
says the callback does not outlive the call. A lambda passed for it is not a
closure: what it uses stays in the caller's frame on the stack, with no heap
allocation. The callback can be called, or
passed on to another `scope` parameter, and nothing else: it is not
copied, stored, returned or captured. A closure value (made elsewhere, with
a heap frame) is accepted too.

```pascal
type
  TBody = reference to procedure(i: Integer);

procedure Each(Count: Integer; const scope Body: TBody);
var
  I: Integer;
begin
  for I := 1 to Count do
    Body(I);
end;

var Total := 0;
Each(10, procedure(i) => Inc(Total, i));   // no heap frame for Total

procedure Show(borrowed B: TBox);
begin
  Global := B;     // error: a borrowed parameter cannot be stored
end;
```

A local variable that is given a borrowed value (directly, through another
local, a typecast, `as`, `??` or an `if`/`case` expression) holds it, and is
held to the same rules, wherever in the routine it is given it:

```pascal
procedure Show(borrowed B: TBox);
var
  Local: TBox;
begin
  Local := B;       // fine
  Global := Local;  // error: 'Local' holds borrowed parameter 'B'
end;
```

A forward or interface declaration and its implementation must agree on the
modifiers (an implementation that omits the parameter list is fine). An
override, or a method that implements an interface method, keeps them, and may
add them. So does a routine, method or procedural value given to a procedural
type: one declared without `borrowed` cannot be used where the type has it. A
lambda takes the modifiers of the type it is written for.

Under `--safe=verified`, a borrowed value (or a local holding one) can only be
passed to a `borrowed` parameter, outside `unsafe`: any other routine might
keep it. A borrowed value put in an array literal, a tuple or a `with` copy
is followed like the value itself. Not followed, in any mode: what a method
does with the object it is called on (`B.Register`).

### Conditional expressions

`if c then a else b` as an expression:

```pascal
var LabelText := if Count = 1 then 'one item' else `${Count} items`;
```

### String `case` and `case` expressions

`case` also takes a string selector (constant string labels, tested in
order), and in objfpc it is an expression: the value of the arm chosen, with
an `else` part unless the labels cover every value of an enumeration or
boolean selector.

```pascal
case LowerCase(Cmd) of
  'get', 'head': Fetch;
  'post': Send;
else
  WriteLn('unknown command');
end;

var Code := case Method of
  'GET':  200;
  'POST': 201;
else
  405;
end;
```

### `TArray<T>`

`TArray<Integer>` is the type `array of Integer`, in every place a type name may
stand (Free Pascal's `specialize TArray<Integer>` too): variables, fields,
parameters and results of it are compatible with any other array of integers,
and `TArray<TArray<Char>>` nests. A generic of that name that the program or a
unit it uses declares goes first. It is a type only: `TArray<Integer>.Create(1, 2)`
is not accepted (write `[1, 2]`), nor are Delphi's `TArray.Sort` and the like.

### Delphi's operator names

A record's operator may have its Delphi name in place of the symbol: `class
operator Add(const A, B: TVec): TVec` is `class operator +`. They are
`Implicit` (`:=`), `Explicit`, `Add`, `Subtract`, `Multiply`, `Divide` (`/`),
`IntDivide` (`div`), `Modulus`, `Negative` and `Positive` (one operand),
`Equal`, `NotEqual`, `LessThan`, `GreaterThan`, `LessThanOrEqual`,
`GreaterThanOrEqual`, `LogicalNot`, `LogicalAnd` or `BitwiseAnd` (both are
`and`; likewise `Or` and `Xor`), `LeftShift` and `RightShift`.

### Management operators: `Finalize`, `AddRef`, `Copy`

A record can say what happens when one of its values dies (objfpc,
`{$modeswitch advancedrecords}`, spelled as in Delphi and Free Pascal;
`{$mode delphi}` and `--mode=delphi` turn it on too):

```pascal
type
  TFile = record
    Handle: longint;
    class operator Finalize(var F: TFile);
  end;

class operator TFile.Finalize(var F: TFile);
begin
  if F.Handle <> 0 then
    writeln('closing ', F.Handle);
end;

function Open(H: longint): TFile;
begin
  Result.Handle := H;
end;

procedure Work;
begin
  var F := Open(3);
  writeln('working');
end;               { closing 3, also when an exception leaves Work }
```

It runs, before the record's fields are released, for local variables, value
parameters, global variables of a `var` section (when the program ends, also
by `Halt`), class fields, `dispose`, dynamic-array elements that are
dropped, `out` arguments before the call, and function results that nothing
takes.

A `var` (or `const`) declared among the statements **ends with its block**,
and a `for var x in`'s `x` with its loop, however it is left: at its `end`,
by `continue`, `break` or `exit`, or by an exception. So this finalizes each
file before the next is opened, and none if the loop does not run:

```pascal
for I := 1 to ParamCount do
begin
  var F := Open(I);
  writeln(ParamStr(I));
end;               { F is finalized here, on each pass }
```

The same holds for an array or record holding such records. It includes the
variables of the main program's blocks, which, like a routine's locals, are
not finalized when `Halt` ends the program. A variable that a closure may
use after the block lives as long as before: to the end of the closure's
use for a routine's, to the end of the program for the main block's.

- A record starts zeroed and there is no `Initialize` operator, so
  `Finalize` must accept a zeroed value.
- A function result, or a constructed record, **moves** into the variable
  it is assigned to: it is finalized once.
- With only `Finalize`, assigning over a value does **not** finalize it, as
  in Free Pascal, and every other copy (`B := A`, a value parameter) is
  finalized too. Such a record should not be copied: pass it as `const` or
  `var`, or give it the operators below.
- Records with management operators cannot be in a variant part or in a
  file.

#### Copies: `AddRef` and `Copy`

```pascal
class operator AddRef(var R: T);                  { R is a new copy }
class operator Copy(constref Src: T; var Dst: T); { does Dst := Src }
```

`AddRef` runs on each copy the compiler makes of a value (an assignment, a
value parameter, a duplicated dynamic array, an `await` result, ...), after
the copy's bytes and managed fields are in place. With `AddRef` and
`Finalize` a record is reference counted: each value created or `AddRef`ed is
finalized once. So an assignment also finalizes the value it overwrites,
after counting the new one (`A := A` is safe). **This differs from Free
Pascal**, which calls neither on an assignment.

```pascal
type
  TShared = record
    Slot: integer;                { 0: none }
    class operator AddRef(var R: TShared);
    class operator Finalize(var R: TShared);
  end;

var Users: array[1..9] of integer;

class operator TShared.AddRef(var R: TShared);
begin
  if R.Slot <> 0 then inc(Users[R.Slot]);
end;

class operator TShared.Finalize(var R: TShared);
begin
  if R.Slot = 0 then exit;
  dec(Users[R.Slot]);
  if Users[R.Slot] = 0 then writeln('released ', R.Slot);
end;
```

A record with `Copy` is assigned by calling it, and nothing else, as in Free
Pascal: `Copy` must copy every field (managed ones too), let go of what `Dst`
held, and allow `Src` and `Dst` to be the same variable. A function result
assigned to such a record is copied, then finalized. The other copies do not
call `Copy`, so a record that counts references needs `AddRef` as well.

A record, tuple or static array holding these is copied field by field and
element by element, each by its own rule. A record that has `AddRef` and no
`Copy` of its own is copied as a whole: the `Copy` of a record inside it is
not called. Assigning a dynamic array copies no elements.

### Generics

Types, routines, methods, type helpers, inheritance, and inference through
specializations:

```pascal
generic function SwapAndFirst<T>(var a, b: T): T;
begin
  var tmp := a;
  a := b;
  b := tmp;
  Result := a;
end;

var X := 1;
var Y := 2;
WriteLn(SwapAndFirst(X, Y));  // inferred <Integer>, or: specialize SwapAndFirst<Integer>(X, Y)
```

A constraint says what a type argument must be: `class`, `record`,
`constructor` (a class with a constructor without parameters), a class it is or
descends from, or an interface it implements. It is checked where the generic is
specialized. Write it with the type parameters, as in Free Pascal and Delphi, or
in a `where` clause; `,` adds a constraint and `;` starts the next parameter:

```pascal
type
  generic TObjectList<T: class> = class ... end;
  generic TMap<K; V: class, constructor> = class ... end;   // K can be anything
  generic TPair<A, B: record> = record ... end;             // both are records
  generic TBag<T> where T: class = class ... end;           // the same as <T: class>

generic function Largest<T: IComparable>(const a, b: T): T;
```

`record` accepts records only, not simple types such as `Integer` (as Free
Pascal does outside its Delphi mode).

### Assertions

`Assert(Condition)` and `Assert(Condition, Message)`, as in Free Pascal: off by
default, on with `{$C+}` (`{$ASSERTIONS ON}`), `--fassertions` or
`"checks": {"assertions": true}` in p3.json. Off, the condition is not
evaluated. A false one raises `EAssertionFailed` in `objfpc` mode and stops the
program in `tp`, with `Message (file.pas, line 12)`. The message is evaluated
only then. More samples are in [docs/assertions.md](docs/assertions.md).

```pascal
{$C+}
Assert(Count > 0, 'nothing to average');
```

### Contracts

`requires` and `ensures` after a routine's heading, with `Result` and `old(x)`,
checked at run time with `{$contracts on}` or `--fcontracts`. See
[docs/contracts.md](docs/contracts.md).

```pascal
procedure Withdraw(Amount: Integer);
  requires (Amount > 0) and (Amount <= Balance);
  ensures Balance = old(Balance) - Amount;
```

Loops take `invariant` and `decreases` clauses at the start of their body, and a
recursive routine a `decreases` after its heading.

`p3 verify` (experimental) proves with an SMT solver that routines cannot fail
a check and that their `ensures` hold, and a build can leave the proved checks
out (`-felide-proved-checks`): see
[docs/verification.md](docs/verification.md).

### Checked arithmetic

`checked ... end` and `unchecked ... end` blocks (overflow raises
`EIntOverflow`; unchecked wraps), plus `checked(e)` / `unchecked(e)`
expressions and checked conversions:

```pascal
{$Q-}
checked
  Total := A + B;                // raises EIntOverflow on overflow regardless of {$Q-}
end;

var Wrapped := unchecked(A + B); // wraps in two's complement
```

### async/await and structured concurrency

Real threads, `scope` / `spawn`, cancellation tokens and channels:

```pascal
uses threading;

type
  TJobs = specialize TChannel<Integer>;

function Pipeline(Token: TCancelToken): async Integer;
begin
  var Jobs := TJobs.Create(4);
  var Sum := 0;
  scope Token
    spawn begin
      for var i := 1 to 10 do await Jobs.Send(i);
      Jobs.Close;
    end;
    spawn begin
      for await var j in Jobs do Sum := Sum + j;
    end;
  end;
  Result := Sum;
  Jobs.Free;
end;
```

#### Cancelling

A task is cancelled with its scope: when the scope's token is (`Cancel`, or the time
of `WithTimeout`), or when another task of the scope fails. What it waits for then
raises `EOperationCancelled`, and its `finally` parts run.

An `await` of an async routine that you call waits until the routine has left, since it
was cancelled too. What it uses can be freed after that, and a result it still gives
is not lost:

```pascal
scope TCancelToken.Create.WithTimeout(500)
  var Job := TJob.Create;
  try
    Result := await Process(Job);    // at 500 ms: waits until Process has left,
  finally                            // then raises
    Job.Free;
  end;
end;
```

`await WhenAll(Tasks)` does the same for its tasks. A routine that goes on for long after
it was cancelled holds up its caller for as long.

Two waits end at once, and leave their tasks running: that for a task of the pool
(`await Pool.Run(...)`, which may be in a call that blocks) and `await WhenAny(Tasks)`. Do
not free what those tasks use before they have ended. Or start them with `spawn` in a
`scope`, whose `end` always waits for them.

#### Async iterators, virtual async, completions

`async iterator T` is an iterator whose body may `await` and `Sleep`; read it
with `for await`. Breaking out of the loop stops the generator (its `finally`
parts run), and cancelling the consumer's scope ends a wait inside the body.

```pascal
function Lines(Count: Integer): async iterator string;
begin
  for var i := 1 to Count do
  begin
    Sleep(10);                       // may wait
    yield 'line ' + IntToStr(i);
  end;
end;

for await var Line in Lines(3) do
  WriteLn(Line);
```

Async methods of classes may be `virtual`, `abstract` and `override`, and an
interface's methods may be `async`; the call picks the object's own method:

```pascal
TShape = class
  function Area: async Integer; virtual; abstract;
end;
```

`TCompletion<T>` (unit `threading`) wraps a callback or an event loop into a
task: start the operation with a callback that calls `SetResult(value)`
(`SetError(message)` or `Cancel` otherwise), and `await C.Task` where the value
is needed. Any number of tasks may wait; the second completion is refused
(`TrySetResult` returns False).

#### `threadvar`

A `threadvar` section of a program or unit declares variables of which each thread
has its own, as in Free Pascal and Delphi:

```pascal
threadvar
  Depth: Integer;
  LastError: string;
```

They are zero (empty, `nil`) when a thread starts and cannot be initialized. Nothing
runs for them when a thread ends: give a string or a dynamic array back by
assigning `''` or `nil`. Files and records with management operators or owned
fields are refused. Tasks that share a thread of the pool share its variables too.

### Compile-time data-race checks

`shared` / `isolated` qualifiers, opt-in with `{$modeswitch racechecks}`:

```pascal
{$modeswitch racechecks}
uses threading;

type
  TCounter = specialize TAtomic<Integer>;
  TBytes = array of Byte;

function RunWork: async Integer;
var
  Hits: shared TCounter;
  Buf: isolated TBytes;
begin
  Hits := TCounter.Create(0);
  scope
    for var i := 1 to 4 do
      spawn begin Hits.Increment; end;
  end;
  SetLength(Buf, 3);
  var Task := SumBytes(move Buf);  // ownership moves to Task; Buf is now empty
  Result := Hits.Load + await Task;
  Hits.Free;
end;
```

### Null-safe references & pointers

With `{$nullsafe on}` (classes/interfaces in `objfpc`), `T?`, `?.` and `??`,
plus `{$nilpointers on}` (typed/untyped pointers in `tp` and `objfpc`, scoped
with `{$push}`/`{$pop}`, supporting `^T?`, `P?`, and `??`), the compiler rejects
dereferences, indexing, arithmetic, and `dispose`/`freemem` uses that may be nil:

```pascal
{$nullsafe on}
{$nilpointers on}
type
  PInt = ^Integer;

function FirstOrZero(Node: TNode?; P: PInt?): Integer;
begin
  var Val := Node?.Value ?? 0;  // class null-safety (?., ??)
  if P <> nil then              // P narrowed to non-nil ^Integer
    Exit(Val + P^);
  Result := Val;
end;
```

### Typed addresses

With `{$T+}` or `{$typedaddress on}` (available in `tp` and `objfpc` modes, as
in Turbo/Free Pascal, and scoped with `{$push}`/`{$pop}`), `@x` yields
`^typeof(x)` rather than untyped `pointer` (untyped `var`/`const` parameters
remain `pointer`), rejecting incompatible pointer assignments at compile time:

```pascal
{$push}
{$T+}  // or {$typedaddress on}
var
  X: Integer;
  B: Byte;
  P: ^Integer;
begin
  P := @X;     // ok: @X has type ^Integer
  // P := @B;  // compile-time error: incompatible type '^Byte'
{$pop}
```

### Scoped pointer arithmetic policies

`{$pointermath unchecked|checked|off}` (saved/restored by `{$push}`/`{$pop}`):
`off` rejects `+`/`-`, indexing, and `Inc`/`Dec` on pointers at compile time
while keeping ordering comparisons; `checked` enforces live heap allocation
bounds at runtime across `p + n`, `p[i]`, `Inc`/`Dec`, and same-allocation
`p - q`:

```pascal
{$push}
{$pointermath checked}
GetMem(P, 4 * SizeOf(Integer));
Q := P + 2;    // ok (within live allocation)
// Q := P + 5; // runtime error: pointer arithmetic out of bounds
{$pointermath off}
// P := P + 1; // compile-time error under {$pointermath off}
{$pop}
```

### Allocation tracking

A checked pointer operation looks its block up in a record the runtime keeps
of allocations (`New`, `GetMem`, `ReallocMem`, constructors). Keeping it costs
time, about half of a program that creates many objects, so it is kept only
when asked for:

- **`auto`** (the default): when the program, or any unit it uses, has checked
  pointer arithmetic.
- **`on`**, **`off`**: always, never.

Set it with `--memtracking=auto|on|off`, or `"checks": {"memtracking": "off"}`
in `p3.json`. In the source, `{$memtracking on|off|default}` decides for the
allocations written there, where `default` is the command line's or
`p3.json`'s setting; `{$push}` and `{$pop}` save and restore it.

```pascal
{$memtracking off}
Node := TNode.Create;   // not recorded
{$memtracking default}
```

A checked operation on a block with no record is a runtime error, so `off`
cannot let an out-of-bounds access pass. `ReallocMem` keeps a block's record,
or its lack of one, wherever it is written.

### Heap statistics

`GetHeapStatus`, `GetFPCHeapStatus` and `MemSize` (and `AllocMem`) are in
`SysUtils`, with Free Pascal's records (`THeapStatus`, `TFPCHeapStatus`). They
count the blocks the program can free itself: `New`, `GetMem`, `ReallocMem` and
class instances, not strings, dynamic arrays or the runtime's own blocks. The
sizes are what the C library says each block holds, a little more than was
asked. Counting costs about 1.6 ns for each allocation or free, so it starts
off and reads 0; `{$heapstats on}`, anywhere in the program or in a unit it
uses, turns it on from the first block.

```pascal
{$heapstats on}
program Leaky;
uses SysUtils;
begin
  ...
  Writeln(GetFPCHeapStatus.CurrHeapUsed, ' bytes in use');
end.
```

`{$heapstats report}` counts too, and at the end of the program prints a line on
stderr for the blocks still there (the exit code does not change):

```
p3: memory leak: 3 blocks, 72 bytes not freed
```

Only what the counters count is reported, so an object a global still holds at
the end (an interface variable, as in Free Pascal) shows as not freed, and a
string or a dynamic array never does.

A block that the program leaves allocated on purpose (a singleton, what lives
until the process ends) can be marked, as in Delphi, so that the report does
not count or list it:

```pascal
RegisterExpectedMemoryLeak(Pointer(TheRegistry));   // an object, or a pointer
                                                    // from New or GetMem
```

The result is `True` if the block is marked: `False` for `nil`, without
`{$heapstats}`, and in debug mode for a pointer that is not a live block.
`UnregisterExpectedMemoryLeak` takes the mark off. The mark ends when the block
is freed and goes along when `ReallocMem` moves it. `GetHeapStatus` still counts
the block: only the report leaves it out.

`{$heapstats debug}` is Free Pascal's heaptrc and FastMM's full debug mode, with
the C library's allocator under it. It counts and reports, and checks every
block of `New`, `GetMem`, `ReallocMem` and class instances:

- a second `FreeMem`, `Dispose` or `Free` of a block is a runtime error that names
  the block (`'freemem' of a block that was already freed (block #7, 100 bytes)`);
- so is freeing a pointer that starts no block (inside one, the stack, a global,
  memory of the C library: not from `New` or `GetMem`);
- 16 guard bytes after each block are checked when it is freed
  (`block #7 (10 bytes) was written past its end`);
- a freed block is filled with a poison byte and kept for a while (4096 blocks or
  64 MB), and checked when it leaves: `block #7 was written to after it was freed`;
- a freed object keeps a VMT that says so for as long as its block is queued: a
  virtual call on it is a runtime error (`a virtual method was called on an object
  that was freed`), so is a second `Free` (`'Free' of an object that was already
  freed`), and `is` says no. Assigning, copying or releasing an interface of a
  freed object is an error too (`an interface of an object that was freed was
  used`). Calls that are not virtual, field reads and a method called through an
  interface that is not copied are not caught;
- `ScanMemoryPoolForCorruptions` (SysUtils, FastMM's name) checks every block
  now: the guard bytes after each live block and the poison of each freed one
  still in the queue. The first that was written past its end or into is a
  runtime error naming it, instead of when it is freed or leaves the queue;
  call it where the damage must have happened and bisect;
- the end-of-program report also lists the blocks still live, by number. Run
  the program with `P3_HEAP_SITES=1` in its environment and each one says where
  it was allocated: the routines up to `main`, each as `name+offset` and the
  offset in the program that `addr2line -e program -f -i` (macOS: `atos`)
  turns into source lines if it was compiled with `-g`. That costs about a
  microsecond a block, so it is not on by default. The routines are named
  from the executable's symbol table (Linux) or `dladdr` (macOS); on Windows
  only the offset is shown. Optimized, routines inlined into others show as
  the routine they were inlined into (`addr2line -i` still tells them apart).
  The errors of the debugger name the sites too: a double free says where the
  block was allocated, where it was freed first and where the second call is;
  a write past the end and a write into a freed block say where the block was
  allocated (and freed).

It is slow and uses memory (a table entry, 16 guard bytes and the queue for each
block), and `FreeMem` of memory that a C library allocated is an error in it: it
is for finding a bug, not for running.

### Unsafe regions

`unsafe ... end` blocks and `unsafe(expr)` (contextual in `tp` and `objfpc`
modes) locally relax pointer-safety rules (unchecked pointer arithmetic,
untyped `@`, and pointer nil checks) while leaving range/overflow and class
null-safety checks untouched. Passing `--Wunsafe` (implied by
`--safe=checked`, suppressible with `--Wno-unsafe`) warns on escape-hatch
constructs used outside `unsafe` regions:

```pascal
{$T+}{$pointermath off}{$nilpointers on}
unsafe
  P := P + 1;       // allowed locally inside unsafe ... end
  U := @X;
end;
var V := unsafe(Q)^; // expression form
```

### Returning spans

`TSpan<T>` and `TReadOnlySpan<T>` are views of memory held elsewhere:
`S[lo..hi]` of a string, an array or another span. A span is never a field,
a global or an array element, and a function can return one when the span
views what the caller keeps. The function needs something to view: a span
parameter, a `const` or `var` string, array or record parameter, or `Self`
(a method returns a slice of its object's data). The compiler follows what a
returned span views, and what a local variable holds:

```pascal
function Header(const Line: string): TReadOnlySpan<Char>;
begin
  Result := Line[1..Pos(':', Line) - 1];   // views the caller's string
end;

function Bad(const Line: string): TReadOnlySpan<Char>;
var
  Lower: string;
begin
  Lower := LowerCase(Line);
  Result := Lower[1..4];   // error: views 'Lower', a local variable that
end;                       // ends with the routine
```

It is an error for a returned span (or one stored in a `var` parameter) to
view a local variable, a parameter passed by value (declare it `const` to
view it), or a temporary value. A temporary can still be used within its
statement (`Write(Header(Trim(S))[0])`) but not kept in a variable: the
span would outlive the string it views. A function with several source
parameters is checked as if the span could view any of them, so a temporary
passed for any of them is an error when the result is kept.

A span copied from another span (`t := s`) views what `s` views, and a span
of the data of a local object that its routine frees (`o: TObj owned`)
views a local.

#### What a result views: `views`

A function with several parameters that a span can view is checked as if its
result could view any of them, so a temporary passed for any of them cannot
be kept. A `views` directive after the heading says which ones it does:

```pascal
function Field(const Line, Sep: string): TReadOnlySpan<Char>; views Line;
begin
  Result := Line[1..Pos(Sep, Line) - 1];     // views Line only
end;

K := Field(Line, '=' + '');     // fine: a temporary for Sep, which K does not view
K := Field(Line + 'x', Sep);    // error: a temporary for Line
```

The list names parameters (`views A, B;`) or `Self` in a method
(`function Head: TReadOnlySpan<Char>; views Self;`). The body is an error if
the result may view a parameter that is not listed, a name that is not a
parameter a span can view is an error, and `views` is only for a function that
returns a span. The implementation of a declared function repeats the
directive, and an override may list no more than the method it overrides. It
changes nothing at run time, and a function without it is checked as before.

A routine with a `var` (or `out`) span parameter may keep in it a view of what
it got through another parameter, so a call cannot pass it a temporary (a
concatenation, a function's result) for that: keep the value in a variable
first. A pointer cannot point to a span, so there is no span through a pointer.

#### When the owner changes

A span views a dynamic array or a string that something else can reassign,
clear or resize (`a := nil`, `SetLength(a, n)`, a callee that grows its `var`
parameter). The view must not end up on freed memory, so the program keeps
the owner alive while it is viewed, in every mode, `--safe=verified` too:

- a span made from `a[lo..hi]` (or an array or string passed as a span) holds
  its owner until the end of the statement, or, when the span is stored in a
  variable, until the routine ends;
- a `const` array or `const` string parameter holds its argument for the
  call, so the callee can clear the global it came from;
- an element passed as `var` (`Bump(G[0])`) holds the array it is in.

What a span shows after its owner changed is the old contents, and a write
through it goes to them: `a` has moved on. So a routine that assigns or
resizes the array and then uses a span it took before gets a warning (an
error in `--safe=verified`):

```pascal
s := a[0..3];
SetLength(a, 100000);
WriteLn(s[0]);   // the span 's' views 'a', which was assigned or resized before
```

Taking the span again (`s := a[0..3]`) ends it. A change in the same
sequence of statements as the one that made the span is reported as above; one
in an `if`, a loop or a `case` arm inside that sequence is reported as "may
have been assigned or resized". A change in another routine, or in a loop body
after a use of the span in the same body (the next iteration), is safe but not
reported. A hold costs an
increment and a decrement of the owner's reference count, and is left out
where the callee provably cannot change that kind of owner (a string, or a
dynamic array), so a parser that passes its input to `const` parameters pays
nothing.

Not followed: a span of a class field reached through another object's field
(`A.B.Buf[0..1]`), which is not tracked for staleness (it still holds its
owner, so it never views freed memory).

#### `@` and where the pointer goes

`@x` gives a pointer to a variable. Under `--safe=verified`, outside `unsafe`,
the address of a local variable (also of a part of one, of a parameter passed
by value, or of an element of a local dynamic array) cannot be returned, and
cannot be stored anywhere but in a local variable: not in a global, a field or
a `var` parameter. A local pointer that holds one is followed (`p := @x;
Result := p` is the same error). `p := @a[0]` then `SetLength(a, n)` or
`a := nil` leaves `p` on a freed block, so using `p` after that is an error
too (also when the change is in an `if` or a loop; take the address again to
end it):

```pascal
function Dead: PInt;
var x: Integer;
begin Result := @x; end;   // error: the address of 'x', a local variable that ends with the routine

p := @a[0];
SetLength(a, 100000);
p^ := 1;                   // error: 'p' points into 'a', which was assigned or resized before
```

Not followed: a pointer that is copied through a field or an array element,
the address of a `var` or `const` structured parameter stored in a global (the
caller's variable may not outlive it), `@` of a field of an object, and any
of it outside `--safe=verified` (there `@` is for the C interface; `--Wunsafe`
lists the pointer escape hatches that are not inside `unsafe`). Prefer a span,
a `var` parameter or an owned class where the view must be checked.

### Iterators

`function Fibonacci: iterator UInt64` with `yield`, usable in `for ... in`:

```pascal
function Fibonacci: iterator UInt64;
begin
  var a: UInt64 := 0;
  var b: UInt64 := 1;
  while True do
  begin
    yield a;
    (a, b) := (b, a + b);
  end;
end;

for var F in Fibonacci do
begin
  if F > 100 then Break;
  WriteLn(F);
end;
```

### Lazy sequences

LINQ-style `map`/`filter`/... in the `sequences` unit:

```pascal
uses sequences;

var Names := Customers
  .Filter(function(c) => c.Active and (c.Balance > 0))
  .OrderBy(function(c) => c.Name)
  .Map(function(c) => c.Name)
  .ToArray;

var OddsSum := Range(1, 10)
  .Filter(function(x) => Odd(x))
  .Fold(0, function(acc, x) => acc + x);
```

### Slot maps

`TSlotMap<T>` in the `slotmap` unit gives each value a key (a generation
counter and an index) that stays valid only while that value is in the map.
Removing a value kills its key for good, even when the slot is reused, so a
key never reaches another value; insertion, removal and lookup are constant
time and values never move (see [`examples/entities`](examples/entities)):

```pascal
uses slotmap;

var World := specialize TSlotMap<TEntity>.Create;
var Boss := World.Insert(NewEntity('boss'));
World.Remove(Boss);
World.Contains(Boss);                    // False
var Next := World.Insert(NewEntity('minion'));   // the slot, not the key, is reused
for E in World do ...                    // the values, in slot order
```

### Arenas

`TArena` in the `arena` unit hands out many small blocks from a few large ones
and gives them all back at once. `Alloc` returns zeroed memory, `Reset` forgets
every block and keeps the memory for the next ones, and `Free` releases it:

```pascal
uses arena;

var A: TArena owned := TArena.Create;       // freed when the routine ends
var Node := specialize ArenaNew<PNode>(A);   // typed: the size is the type's
var Buffer := A.Alloc(4096);             // raw bytes, size not checked
A.Reset;                                 // Node and Buffer are gone
```

A block is never freed on its own. Under `--safe=verified`, outside `unsafe`,
a pointer from the arena is tied to it: the arena must be a local `owned`
variable or a `borrowed` parameter, a block cannot go to `Dispose`, `FreeMem` or
`ReallocMem`, and a pointer cannot be returned out of its arena's life (a
function that returns one from a `borrowed` arena says `views A`, as
`function Make(borrowed A: TArena): PNode; views A;`). A pointer variable
used after its arena's `Reset`, `Free`, `move` or reassignment, on any path or
in a later iteration of a loop, is an error unless it was assigned again. A
routine that resets an arena it was given says `invalidates A`, as
`procedure Clear(borrowed A: TArena); invalidates A;`. A pointer stays in
local variables and in blocks of its own arena (a list or a tree): it cannot
be stored in a global, a field, a `var` parameter, another arena's block or a
closure, and it is passed only to `borrowed` parameters. `ArenaNew` refuses a
type with a string, dynamic array or interface, and a raw `Alloc` block cannot
be given a type outside `unsafe`. An arena belongs to its routine: a nested
routine or a lambda cannot reset, free or reassign it. A call that may reset an
arena is not given a pointer into it (or a pointer parameter, whose arena is not
known) in another parameter. A routine that resets an arena it was given cannot
be a procedural value, so a call through one cannot reset it either. An arena
kept in a field or a global is not followed, and a pointer into one is
rejected. What is not followed: arenas and threads (an arena is not
thread-safe: do not share one between tasks).
In `unsafe` code nothing is checked. While testing, set `A.Poison := True` to have `Reset` and `Free` fill
the blocks with `$A5`, so a stale read gives that pattern instead of the old
value (until the memory is used again). The arena does not finalize its blocks:
clear a string, dynamic array or interface kept in one before that, or it leaks.
`{$heapstats}` sees the chunks, not the blocks inside them. An arena is not safe
to share between threads without a lock.

### SIMD vectors

`vector[N] of T` with elementwise `+ - *`, lane comparisons giving a vector of
booleans (`V = Ord('"')`), lane `and`, `or`, `xor`, `not`,
`VectorLoad`/`VectorStore` at any address and `VectorMask` (a bit per lane);
with `PopCnt`, `CountTrailingZeros` and `CountLeadingZeros` a byte scan is a
load, a compare, a mask and a count (SSE2, NEON, AVX2, AVX-512); `T(v)` converts vectors lane
by lane. Lanes are not range-checked, so `T` is a whole integer or real type,
`Char`, `WideChar` or `Boolean`, never a subrange or an enumeration; a vector of
booleans has no arithmetic (convert it first) and is made by comparing, not
loaded; and `VectorStore` into a typed container writes only elements of which
every value is valid (or booleans into booleans). A raw address is not
checked. The unit library scans long strings 16 bytes at a time with them:
substring search (`PosEx`, `StringReplace`), `CompareStr`, `CompareText`,
`UpperCase`, `LowerCase`, `TStrings.Text`, nethttp's request parsing, and unit
json (see [`bench/strings`](bench/strings/README.md)):

```pascal
type
  TB16 = vector[16] of Byte;

var V := VectorLoad(TB16, @S[I]);
var M := VectorMask(V = Ord('"'));
while M <> 0 do
begin
  Write(I + CountTrailingZeros(M), ' ');
  M := M and (M - 1);
end;
```

Lane by lane, without a branch: `VectorSelect(Mask, A, B)` takes `A`'s lane
where the mask's is true and `B`'s where it is false (a blend), `VectorMin(A, B)`
and `VectorMax(A, B)` the smaller and the larger lane, and `VectorAbs(A)` the
absolute value (signed integer and real lanes). `Mask` is a comparison of
vectors; a scalar operand is broadcast, as beside an operator, but at least
one value operand is a vector. Integer lanes compare as their type does
(unsigned for `Byte`); for real lanes `VectorMin` is `A < B ? A : B` and
`VectorMax` is `A > B ? A : B`, so a NaN lane gives `B`'s, and
`VectorAbs` of a `-0.0` lane is `0.0`. The abs of the most negative integer
lane is itself (it wraps, as lanes do). On SSE2, AVX2 and NEON they become
`pminub`, `maxps`, `vpmaxsd`, `vpabsd`, `vpblendvb`, `umin`, `smax`, `bsl` and
the like (`tests/codegen/vector-minmax-asm.test`):

```pascal
var Mask := VectorLoad(TF8, @Xs[I]) > 0;
VectorStore(@Ys[I], VectorSelect(Mask, X, 0));        { a ReLU, or }
VectorStore(@Ys[I], VectorMax(X, 0));                 { the same }
VectorStore(@Zs[I], VectorMin(VectorMax(X, Lo), Hi)); { a clamp }
```

Across the lanes: `VectorAny(Mask)` and `VectorAll(Mask)` say whether some or
every lane of a comparison is true (a compare and a test of its `VectorMask`),
and `VectorSum(V)` adds the lanes. The sum of integer lanes is wide, so it
cannot overflow a lane: an `Int64` for signed lanes and a `QWord` for unsigned
ones (sixteen `Byte`s of 255 add to 4080; the sum wraps only past 64 bits). The
sum of real lanes is in the lane type, added in lane order (lane 1, then lane 2,
...), which is what a loop gives; LLVM does not reassociate it unless the
program is compiled with `-ffast-math`.

`VectorSqrt(V)` and `VectorFma(A, B, C)` (`A * B + C` with a single rounding, so
`(1 + 2^-27)(1 - 2^-27) - 1` is `-2^-54` where the loop's `a * b + c` is 0) work
on real lanes, and a scalar operand is broadcast. Without a hardware FMA (the
generic x86-64; NEON and `-mcpu=x86-64-v3` have it) each lane calls the C
library's `fma`: the result is the same and slower, so `VectorFma` in a hot loop
wants `-mcpu`, `-mattr=+fma` or `[Target('avx2,fma')]` with a `CpuHas(cfFMA)`
test.

`VectorShuffle(V, I0, I1, ...)` takes lane `I0` of `V` as lane 1 of the result,
lane `I1` as lane 2, and so on, with one constant index for every lane of `V`;
`VectorShuffle(A, B, I0, ...)` indexes `A` followed by `B` (`0..N-1` is `A`,
`N..2N-1` is `B`). The indices are constants (`0..N-1`, or `0..2N-1` with two
vectors) and the result has the type of `V`: `VectorShuffle(V, 3, 2, 1, 0)`
reverses four lanes, `VectorShuffle(A, B, 0, 4, 1, 5)` interleaves the low
halves of two, and `VectorShuffle(V, 2, 2, 2, 2)` broadcasts lane 3. A
shuffle of a mask (a vector of booleans) is a mask. A shuffle whose pattern is
only known at run time is not here yet.

**Table lookups and dot products.** `VectorLookup16(Table, Indices)`, both a
`vector[16] of Byte`, is a lookup of 16 entries by a pattern known only at run
time: lane `K` of the result is lane `Indices[K]` of `Table`, or 0 where the
index is 16 or more. It is one instruction where the target has it (`pshufb`
in a routine with SSSE3, `[Target('ssse3')]` or `-mcpu=x86-64-v3`; `tbl` on
AArch64, NEON being always there) and a portable expansion elsewhere, with the
same result everywhere: the stuff of hex and Base64 encoding, classifying a
byte as a digit, a space or a delimiter, and of decoding tables. `VectorDot(A,
B)` is the sum of the products of the lanes, of integers (an `Int64` or a
`QWord`, like `VectorSum`; bytes are multiplied and added in 32 bits, which
`udot` / `sdot` do in one step with `[Target('dotprod')]` or `-mattr=+dotprod`)
or of reals (in lane order). Choose between the routines at run time with
`CpuHas(cfNEON)` and `CpuHas(cfDOTPROD)` of the `cpu` unit, as with `cfAVX2`.
`VectorMask` on AArch64 is `cmeq` and `shrn` (a nibble per lane, with `rbit`
and `clz` to find the first), not a bit per lane lane by lane.

**Scalable vectors (AArch64 SVE).** `vector[*] of T` has as many lanes as the
processor's vector register holds: at least 128 bits' worth (`vector[*] of Single`
is a multiple of 4 lanes, `vector[*] of Double` of 2), 4 to 16 times that on
processors with wider registers (the same program runs on all of them).
`vector[*N] of T` names the least lanes (a power of two, 1..16): it is how a
mask for `vector[*] of Single` is declared, `vector[*4] of Boolean`, since a
comparison of two of them gives one. The operators, `VectorSelect`, `VectorMin`,
`VectorMax`, `VectorAbs`, `VectorSqrt`, `VectorFma`, `VectorSum`, `VectorAny` and
`VectorAll` work on them as on the others. What is new is a loop that does not
know how many lanes it has: `VectorLen(T)` is how many a vector of the type has
now, `VectorWhile(T, I, N)` the mask of the lanes `K` with `I + K < N` (the
last turn of the loop has fewer), and `VectorLoad(T, Address, Mask)` and
`VectorStore(Address, V, Mask)` read and write the lanes the mask has on (the
others are 0 when read, untouched when written):

```pascal
type
  TF = vector[*] of Single;
  TM = vector[*4] of Boolean;

procedure Saxpy(N: Int64; K: Single; X, Y, Z: PSingle);
var
  I: Int64;
  M: TM;
begin
  I := 0;
  while I < N do
  begin
    M := VectorWhile(TF, I, N);
    VectorStore(@Z[I], VectorFma(VectorLoad(TF, @X[I], M), K, VectorLoad(TF, @Y[I], M)), M);
    I := I + VectorLen(TF);
  end;
end;
```

The program must be built for a processor with SVE (`-mattr=+sve`, or
`-mcpu`), or the routine marked `[Target('sve')]` and called after
`CpuHas(cfSVE)`: otherwise p3 says so, as LLVM cannot generate the code. Their
size is not known to the compiler, so they are for locals and parameters only
(not fields, array elements or globals), their lanes cannot be indexed, and
`VectorMask` and `VectorShuffle` do not take them.

**The matrix extension (AArch64 SME).** SME adds ZA, a square array of
`VL x VL` bytes (`VL` is the streaming vector length: 16 to 256 bytes) split
into tiles, and one instruction that adds the outer product of two vectors to
a tile. It works in *streaming mode*, which the routines marked
`[Streaming]` run in (the caller switches to it and back, and the same goes
for ZA: LLVM adds the `smstart` and `smstop`, and the lazy save of ZA around
calls). `[LocallyStreaming]` is a normal routine that switches inside,
`[StreamingCompatible]` one that runs in either mode, `[NewZA]` a routine
that starts with an empty ZA and `[SharesZA]` one that uses its caller's. In
streaming mode the scalable vectors are there with `-mattr=+sme` alone (no SVE
needed). The tiles are used by builtins, in a routine with ZA (and, but for
`TileZero`, in streaming mode):

| Call | What it does |
|---|---|
| `TileZero` | zeroes all of ZA |
| `TileMopa(T, PA, PB, A, B)` | adds to tile `T` the outer product of the scalable vectors `A` and `B` (`Single` or `Double`): `T[i, j] += A[i] * B[j]` for the lanes `PA` and `PB` have on |
| `TileMops(T, PA, PB, A, B)` | subtracts it |
| `TileLoadRow(T, K, Mask, Address)` | loads row `K` of tile `T` from memory (the lanes `Mask` has on) |
| `TileStoreRow(T, K, Mask, Address)` | stores row `K` of tile `T` |

The tile is a constant: with lanes of 4 bytes (`Single`) there are four
(0..3), of 8 bytes (`Double`) eight. The masks are `vector[*4] of Boolean` for
`Single` (`vector[*2]` for `Double`), as `VectorWhile` makes them:

```pascal
type
  TF = vector[*] of Single;
  TM = vector[*4] of Boolean;

{ C[R, K] := A[R] * B[K], one outer product (N = VectorLen(TF) <= 16) }
[Streaming, NewZA]
procedure Outer(A, B, C: PSingle);
var
  M: TM;
  R, N: Int64;
begin
  N := VectorLen(TF);
  M := VectorWhile(TF, 0, N);
  TileZero;
  TileMopa(0, M, M, VectorLoad(TF, A, M), VectorLoad(TF, B, M));
  for R := 0 to N - 1 do
    TileStoreRow(0, R, M, @C[R * N]);
end;
```

The program must be built with `-mattr=+sme` (or `-mcpu`), or the routine
marked `[Target('sme')]` and called after `CpuHas(cfSME)`; p3 says so
otherwise. Outer products of `Double` need `+sme-f64f64` too. The SME code runs under `qemu-aarch64 -cpu max,sme=on`.

**Wider vectors and the target CPU.** The length is yours: `vector[32] of Byte`
and `vector[64] of Byte` are one operation where the target has registers that
wide, and several where it does not (two 16-byte operations on SSE2 or NEON),
with the same results. LLVM chooses the instructions from the target CPU, which
is generic by default (x86-64 with SSE2; AArch64 with NEON), so for AVX:

| Option | x86-64 gets |
|---|---|
| (none) | SSE2: `xmm`, 16 bytes per operation |
| `-mcpu=x86-64-v3` | AVX2 (and BMI2, FMA, ...): `ymm`, 32 bytes |
| `-mcpu=x86-64-v4` | AVX-512 (F, BW, CD, DQ, VL): `zmm`, 64 bytes, masks in `k` registers |
| `-mcpu=native` | what the CPU running the compiler has |
| `-mattr=+avx2` | the feature alone, on the generic CPU (`-mattr=+avx512f,+avx512bw` ...) |

In `p3.json` they are the keys `cpu` and `features`
(`"cpu": "x86-64-v3"`, `"features": "+avx2,-sse4.2"`); the command line wins.
They apply to the program and to the unit library it is compiled with. **A
program built for a CPU feature stops with an illegal-instruction signal on a
CPU without it**: build for the oldest machine the program has to run on (the
default is safe everywhere). `--target` with `-S` shows what a CPU setting
produces on any host:

```sh
p3 --target=x86_64-linux-gnu -O2 -mcpu=x86-64-v3 -S scan.pas -o -   # vpcmpeqb ... %ymm
```

**`Single`, the 32-bit float.** `Single` (not in ISO mode) is a `Double`'s
smaller sibling: `vector[8] of Single` fills a `ymm` register where
`vector[4] of Double` does, and it is the type of C's `float` in `cdecl`
externals. As in Free Pascal and C, an expression with a `Single` and a `Double`
is a `Double`, but one with a `Single` and an integer or a real constant is a
`Single` (`s * 2.5` stays `Single`, so a loop of singles stays in singles); a
`Double` assigned to a `Single` narrows without a message, and `var` and `out`
parameters need exactly the type. `Single(x)` and `Double(x)` convert. The
math functions (`Sqrt`, `Sin`, ...) compute in double and give a `Single`
back for a `Single`; `Write`, `Format` and `array of const` take it as a
double, so a `Single` shows its own digits: `0.1` as `Single` writes
`0.1000000015` with 10 decimals.

**One executable for old and new CPUs.** Build for the generic CPU, mark the
routine that may use AVX2 with `[Target('avx2')]`, and choose with the `cpu`
unit when the program runs:

```pascal
uses cpu;

[Target('avx2')]
function CountWide(n: longint; c: Byte): longint;  { vector[32] of Byte inside }
...
function CountGeneric(n: longint; c: Byte): longint; { the same, no attribute }
...
if CpuHas(cfAVX2) then
  r := CountWide(n, c)
else
  r := CountGeneric(n, c);
```

A complete program, with the 128-bit and 256-bit versions of two jobs, the
timings and the check that all agree, is
[`examples/simd`](examples/simd/README.md).

`[Target('feature', ...)]` (or `[Target('avx2,fma')]`) lets that routine use
the features whatever the program is built for; the names are the ones of
`-mattr` (`sse4.2`, `popcnt`, `avx`, `avx2`, `fma`, `bmi2`, `avx512f`,
`avx512bw`, `avx512vl`, `neon`, `crc`, `aes`, `lse`, `dotprod`, `sve`, `sve2`, `sme`, `sme2`, ...), as
string literals; an unknown one is an error. A name of the other processor
family is ignored (`[Target('avx2')]` on an AArch64 build does nothing), so one
source builds everywhere. Only call such a routine after `CpuHas` says yes:
on a processor without the feature it is an illegal instruction. The compiler
does not inline it into a caller without the feature, which is what makes the
test worth its cost: put the test around a loop, not inside it.

`[NoInline]` on a routine keeps LLVM from expanding calls to it. It is for
the other side of the same trade: a small routine such as `CompareStr` is
worth expanding only while it stays small, and a rarely taken call to a big
one (the AVX2 path above) in its body can make it too big to expand
anywhere. Put that call in a `[NoInline]` routine of its own. It takes no
arguments and applies to routines only: also to a generic routine, a method
of a generic class (written before its implementation too) and a generic
method, whose specializations all have it.

`[AlwaysInline]` is the opposite: LLVM expands every direct call to the
routine, however large. The `inline` directive is only a hint, which LLVM
ignores for a routine it finds too big, and a small `var` record that such a
routine updates then has to live in memory. Use it for a routine called in one
or two hot loops, and measure: each call is a copy of the code. A call through
a procedural variable or a virtual method, a call from another unit compiled
separately (`-fseparate-units`) and the calls a recursive routine makes to
itself stay calls. It cannot go with `[NoInline]`, `[Target]` or the SME
attributes, nor on an `external` routine.

`[Verified]` on a routine makes `p3 verify` fail unless it proves the routine
(see [docs/verification.md](docs/verification.md#a-routine-that-must-be-proved));
compiling ignores it.

`[NoOwnerEffects]` on an `external` routine says it never frees or sets a
string or a dynamic array (nor anything that holds one). A call such as
`Compare(List[I].Name, S)` keeps the string it reads alive for the call
(a count taken and released), unless the compiler can see that the callee
cannot change what holds it; it sees through the routines whose bodies it has,
but an `external` one has none, so this attribute is the declaration's word
for it: a wrong word is a use after free. It takes no arguments and is an
error on anything but an external routine.

The unit `cpu` asks the processor once, at the first `CpuHas`: `CpuHas(f)`
for a `TCpuFeature` (`cfSSE42`, `cfPOPCNT`, `cfAVX`, `cfAVX2`, `cfFMA`,
`cfBMI2`, `cfAVX512F`, `cfAVX512BW`, `cfAVX512VL` on x86-64; `cfNEON`, `cfAES`,
`cfCRC32`, `cfLSE`, `cfDOTPROD`, `cfSVE`, `cfSVE2`, `cfSME`, `cfSME2` on AArch64), `CpuFeatureList` (what
there is, by name), `CpuFeatureName` and `CpuFamily`
(`x86_64`, `x86`, `aarch64` or `other`). The answer is about the
processor, not about how the program was built, and a feature the operating
system does not support is not reported (AVX needs the system to save the wide
registers, which is checked). `CpuDisable(f)` makes `CpuHas(f)` False from
then on and `CpuReset` asks the processor again: to run and test the generic
path on a machine that has the feature.

The unit library uses all this itself. `PosEx` and `Pos`, `CompareStr`,
`CompareText`, `UpperCase` and `LowerCase` scan 32 bytes at a time with AVX2,
on inputs of 128 bytes or more, in routines marked `[Target('avx2')]`; below
that, and on a processor without AVX2, they run the 16-byte code (SSE2 or
NEON). A program built with no options gets this on any x86-64 machine that
has it. On a Ryzen 7 7840HS, inputs of 1 KB and more went 1.2x to 2.0x
faster (`bench/strings/README.md`).

### Inline assembly: `asm`

`asm ... end` puts processor instructions in a routine (`--mode=tp` and
`objfpc`), or is the whole body of one. They are x86-64's or ARM64's, by the
target. For x86-64 the syntax is AT&T's (the source first, `%` before a
register, `$` before a constant), or Intel's after `{$asmmode intel}`; what
ARM64 has of its own is [below](#asm-for-arm64):

```pascal
function AddNumbers(A, B: Integer): Integer;
begin
  asm
    movl A, %eax
    addl B, %eax
    movl %eax, Result
  end ['EAX'];      // the registers the block changes
end;

{$asmmode intel}
function AddNumbers2(A, B: Integer): Integer; assembler; nostackframe;
asm
  mov eax, A        // A and B are the registers they come in
  add eax, B        // a result is returned in eax/rax, or xmm0
end;
```

`{$asmmode att}` (also `gas` and `default`) goes back; `{$push}` and `{$pop}`
save the choice.

- **Names.** A variable, a parameter, `Result` and a global are used by name:
  numbers, characters, Booleans, enumerations, reals, pointers and classes,
  and a record or a static array as the memory it is. The name of a `var`,
  `out` or `constref` parameter is its address, as in Free Pascal:
  `movq A, %rcx`, then `movl (%rcx), %eax`. `const` parameters and the variable
  of a `for` loop can be read, not changed. A constant is written `$K` (in
  Intel's syntax `K`). `R.X` is a field of a record variable, `TRec.X` the
  offset of one: `mov eax, [rcx + TRec.X]`; `L+8` is 8 bytes further. Strings
  and dynamic arrays, fields of a class by their name alone, `threadvar`s and
  the variables of an enclosing routine are not available yet: load a pointer.
- **Intel's syntax.** Sizes are `byte`, `word`, `dword`, `qword`, `xmmword`...
  `ptr`; a variable gives its own when nothing else does. There are `sizeof(T)`
  and `type T`, sums and products of constants, `$FF`, `0FFh` and `0xFF`, and
  the data `db`, `dw`, `dd` and `dq`. A global is reached from RIP, which is
  added when it is left out; to index one, load its address with `lea` first.
- **Labels** belong to their block and start with `.L`, or in Intel's syntax
  also with `@` (`@loop:`; upper and lower case are the same there).
- **Calls.** `call Name` calls a routine of the program, by the platform's
  calling convention: set its parameters, and keep RSP a multiple of 16 there
  (and 32 bytes below it free for a Win64 routine). A block in a `begin ... end`
  body has its stack aligned.
- **Registers.** The list after `end` has the registers the block changes, by
  any of their names (`'EAX'` stands for all of `RAX`). Without a list, all that
  a call may change count as changed. A register the text uses that is not
  counted is added, unless the block pushes and pops it; with a list there is a
  warning too. The flags and memory always count as changed. `RSP` and `RBP`
  must be kept.
- **Text.** One instruction on a line, or several with `;` between. Comments are
  Pascal's (`//`, `{ }`, `(* *)`), not `#`. Between braces, `{k1}`, `{%k1}`,
  `{z}`, `{sae}`, `{rn-sae}` (and `rd`, `ru`, `rz`) and `{1to16}` are AVX-512's
  and no comment. Of the directives there are the data and alignment ones
  (`.byte`, `.p2align`, ...). LLVM's assembler checks the instructions, and its
  errors are given at their lines.
- **Hidden names.** In Intel's syntax, and on ARM64, a register's name is the
  register, also where a variable has that name (`CL`, `X1`): there is a
  warning.
- **Around it.** The compiler assumes that a block may change every variable it
  names and whatever pointers reach. A routine with a block is not expanded
  where it is called, even when `inline`. A block counts as unsafe: `--Wunsafe`
  warns of one outside `unsafe`, `--safe=verified` refuses it, `p3 verify`
  answers `unknown` for its routine, and `--verbose` and `--report-unsafe` list
  every block.

**A routine whose body is `asm ... end`** (with or without the directive
`assembler`) gets its parameters by C's calling convention on the platform, also
where p3 passes them otherwise in Pascal:

| | System V (Linux, macOS) | Win64 |
|---|---|---|
| integers, pointers | `rdi rsi rdx rcx r8 r9` | `rcx rdx r8 r9` |
| reals | `xmm0`...`xmm7` | `xmm0`...`xmm3`, by position |
| to keep | `rbx rbp r12`...`r15` | also `rsi rdi`, `xmm6`...`xmm15` |

The name of a parameter is just its register, or its place on the stack: when
the text puts something else in the register (a `call` may too), the name has
that. Copy it to a variable first. `Self` comes first. A Boolean, a
character or a small integer has its value in the low bits. The body has
a frame with its variables in it, reached from RBP; `Result` is one of them
when the text names it, and is loaded into the result's register at the end.
Otherwise the text leaves the result there itself. `nostackframe` leaves the
frame out: there are no variables, and the text finds parameters on the stack
from RSP. There is a warning for a register that must be kept and is changed
without being pushed first.

`ms_abi_default` and `sysv_abi_default` (and `..._cdecl`) choose a convention
whatever the platform, so that one text serves both; it is part of the
routine's heading, and a routine in Pascal may have it too, for asm that calls
it. Records of 16 bytes or less by value, open arrays, and results that are
strings, records or arrays are not available yet in a whole routine: use
`constref` or `var`. An exception must not pass through one (there is no
unwind information), so what it calls should not raise.

On another processor (wasm32, RISC-V, ...) asm is an error, and one processor's
text means nothing to another, so put it between `{$ifdef CPUX86_64}`,
`{$ifdef CPUAARCH64}` or `{$ifdef CPUX86}` (32-bit) and `{$endif}`, with Pascal in
the `{$else}`.

#### asm for ARM64

ARM64 has one syntax, the assembler's own, and `$asmmode` does not change it. All
of the above holds, but for this:

```pascal
{$ifdef CPUAARCH64}
type TV4 = array[0..3] of Single;
var Ones: TV4 = (1, 1, 1, 1);

procedure Add1(var V: TV4); assembler; nostackframe;
asm
  adrp x9, Ones@PAGE           // a global's address: its page, and the rest
  add  x9, x9, Ones@PAGEOFF
  ld1  {v0.4s}, [x9]           // NEON's lists are no comment
  ld1  {v1.4s}, [V]            // V is x0, the address of the variable
  fadd v0.4s, v0.4s, v1.4s
  st1  {v0.4s}, [V]
end;
{$endif}
```

- **Names.** A variable is a place in memory, so only a load or a store can have
  it, as its last operand: `ldr w0, L`, `str w0, R.X`. In a block nothing can be
  added to one. A constant is `#K` or `K`; `$1F` is a number, as in Pascal.
- **Globals** are reached with `adrp` and `@PAGE`, `@PAGEOFF` (or `:lo12:` before
  the name). Both ways of writing it work on every platform.
- **Words.** `lsl`, `uxtw` and the like, and the conditions (`eq`, `lo`) are
  Pascal's names everywhere but where an instruction has them.
- **Registers.** `{v0.4s-v3.4s}` stands for the four. `x18`, which macOS and
  Windows reserve, `x29` and `sp` must be kept.
- **Instructions beyond the base** (`udot`, SVE) need the feature:
  `[Target('dotprod')]` on the routine, or `-mattr`.
- **Whole routines.** Integers and pointers come in `x0`...`x7`, reals in
  `d0`...`d7` (a `Single` in `s0`...`s7`), and the result goes in `x0` or `d0`.
  What a routine must keep is `x19`...`x28` and the low half of `v8`...`v15`.
  The name of a parameter is its register at its own size (`w1` for an
  `Integer`), and all of it as an address: `[P, #8]`. Parameters after these
  are on the stack, where macOS packs them: by name they are found on every
  platform. The frame has `x29` and `x30` at its start, so a routine that calls
  another (`bl Name`) needs one, or must save `x30`. Variables of more than
  some 4000 bytes put the last ones and the stack's parameters out of a load's
  reach, which the assembler reports.

#### asm for 32-bit x86

With `--target=i686-w64-mingw32` (32-bit Windows) both syntaxes are those of
x86-64 without its registers: a block that uses `rax` or `r8` is an error. What
differs:

- **Registers.** A block without a list may change `eax`, `ecx` and `edx`; `ebx`,
  `esi`, `edi`, `ebp` and `esp` must be kept. A global is an address by itself and
  can have an index: `mov eax, [Table + ecx*4]`.
- **Whole routines** have the convention of their heading, as in Delphi and Free
  Pascal. Without a directive (`register`) the first three parameters of 32 bits
  or less, pointers and addresses come in `eax`, `edx` and `ecx`, and the others
  (every real and `Int64` too) on the stack, the last one on top. `cdecl` and
  `stdcall` have all of them on the stack, the first one on top. The routine
  takes its parameters off the stack, but for `cdecl`: a body with a frame does it
  by itself, and one with `nostackframe` ends in its own `ret N`.
- **Results** are left in `eax`, an `Int64` in `edx:eax`, and a real in `st(0)`,
  also a `Single`.

Reals in Pascal code use SSE2, which the processor must have. The Linux target
(`i686-linux-gnu`) has no runtime, and asm there cannot name a global or a routine.

### Reachability pruning

Code nothing refers to is left out of the executable, also at `-O0`.

### Integer types named by their size

The `tp` and `objfpc` modes have Free Pascal's names of the integer types by
their number of bits. Each is the same type as the one beside it, not a new one:
an `Int32` variable is passed to a `var` parameter of type `LongInt`, and
messages say `integer`.

| Name | Same type as | Name | Same type as |
|------|--------------|------|--------------|
| `Int8` | `ShortInt` | `UInt8` | `Byte` |
| `Int16` | `SmallInt` | `UInt16` | `Word` |
| `Int32` | `Integer`, `LongInt` | `UInt32` | `Cardinal`, `LongWord`, `DWord` |
| `Int64` | `NativeInt`, `SizeInt`, `PtrInt` | `UInt64` | `QWord`, `NativeUInt`, `SizeUInt`, `PtrUInt` |

`PInt8` to `PInt64` and `PUInt8` to `PUInt64` are pointers to them. A program or
unit may declare its own type of any of these names, which then hides p3's.

### Byte order

`BEtoN`, `NtoBE`, `LEtoN`, `NtoLE` and `SwapEndian` (Free Pascal's; no `uses`
needed) take a 16, 32 or 64-bit integer, signed or not, and return the same
type: `BEtoN(PWord(p)^)` reads a big-endian word. A `Byte` counts as a `Word`,
and an untyped constant has the smallest type that holds it (`NtoBE(300)` is a
`SmallInt`: write `NtoBE(LongInt(300))` for 32 bits); a subrange has its base
type, usually `LongInt`.

The pointer types of the simple types are declared too: `PByte`, `PWord`,
`PSmallInt`, `PInteger`, `PLongInt`, `PCardinal`, `PDWord`, `PInt64`, `PQWord`,
`PSizeInt`, `PPtrUInt`, `PDouble`, `PSingle`, `PBoolean`, `PPointer`, `PWideChar`,
`PPAnsiChar`, `PAnsiString`, `PUTF8String`, `PRawByteString`, `PShortString` and
so on.

### Strings with a code page

`UTF8String` and `RawByteString` (Free Pascal's; the `tp` and `objfpc` modes) are
strings like `AnsiString`, with a type of their own. `type TText = type
AnsiString(N)` declares the string type with the code page `N`; each code page is
one type, whatever its name: `UTF8String` is `AnsiString(CP_UTF8)` (65001),
`RawByteString` is `AnsiString(CP_NONE)` ($FFFF), for bytes of any code page, and
`AnsiString(CP_ACP)` (0) is `AnsiString`.

They are assigned to one another, joined and compared, and passed to `const` and
value parameters. A `var` parameter takes only its own type, and so do a type
helper, `array of UTF8String` and the parameters of a procedural type. Of two
overloads that both fit, the one with exactly the argument's type is called, else
the one for `RawByteString`, `UTF8String`, `AnsiString` and `ShortString`, in this
order; a constant that fits two long strings is an error, as in Free Pascal. A
join with a `UTF8String` in it is a `UTF8String`.

The bytes never change: p3 takes the characters of an `AnsiString` to be UTF-8 on
every system, where Free Pascal takes the system's code page. Not there yet: other
code pages, such as `AnsiString(1252)` (an error), `StringCodePage` and
`SetCodePage`.

### Sources with a byte order mark

A source file (a program, a unit or an include file, in every mode) and `p3.json`
may start with a UTF-8 byte order mark, as many editors on Windows write it. It is
not part of the text: the first character of the file is column 1 in diagnostics
and debug information, `p3 fmt` leaves the mark in place, and adding or removing
it compiles nothing again. Anywhere else in the text it is an error, as any
character outside ASCII is outside strings and comments. Other encodings (UTF-16)
are not read.

### Units that use each other

An implementation may use a unit whose interface uses this one, so two units can
work together (as in Free Pascal and Delphi):

```pascal
unit shapes;                         unit drawing;
interface                            interface
type TShape = class ... end;         uses shapes;
implementation                       procedure Draw(S: TShape);
uses drawing;                        ...
```

Interfaces may not use each other in a circle: `circular unit reference to 'shapes'`.
Units are initialized in Free Pascal's order: the units that a unit uses go before
it, except those already begun. The same holds with `-fseparate-units`, where each
unit initializes those it uses, and the program links the units that only
implementations use too.

### `initialization` and `finalization`

```pascal
initialization
  Log := TLog.Create('app.log');
finalization
  Log.Free;
end.
```

The `finalization` part of a unit runs when the program ends, in the reverse
order of initialization and before the unit's class destructors, also after
`Halt`, an unhandled exception or a runtime error. A unit whose initialization
did not reach its end is not finalized. One finalization part that fails does not
keep the others from running. A unit may have either part alone; `begin` in place
of `initialization` goes without a `finalization` part (as in Free Pascal), and a
program has none.

### `resourcestring`

```pascal
resourcestring
  SNotFound = 'File %s not found';
```

declares constants of type `AnsiString`, in a unit, a program or a routine. They
are strings in every use (also one of a single character) and cannot be assigned.
There are no translation tables: the text is the one in the source.

### Unit-qualified names

A name from a used unit can be written with the unit in front of it,
`unit.name`, for a constant, type, variable, procedure or function. It tells
apart the same name in two units (without it the unit used last wins), and a
unit can qualify its own names:

```pascal
uses sysutils, counter;
var d: sysutils.TDateTime;
begin
  writeln(sysutils.IntToStr(5), ' ', counter.Twice(5));
end.
```

The unit may also stand before a parent class or an interface
(`class(classes.TStringList)`) and the class of a handler (`on E: shapes.EShape do`).

Delphi's unit scope names `System.` and `Winapi.` may be written in front of a
unit, in `uses` and before a name: `uses System.SysUtils` is `uses sysutils`,
and `System.SysUtils.IntToStr(5)` works whichever way the clause names the unit.
Units p3 does not have are still missing (`System.Generics.Collections`).

Any other unit may have a name with dots, as in Free Pascal and Delphi
(`--mode=tp` and `objfpc`): `unit Acme.Net.Http;` is in the file
`acme.net.http.pas` (or spelled as the `uses` clause spells it), `uses
Acme.Net.Http` uses it, and `Acme.Net.Http.Fetch` is its `Fetch`. Where names
of several units fit, the longest one is meant: with units `Acme` and
`Acme.Net` used, `Acme.Net.X` is `X` of unit `Acme.Net`. The parts alone mean
nothing (`Net.X`, or `Acme.X` if no unit `Acme` is used).

A name of the program's own that is the same as a unit's (a variable or
parameter `site`, with a unit `site` used) hides the unit, as in Free Pascal:
`site.Walk` is then the variable's member.

### Attributes, partial types, compiletime functions, and JSON

- **Attributes, partial types and source generators**: `[Serializable]`
  before a type, field or method; `T = partial record|class` declared in
  pieces; and generators, programs that read a description of the types
  marked with an attribute and write Pascal for them (see
  [Source generators](#source-generators)).
- **Compiletime functions**: `const Table = BuildTable;` computed while
  compiling (see [Compiletime functions](#compiletime-functions)).
- **JSON**: unit `json`, a pull reader, documents, lookup of one value without
  parsing the rest, and typed reading and writing generated at build time (see
  [JSON](#json)).

## Source generators

A generator writes Pascal source for the types marked with one attribute, at
build time, with no run-time type information. It is a program that starts
`generator Name for Attr;`, uses the unit `p3gen`, and calls `RunGenerator`:

```pascal
generator JsonGenerator for Serializable;
uses p3gen;

procedure Generate(const T: TTypeModel; W: TSourceWriter);
begin
  W.Member('function ToJson: string;');
  W.Line('function ' + T.Name + '.ToJson: string;');
  W.Line('begin Result := ''{...}''; end;');
end;

begin
  RunGenerator(@Generate);
end.
```

```pascal
unit customer;
interface
type
  [Serializable]
  TCustomer = partial record
    Id: Integer;
    [Skip] Cache: Pointer;
  end;
```

`p3 --generator=jsongen.pas main.pas` builds the generator, runs it on a text
description of each type marked `[Serializable]` in the program and in the
units next to it (names, types as written, attributes with literal
arguments, locations; `--emit-model=serializable file.pas` prints it), and
includes what it writes in the file that declares the type: the
`W.Member(...)` declarations in a `partial` second half of the type, the
`W.Line(...)` lines after the unit's declarations, the `W.Declaration(...)`
lines next to the type (a type helper, say: an enumeration marked with the
attribute is in the model too, with its values, but cannot be partial). The
generated code is in
`gen/` next to the input (`--generated-dir`), where it can be read and
debugged; errors in it point there, and `W.Error(Field, 'message')` reports
at the user's own declaration. Types must be declared in a unit's interface
or in a program, as `partial`.

The generator is built again only when its source changes, and runs again
only when the model of the types it handles (or the generator) changes; it
stops after `--generator-timeout` seconds (30), with a memory limit where the
system has one. It is not sandboxed otherwise: it is a native program, so
only use generators you trust. In `p3.json`: `generators`, `generatedDir`,
`generatorTimeout`. Not done yet: generics and properties in the model.

**Resolved types.** A field's type is given as written, and the model also
says what the project's types are, so a generator can ask what it stands for:
`F.Resolved` (or `ResolveType('TTags')`, `M.ResolvedResult`, `P.Resolved`)
gives a `TResolvedType` with `Kind` (`integer`, `unsigned`, `float`,
`boolean`, `char`, `string`, `enum`, `record`, `class`, `interface`, `array`,
`dynarray`, `set`, `pointer`, `procedural` or `unknown`: not declared in the
project), `Name` (the declared type, aliases followed), `Element` (of an array
or a set) and the type's attributes (`HasAttribute('Json')`). The types are
those of the project's sources, not of the library.

**Generator chaining.** Generators run in the order of `p3.json`, and each
sees what the earlier ones declared for a type (`T.Generated`,
`T.FindGenerated('ToJson')`: the generator, the kind, the name and the text),
so a generator can build on another's members; one that declares a member an
earlier generator declared is an error.

The library has three generators: `json` and `xml` (types marked `[Json]` and
`[Xml]`, with the units of the same names) and `validate` (`[Validate]`:
`Validate: string` returns the first problem or an empty string, and
`EnsureValid` raises; fields take `[Required]`, `[Range(Min, Max)]`,
`[MinLength(N)]` and `[MaxLength(N)]`, and fields of other `[Validate]` types
are checked too).

[`examples/generators`](examples/generators/README.md) is a project with
two generators (enumeration names, JSON) and compiletime constants.

## Static assertions

`static assert(Condition, 'message');` (objfpc) checks a constant while
compiling. It can stand among declarations (in a program, in a unit's interface
or implementation, and in a routine), among statements, and in a record or class
body. Among declarations and statements it is checked where it stands, so it
sees the constants and types declared before it. The message is optional, and a
true assert generates no code.

```pascal
type
  TColor = (Red, Green, Blue);
const
  Count = Ord(High(TColor)) + 1;
static assert(Count = 3, 'TColor changed: update the tables');
```

A false condition is an error, `static assertion failed: TColor changed: ...`.
If the condition is a comparison (`=`, `<>`, `<`, `<=`, `>`, `>=`), a note
gives the values of the two sides: `left side is 4, right side is 3`.
The condition must be a constant boolean expression, and the message a string
or char constant. `Length` of a constant string and the comparisons of
constant strings are constants (ordered by bytes, as when the program runs):

```pascal
const
  Magic = 'P3IF';
static assert(Length(Magic) = 4, 'the header holds four bytes');
```

In a record or class body it is checked once the type is complete, so it can ask
for the type's own size:

```pascal
type
  TEntry = record
    Key, Value: longword;
    static assert(SizeOf(TEntry) = 8, 'the table is mapped from disk');
  end;
```

It sees the constants and types nested in the body, but the fields are not in
scope there: ask about the type (`SizeOf(TEntry)`), not about a field. An
interface or a helper does not take one.

In a generic routine, record or class it is checked for each specialization, so
it can depend on the type parameters (`static assert(Ord(High(T)) < 256);`); in
a generic that nothing specializes it is not checked.

`SizeOf` of a type or a variable is a constant, of the target being compiled
for, so it works in static asserts, `const` declarations and array bounds:

```pascal
type
  THeader = packed record
    Magic: array[0..3] of char;
    Length: longword;
  end;
static assert(SizeOf(THeader) = 8, 'the file header changed');
var
  Raw: array[0..SizeOf(THeader) - 1] of byte;
```

An open array's `SizeOf` (its length is the caller's) and a scalable vector's
are not constants.

`OffsetOf(T, Field)` (objfpc) is the offset in bytes of a record's field, also a
constant of the target. `T` is a record type or a variable of one, and the field
is one name (not `a.b`). Classes and bitpacked records are not supported.

```pascal
static assert(OffsetOf(THeader, Length) = 4, 'the length moved');
```

## Embedded files

`Embed('file')` (objfpc) is a file's bytes, taken while compiling and kept in the
program, so nothing is read from disk when it runs. It is only the value of a
constant of a program, unit or routine:

```pascal
{$H+}
const
  Logo = Embed('logo.png');                                   // read-only array of byte
  Header: array[0..15] of byte = Embed('header.bin', 16);     // the first 16 bytes
  Schema: AnsiString = Embed('schema.sql');                   // the text
static assert(SizeOf(Logo) <= 65536, 'the logo grew');
```

- **Without a type** the constant is an `array[0..N-1] of byte` in read-only
  memory, N being the file's size: assigning to it, or passing it as a `var` or
  `out` parameter, is an error. `SizeOf`, `High` and `Length` are constants.
- **A typed array** of `byte` or `char` must have exactly as many elements as
  there are bytes. Like other typed constants, it can be written.
- **A string** gets the bytes as they are (no newline or byte-order-mark
  changes). `string` without `{$H+}` holds at most 255 bytes, and a longer file
  is an error rather than cut: use `AnsiString`.
- `Embed('file', N)` takes the first N bytes; a shorter file is an error.

The name is a constant string, looked for as `{$I}` looks: next to the source
file that says it (for an include file, its own directory), then in the `-I`
directories. An empty file cannot make an array (it can make a string). A
dynamic `array of byte` cannot be embedded: copy the constant when one is
needed.

A change of an embedded file rebuilds the unit that names it, and what uses that
unit. The array is used where it is: indexing it, taking its address or passing
it to a `const` open-array parameter copies nothing.

## Compiletime functions

A function marked `compiletime` runs while compiling, to compute a constant
declared at the level of a program or unit (`--mode=tp` and `objfpc`):

```pascal
type
  TCrcTable = array[0..255] of LongWord;

function BuildCrcTable: TCrcTable; compiletime;
var
  i, j: Integer;
  c: LongWord;
begin
  for i := 0 to 255 do
  begin
    c := i;
    for j := 1 to 8 do
      if Odd(c) then c := (c shr 1) xor $EDB88320 else c := c shr 1;
    Result[i] := c;
  end;
end;

const
  CrcTable = BuildCrcTable;   // computed while compiling
  N = Fib(30);                // (Fib compiletime too) a plain constant
```

The function may not do input or output, use pointers, objects, files,
procedural values or global variables (it can read typed constants), and
calls only compiletime functions, the routines nested in it and builtins
such as `Length`, `Copy` or `Ord`; the compiler reports the rest. For each
such constant, p3 writes a small program to `gen/.ct/` (`--generated-dir`),
builds and runs it with the time and memory limits of generators
(`--generator-timeout`), and uses its value: a typed constant for an array
or record (`CrcTable: TCrcTable = (0, 1996959894, ...)`), a plain constant
otherwise. Like source generators, a `compiletime` function builds and runs native
code on the host (not sandboxed beyond subset checks and resource limits), so
only compile untrusted sources if you have disabled project files and do not
rely on `compiletime` isolation. A runtime error or the time limit is reported at the constant.
The value is computed again only when the sources or the compiler change. A
constant can use earlier ones and units' compiletime functions. The result
can be an ordinal, real or string type, an enumeration, or an array or
record of these (sets not yet), declared in the program or its units'
sources. A function may now also return a static array (Free Pascal does).
`--emit-ast` does not compute them.

## JSON

Unit `json` reads and writes JSON, after Rust's
[sonic-rs](https://github.com/cloudwego/sonic-rs):

```pascal
uses json;

var
  D: TJsonDocument;
begin
  D := JsonParse('{"users": [{"name": "Ada", "langs": ["en", "fr"]}]}');
  WriteLn(D.Root['users'][0]['name'].AsString);      // Ada
  D.Root['users'][0]['langs'].Add('de');
  WriteLn(D.ToJson(True));                            // pretty
  D.Free;
  WriteLn(JsonGet(Text, ['users', 0, 'name']).AsString);  // one value, lazily
  WriteLn(JsonGetPath(Text, '/users/0/name').AsString);   // a JSON Pointer
end.
```

- **`TJsonReader`**: a pull reader. `Read` moves to the next token and
  checks the grammar; `AsString`, `AsInt64`, `AsDouble`, ... read it;
  `Skip` passes over a value.
- **`TJsonDocument`, `TJsonValue`**: a document in blocks of nodes owned by
  the document. Strings and numbers stay in the source text until read, and
  are written back as they were. Values are accessed with `V['key'][0]`,
  `Path('/a/0')`, `Get`, `TryGet` and `As...Def`, and changed with `Put`,
  `Add`, `Delete` and `Remove`. `JsonItems` and `JsonMembers` iterate.
- **`JsonGet`, `JsonGetPath`, `JsonArrayItems`, `JsonObjectItems`**: lazy
  access. A path is followed by skipping everything else: its brackets are
  matched and its strings closed, and nothing more is checked. A
  `TJsonLazy` is read when asked.
- **`TJsonWriter`**: compact or pretty output; doubles are written as the
  shortest text that reads back the same.
- **Typed JSON** through the library's json generator (`--generator=json`,
  or `"generators": ["json"]` in `p3.json`). A record, class or enumeration
  marked `[Json]` gets `ToJson`, `FromJson`, `JsonWrite` and `JsonRead`,
  which read straight into the value. Fields can be numbers, strings,
  booleans, dynamic arrays and `[Json]` types; `[Skip]` and
  `[JsonName('n')]` are supported. Any other field type is an error at the
  field, while compiling.
- **Numbers and errors**:
  - Integers are exact (`Int64`, or `UInt64`). Other numbers convert to the
    nearest double (Eisel-Lemire for up to 19 digits).
  - Strings are checked as UTF-8.
  - Errors raise `EJsonError` with a line, a column and a serde_json-style
    message.
- **Speed**: strings are scanned 8 bytes at a time. Skipping a value (lazy
  access, `Skip`), escaping and the UTF-8 check use 16-byte SIMD vectors.
  On the usual benchmark files it parses faster than serde_json on strings
  and structure, but slower on numbers and slower than sonic-rs's SIMD
  parser. Lazy access is about three times sonic-rs's. Results are in
  [`bench/json`](bench/json/README.md), and an example is in
  [`examples/json`](examples/json/README.md).

## XML

Unit `xml` reads, queries, and writes XML 1.0, built to the same shape as
`json` (after Rust's [quick-xml](https://github.com/tafia/quick-xml) and
[roxmltree](https://github.com/RazrFalcon/roxmltree)):

```pascal
uses xml;

var
  D: TXmlDocument;
begin
  D := XmlParse('<catalog><book id="42"><title>Ada</title></book></catalog>');
  WriteLn(D.Root['book']['@id'].AsInt64);                  // 42
  WriteLn(D.Root['book']['title'].Text);                   // Ada
  D.Root['book'].AddElement('author', 'Lovelace');
  WriteLn(D.ToXml(True));                                  // pretty
  D.Free;
  WriteLn(XmlGet(Text, ['book[0]', 'title']).Text);        // one element, lazily
  WriteLn(XmlGetPath(Text, '/catalog/book[0]/@id').Text);  // path query
end.
```

- **`TXmlReader`**: a pull reader (`xtDeclaration`, `xtDoctype`, `xtPI`,
  `xtComment`, `xtStartElement`, `xtEndElement`, `xtText`, `xtCData`). A
  self-closing `<item id="1"/>` yields `xtStartElement` (`IsEmptyElement =
  True`) followed on the next `Read` by `xtEndElement`, so callers handle
  `<item/>` and `<item></item>` alike. `Skip` jumps over an element subtree
  16 bytes at a time; `ReadElementText`, `AsInt64`, `AsDouble`, `Attr`,
  `NameEquals`, `Prefix`, `LocalName` and `NamespaceUri` read tokens in place.
  External DTDs and `<!ENTITY>` declarations are refused (no XXE or entity
  expansion).
- **`TXmlDocument`, `TXmlNode`**: a document in blocks of arena nodes owned by
  the document. Unescaped names, attributes and text stay in the source text
  until decoded or changed, and write back directly from it. Elements are
  accessed with `N['book'][0]['@id']`, `N.Path('/a/b[0]/@id')`, `Child`,
  `Attr` and `As...Def`, iterated with `XmlElements`, `XmlElementsNamed`,
  `XmlChildren` and `XmlAttrs`, and built or modified with `SetRootElement`,
  `AddElement`, `SetAttr`, `AddCData`, `AddComment` and `SetText`. Elements
  with many children index them in an open-addressed hash table on first
  lookup.
- **`XmlGet`, `XmlGetPath`, `XmlLazyElements`**: lazy access (`TXmlLazy`),
  skipping unvisited subtrees with 16-byte SIMD scans without building a DOM.
- **`TXmlWriter`**: compact or pretty output (2-space indent, self-closing
  empty tags, inline `<tag>text</tag>`), with 16-byte SIMD escaping.
- **Typed XML** through the library's xml generator (`--generator=xml`, or
  `"generators": ["xml"]` in `p3.json`). A `partial` record, `partial` class
  or enumeration marked `[Xml]` (or `[Xml('tag')]`) gets `XmlWrite`,
  `XmlRead`, `ToXml` and `FromXml`. Fields support `[XmlName('tag')]`,
  `[XmlWrap('outer')]` (for dynamic arrays), `[XmlAttr]` /
  `[XmlAttr('name')]`, `[XmlText]` and `[Skip]`.
- **Errors**: `EXmlError` with `Offset`, `Line`, `Column` and `Reason`. Strings
  are checked as UTF-8 unless `xroNoUtf8Check` is passed. An example is in
  [`examples/xml`](examples/xml/README.md).

## TOML

Unit `toml` reads and writes [TOML 1.0](https://toml.io), built to the same
shape as `json`:

```pascal
uses toml;

var
  D: TTomlDocument;
begin
  D := TomlParse('[server]' + #10 + 'hosts = ["a", "b"]' + #10);
  WriteLn(D.Root['server']['hosts'][0].AsString);   // a
  WriteLn(D.Root.Path('server.hosts.1').AsString);  // b
  D.Root['server'].Put('port', 8080);
  Write(D.ToToml);
  D.Free;
end.
```

- **`TTomlReader`**: a pull reader. `Read` moves to the next token (a table
  header, a key, a value, the start or end of an array or inline table) and
  checks the syntax.
- **`TTomlDocument`, `TTomlValue`**: the document, which also checks that no
  key or table is defined twice. Values are accessed with `V['key'][0]`,
  `Path`, `Get`, `TryGet` and `As...Def`, and changed with `Put`, `Add`,
  `Delete` and `Remove`. `TomlItems` and `TomlMembers` iterate. Dates and
  times are read as `TTomlDateTime`.
- **Writing**: `ToToml` writes the document anew, tables as `[a.b]` and arrays
  of tables as `[[a]]`. Comments and the source's layout are not kept.
- **Typed TOML** through the library's toml generator (`--generator=toml`, or
  `"generators": ["toml"]` in `p3.json`). A `partial` record, `partial` class
  or enumeration marked `[Toml]` gets `ToToml`, `FromToml`, `TomlWrite` and
  `TomlRead` (an enumeration `E`: `EToToml` and `EFromToml`). Fields can be
  numbers, strings, booleans, dynamic arrays and `[Toml]` types; `[Skip]` and
  `[TomlName('n')]` are supported. A nil class field is left out.
- **Errors**: `ETomlError` with `Line`, `Column` and `Reason`. A number outside
  `Int64` or `Double` is an error.

There is no lazy access as in `json`: a TOML table can be added to anywhere in
the document, so one value cannot be found without reading all of it.

## YAML

Unit `yaml` reads and writes YAML 1.2, built to the same shape as `json`:

```pascal
uses yaml;

var
  D: TYamlDocument;
begin
  D := YamlParse('server:' + #10 + '  hosts: [a, b]' + #10);
  WriteLn(D.Root['server']['hosts'][0].AsString);   // a
  WriteLn(D.Root.Path('server.hosts.1').AsString);  // b
  D.Root['server'].Put('port', 8080);
  Write(D.ToYaml);
  D.Free;
end.
```

- **`TYamlReader`**: the events of a text, one per `Read`: the stream, each
  document, sequences, mappings, scalars (with style, anchor and tag) and
  aliases. The text is parsed whole at the first `Read`.
- **`TYamlDocument`, `TYamlValue`**: accessed with `V['key'][0]`, `Path`,
  `Get`, `TryGet` and `As...Def`, and changed with `Put`, `Add`, `Delete` and
  `Remove`. `YamlItems` and `YamlMembers` iterate. `YamlParseAll` reads a text
  with several documents.
- **Types** are those of the core schema. `yes`, `no`, `on` and `off` are
  strings, and `0755` is the integer 755 (octal is `0o755`). `AsText` is a
  scalar as it was written, so a `version: 1.10` keeps its zero.
- **Anchors**: an alias is the same value as its anchor, not a copy. An alias
  inside its own anchor is an error, and so is a repeated key. Merge keys
  (`<<`, from YAML 1.1) are ordinary keys.
- **Writing**: `ToYaml` writes block style, with strings quoted where a YAML
  1.1 or 1.2 reader would take them for something else. Comments and the
  source's layout are not kept.
- **Typed YAML** through the library's yaml generator (`--generator=yaml`, or
  `"generators": ["yaml"]` in `p3.json`). A `partial` record, `partial` class
  or enumeration marked `[Yaml]` gets `ToYaml`, `FromYaml`, `YamlWrite` and
  `YamlRead` (an enumeration `E`: `EToYaml` and `EFromYaml`). `[Skip]` and
  `[YamlName('n')]` are supported.
- **Errors**: `EYamlError` with `Line`, `Column` and `Reason`.

There is no lazy access as in `json`: aliases and indentation make a value
depend on what comes before it.

## INI files

Unit `inifiles` has `TCustomIniFile`, `TIniFile` and `TMemIniFile` with the
method names of Free Pascal and Delphi:

```pascal
uses inifiles;

var
  Ini: TIniFile;
begin
  Ini := TIniFile.Create('app.ini');
  WriteLn(Ini.ReadInteger('server', 'port', 80));
  Ini.WriteString('server', 'host', 'localhost');
  Ini.Free;
end.
```

`TIniFile` writes the file at each change (`CacheUpdates := True` stops that).
`TMemIniFile` writes it at `UpdateFile`, and, as in Free Pascal, when it is
freed with unsaved changes. In Delphi, `TMemIniFile` discards them.

Reading follows Free Pascal: `;` starts a comment line, names are matched
without regard to case, the first of two keys or sections with one name is
found, `TIniFile` drops quotes around a value, and `ReadBool` is true for a
value that starts with `1` (`SetBoolStrings` names other spellings). It
differs from Free Pascal here:

- dates and times are written `yyyy-mm-dd` and `hh:nn:ss`, whatever the locale;
- saving keeps a line without `=` as it was, and keeps the comments above a
  section with that section;
- `ReadSection` does not list the lines without a key;
- writing a value with a line break, or a key with `=`, raises
  `EIniFileException` instead of damaging the file.

## Protocol Buffers

`p3proto` translates [Protocol Buffers](https://protobuf.dev) files (proto3) to
Pascal units. It is a Pascal program that comes with the library, in
`lib/pascal/tools`: build it once, run it when a `.proto` file changes, and keep
the units with your sources (the same file always gives the same bytes).

```sh
p3 --mode=objfpc -O2 lib/pascal/tools/p3proto.pas -o p3proto
./p3proto -I protos --out=src protos/shop/order.proto    # src/shop_order_pb.pas
```

```proto
syntax = "proto3";
package shop;
import "google/protobuf/timestamp.proto";

message Order {
  message Line { string item = 1; int32 count = 2; }
  int64 id = 1;
  repeated Line lines = 2;
  optional string note = 3;
  oneof pay { string card = 4; bool cash = 5; }
  map<string, int32> stock = 6;
  google.protobuf.Timestamp made = 7;
}
```

```pascal
uses protobuf, shop_order_pb, google_protobuf_timestamp_pb;
...
  O := TOrder.Create;
  O.Id := 1042;
  SetLength(O.Lines, 1);
  O.Lines[0] := TOrder_Line.Create;           { the message owns them }
  O.Lines[0].Item := 'tea';
  O.Note := '';                               { O.HasNote is true now }
  O.Cash := true;                             { O.PayCase = Order_Pay_Cash }
  O.Made := TTimestamp.Create;
  Bytes := O.ToBytes;
  P.FromBytes(Bytes);
```

- **Names:** `google/protobuf/any.proto` is the unit `google_protobuf_any_pb`, the
  message `Order.Line` is `TOrder_Line`, the field `line_count` is `LineCount`.
  What Pascal cannot take has a `_` after it: `type` is `Type_`.
- **Fields:** a message field is `owned`, and `nil` when it is not there; an
  `optional` one has `HasX` and `ClearX`; a `oneof` has `XCase` with a constant
  for each field, and setting one clears the others. An enumeration is an
  `Integer` with constants, as proto3 keeps the numbers that it does not know. A
  map is an array of entries with `Key` and `Value`, and `FindX(Key)` gives the
  place of one, or -1. (A `nil` in an array of messages is not written.)
- **Units that are there:** `Timestamp`, `Duration`, `Empty`, `Any`, `FieldMask`,
  `Struct` and the wrappers of `google.protobuf` (`google_protobuf_..._pb`), and
  `google.rpc.Status` (`google_rpc_status_pb`).
- **Services** become classes for [`netgrpc`](#grpc) (`--no-services`: not).
- **Not supported:** proto2, editions, extensions other than options, and the JSON
  format.

A message can be written by hand too. Unit `protobuf` is the wire format:

```pascal
uses protobuf;
type
  TPerson = class(TProtoMessage)
    Name: string;                       { string name = 1; }
    Id: Integer;                        { int32 id = 2; }
    Boss: TPerson owned;                { Person boss = 3; nil: not there }
    procedure WriteTo(W: TProtoWriter); override;
    procedure MergeFrom(R: TProtoReader); override;
    procedure Clear; override;          { empties the fields, for FromBytes }
  end;

procedure TPerson.WriteTo(W: TProtoWriter);
begin
  if Name <> '' then W.WriteString(1, Name);
  if Id <> 0 then W.WriteInt32(2, Id);
  W.WriteMessage(3, Boss);              { nothing if nil }
  W.Add(UnknownFields);
end;

procedure TPerson.MergeFrom(R: TProtoReader);
begin
  while R.Next do
    case R.Field of
      1: Name := R.AsString;
      2: Id := R.AsInt32;
      3: begin
           if Boss = nil then Boss := TPerson.Create;
           R.ReadMessage(Boss);
         end;
    else
      KeepUnknown(R);                   { written again by WriteTo }
    end;
end;

procedure TPerson.Clear;
begin
  inherited Clear;
  Name := ''; Id := 0; Boss := nil;
end;

Bytes := P.ToBytes;
Q.FromBytes(Bytes);
```

- **Types:** every scalar type of proto3, nested messages, and repeated numbers
  packed (`Open`, `AddXxx`, `Close`) or not; `NextItem` reads both.
- **Input is not trusted:** what is not a valid message raises `EProtoError`, and
  so do messages over 64 MB (`MaxSize`) or nested deeper than 100 (`MaxDepth`).
  Strings must be UTF-8. The reader's bounds are proved with `p3 verify`.
- Fields that are not known, groups among them, are passed over or kept.

## Compression

Unit `gzip` has the gzip format and the DEFLATE under it (RFC 1952 and 1951), of strings
in memory:

```pascal
uses gzip;

Small := GzipCompress(Text);               { or a level, from 1 (fast) to 9 (small) }
Text := GzipDecompress(Small, 10000000);   { at most 10 MB }
```

What is not valid raises `EGzipError`, and what is larger than the limit (64 MB, if none
is given) `EGzipTooLarge`: a few bytes can stand for a thousand times as many. `Deflate`
and `Inflate` are the same without gzip's header and checksum. The sizes are about those
of zlib at the same level.

## GUIDs and UUIDs

`TGUID` is predeclared (as in Free Pascal) and `sysutils` has Free Pascal's
routines for it: `CreateGUID` (random, version 4; 0 on success), `GUIDToString`
(`{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}`, upper case), `StringToGUID`
(`EConvertError` on text that is not a GUID), `TryStringToGUID` and
`IsEqualGUID`. Random bytes come from the operating system (`getentropy`;
`RtlGenRandom` on Windows).

Unit `uuid` has RFC 9562 UUIDs in a `TGUID`:

```pascal
uses uuid;
var
  U: TGUID;
begin
  U := UuidV7;                    { time-ordered: later ids sort after }
  writeln(UuidToStr(U));          { 018f3c1e-5a7b-7d2c-9e41-0b6f3a2c8d15 }
  writeln(UuidVersion(U), ' ', UuidTimeMs(U));   { 7 and the Unix time in ms }
  if TryStrToUuid('{017F22E2-79B0-7CC3-98C4-DC0C0C07398F}', U) then ...
end.
```

`UuidV4` (random), `NilUuid`, `MaxUuid`, `UuidVariant`, `StrToUuid`,
`UuidCompare` (byte order) and `UuidIsNil` complete it. Two version 7 ids made
in the same millisecond are in no particular order. `UuidV5(UuidNsDns,
'python.org')` (and `UuidV3`, `UuidNsUrl`, `UuidNsOid`, `UuidNsX500`) give the
same UUID for the same namespace and name on every machine. `A = B` on two
TGUIDs is not supported: use `IsEqualGUID` or `UuidCompare`.

## Hashes and cryptography

Unit `hashes` has MD5, SHA-1, SHA-256, SHA-384 and SHA-512, HMAC, PBKDF2,
HKDF, CRC-32, CRC-32C, Adler-32, FNV-1a, xxHash, base64, base64url, hex, a
constant-time comparison and random bytes from the operating system. Unit
`crypto` has ChaCha20-Poly1305, AES-GCM, X25519, Ed25519, NIST P-256 and P-384
(ECDH and ECDSA), and RSA (PKCS#1 v1.5 and RSASSA-PSS up to 4096 bits). Both
work in every mode that has units (in `--mode=tp`, where there are no
exceptions, a bad argument is a runtime error). Every result was checked
against RFC vectors and Python's `hashlib`, `hmac`, `zlib`, `xxhash` and
`cryptography` (`tests/run/hashes-*.pas`, `crypto-aead.pas`,
`crypto-pubkey.pas`).

```pascal
{$H+}                            { strings are ansistrings, as the units' are }
uses hashes, crypto;
var
  C: TSha256Context;
  D: TSha256Digest;
  Raw, Key, Nonce, Sealed: string;
begin
  writeln(Sha256Hex('abc'));       { ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad }
  writeln(Base64Encode('hello'));  { aGVsbG8= }
  if Base64Decode('aGVsbG8=', Raw) then writeln(Raw);
  Sha256Init(C);                   { data in pieces: Init, Update..., Final }
  Sha256UpdateStr(C, 'part one, ');
  Sha256UpdateStr(C, 'part two');
  Sha256Final(C, D);
  writeln(BytesToHex(D));

  writeln(HmacHex(haSha256, 'key', 'message'));
  Key := Pbkdf2(haSha256, 'password', RandomBytes(16), 600000, 32);  { raw bytes }
  Key := Hkdf(haSha256, 'input key material', 'salt', 'context', 32);

  Key := RandomBytes(32);          { a key; a nonce is 12 bytes, never reused }
  Nonce := RandomBytes(12);
  Sealed := ChaCha20Poly1305Seal(Key, Nonce, 'header', 'secret');   { cipher text + 16 byte tag }
  if ChaCha20Poly1305Open(Key, Nonce, 'header', Sealed, Raw) then writeln(Raw);
end.
```

- Digests: `Md5`, `Sha1`, `Sha256`, `Sha384`, `Sha512` and their `...Hex`
  forms take a string; the `...Update` forms take a pointer and a length, and
  `HashBytes(alg, s)` picks the hash by name (`haMd5` ... `haSha512`).
- Byte strings: `BytesToHex`/`StrToHex`, `BytesToStr` (a digest's raw bytes),
  `HexDecode`, `Base64Decode` and `Base64UrlDecode` return false for text that
  isn't valid (a bad character, length or padding).
- `HmacBytes`/`HmacHex` take any key length. Compare a MAC you were sent with
  `ConstantTimeEquals`, not `=`.
- `Crc32Update`, `Crc32cUpdate` and `Adler32Update` take the value so far, so
  a file can be checksummed in pieces. `Fnv1a32/64` and `Xxh32/64` (with a
  seed) are for hash tables and sharding, not security.
- `RandomBytes`, `RandomUInt32Below` and the rest use `getentropy` (`RtlGenRandom`
  on Windows) and fail if there are no random bytes.
- `crypto`: `AesGcmSeal`/`AesGcmOpen` (keys of 16, 24 or 32 bytes) and
  `ChaCha20Poly1305Seal`/`Open`. Open returns false and hands out nothing if the
  data, tag, additional data, nonce or key differ. Never use one nonce twice
  with a key. The AES here uses table lookups that depend on the key, so
  where an attacker may share the machine's cache, prefer ChaCha20-Poly1305.
  `ChaCha20Xor` and `Poly1305Mac` are there for the protocols that use the
  pieces.
- Public-key primitives in `crypto`: `X25519PublicKey`/`X25519Shared` (rejects
  low-order points), `Ed25519PublicKey`/`Ed25519Sign`/`Ed25519Verify` (rejects
  non-canonical `S >= L`), `P256PublicKey`/`P256Shared`/`EcdsaP256Sign`
  (deterministic RFC 6979) / `EcdsaP256Verify`, `P384PublicKey`/`EcdsaP384Verify`,
  and `RsaVerifyPkcs1`/`RsaVerifyPss`/`RsaSignPss` (`haSha256`, `haSha384`,
  `haSha512`).

MD5 and SHA-1 are here for the protocols that name them (the WebSocket
handshake, UUID versions 3 and 5, Git), not for anything new that needs
collision resistance. No plain hash is a password hash: use `Pbkdf2`.

## TLS 1.3 and HTTPS

Unit `nettls` implements TLS 1.3 (RFC 8446) in Pascal over `hashes` and
`crypto` — no OpenSSL or OS TLS library to link — with ASN.1 DER/PEM, X.509v3
certificate parsing, RFC 5280 chain validation, RFC 6125 SAN DNS wildcard and
IPv4 matching, self-signed and CA certificate generation, and system root CA
loading (`TlsSystemRoots`: `SSL_CERT_FILE`, POSIX PEM bundles on Linux and
macOS, and Windows' `ROOT` store through `crypt32.dll`). `nethttp` builds an
HTTP/1.1 and HTTPS client and HTTPS servers on top of it:

```pascal
uses sysutils, netloop, nettls, netrouter, nethttp;

{ an HTTPS client (verifies against TlsSystemRoots when Config is nil) }
var Res := Wait(HttpGet('https://example.com/'));
writeln(Res.Status, ' ', Length(Res.Body));

{ an HTTPS server on netloop (or HttpsServeAsync on netasync) }
var CertPem, KeyPem: string;
TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], CertPem, KeyPem);
var TlsCfg := TTlsServerConfig.Create;
TlsCfg.LoadPem(CertPem, KeyPem);

var Srv := TNetLoopServer.Create(2);
Srv.Listen('127.0.0.1', 8443);
HttpsServeLoop(Srv, TlsCfg, RouterHandler(R));
Srv.Run;
```

- **Cipher suites and groups:** `TLS_AES_128_GCM_SHA256`,
  `TLS_AES_256_GCM_SHA384` and `TLS_CHACHA20_POLY1305_SHA256`; `x25519` and
  `secp256r1` ECDHE (including `HelloRetryRequest`); `Ed25519`, `ECDSA`
  (P-256/P-384) and `RSA-PSS` authentication; SNI, ALPN, `NewSessionTicket` and
  `KeyUpdate`.
- **Streams and loops:** `TlsConnect` and `TlsAccept` return a `TTlsStream` on
  `netasync` (one task may read it while others write to it); `TlsEnableLoop` attaches a `TTlsLoopCodec` (`TLoopCodec`) to a
  `TNetLoopServer` so `TLoopConn` callbacks read and write plaintext.
- **HTTP/HTTPS client:** `HttpGet`, `HttpPost` and `HttpRequest` support
  `http://` and `https://`, `Content-Length` and `Transfer-Encoding: chunked`
  responses, and redirects (`THttpClientOptions`).

## HTTP/2

Unit `nethttp2` is HTTP/2 (RFC 9113) with its header compression (RFC 7541),
in Pascal, over `netasync` (or, for servers, `netloop`) and `nettls`. A server
answers each request in a task of its own; a client has many requests at once
on one connection:

```pascal
uses sysutils, threading, netasync, nettls, nethttp2;

procedure Answer(S: THttp2Stream);
begin
  S.SendHeaders(200, [Http2Header('content-type', 'text/plain')]);
  S.Write('hello ' + S.Header(':path'), true);     { true: that is all }
end;

{ Http2ServeTlsAsync for https }
Wait(Http2ServeAsync(NetListen(8080, 128, true), @Answer));

{ a client (Http2ConnectTls for https), in a task }
C := await Http2Connect('127.0.0.1', 8080);
A := C.Request('GET', '/x', []);         { A.Status, A.Headers, A.Body }
C.Free;
```

- **Streams:** `Open` starts a request whose body is written, and whose answer
  is read, in pieces and at the same time (`Write`, `Read`, `SendTrailers`,
  `Trailers`). `Write` waits while the peer does not read, and one slow
  request does not hold up the others.
- **Ends:** `Cancel`, a deadline or a lost connection ends a request on both
  sides: the handler's task is cancelled, and a use of the stream raises
  `EHttp2StreamError` with the reason. `Shutdown` lets the open requests
  finish first.
- **Whatever carries it:** a `THttp2Stream` is a `THttpStream` (unit `httpstream`),
  which has all of this and nothing of HTTP/2: code that takes one, as
  `TGrpcServer.Answer` does, also works with a stream of another kind. Its
  errors are `EHttpStreamBroken` (`EHttp2StreamError` is the same class), whose
  `Why` says what happened (`hbCancelled`, `hbRefused`) without the codes of HTTP/2.
- **Limits** are in `Http2Settings`: requests at once, window and header
  sizes, idle and stall times, and how many resets or empty frames a peer
  may send before the connection is closed.
- **The engine alone:** `THttp2Engine` is the protocol without sockets: bytes
  in, events and bytes out.
- **On `netloop`** a server has callbacks instead of tasks:
  `Http2ServeLoop(Srv, Events)` calls `OnHeaders`, `OnData`, `OnEnd`, `OnSent`
  (room to write more) and `OnClose` with a `THttp2LoopStream`.
- **With `nethttp`:** both its engines serve the same handlers and routers
  over HTTP/1.1 and HTTP/2 on one port. Over TLS a client
  chooses it when `AlpnProtocols` is `['h2', 'http/1.1']`; without TLS it
  starts with it (`curl --http2-prior-knowledge`; `HttpLimits.Http2 := false`
  turns that off). WebSockets and `HttpRequest` stay on HTTP/1.1.
- Not supported: server push, priorities and `Upgrade: h2c`.

## gRPC

Unit `netgrpc` has gRPC servers and clients, over `nethttp2`. The messages and the
service are described in a `.proto` file:

```proto
syntax = "proto3";
package greet;

message HelloRequest { string name = 1; }
message HelloReply { string text = 1; }

service Greeter {
  rpc SayHello(HelloRequest) returns (HelloReply);
  rpc Chat(stream HelloRequest) returns (stream HelloReply);
}
```

[`p3proto`](#protocol-buffers) writes a class for the server, whose methods the program
overrides, and one for the client:

```pascal
uses threading, netasync, netgrpc, greet_pb;

type
  TMyGreeter = class(TGreeterServer)
    function SayHello(ACall: TGrpcServerCall; ARequest: THelloRequest;
                      AReply: THelloReply): async; override;
    function Chat(AStream: TGreeter_ChatServerStream): async; override;
  end;

function TMyGreeter.SayHello(ACall: TGrpcServerCall; ARequest: THelloRequest;
                             AReply: THelloReply): async;
begin
  if ARequest.Name = '' then
    raise EGrpcError.Create(gsInvalidArgument, 'who are you?');
  AReply.Text := 'hello ' + ARequest.Name;
end;

function TMyGreeter.Chat(AStream: TGreeter_ChatServerStream): async;
var
  Q: THelloRequest owned;
  A: THelloReply owned;
begin
  Q := THelloRequest.Create;
  A := THelloReply.Create;
  while AStream.Receive(Q) do          { until the client sends no more }
  begin
    A.Text := 'hello ' + Q.Name;
    AStream.Send(A);
  end;
end;

Greeter := TMyGreeter.Create;
Server := TGrpcServer.Create;
Greeter.Register(Server);
Wait(Server.Serve(NetListen(50051, 128, true)));     { ServeTls with TLS }

{ a client; CreateTls with TLS }
Channel := TGrpcChannel.Create('127.0.0.1', 50051);
Client := TGreeterClient.Create(Channel);
Client.SayHello(Q, A);                 { waits for the answer }
S := Client.Chat;                      { S.Send, S.CloseSend, S.Receive; free it }
```

Each call runs its method in a task of its own. One that the program does not
override ends with `gsUnimplemented`. [`examples/grpc`](examples/grpc/README.md) has a
method of each of the four kinds.

- **Errors:** a call that does not end well raises `EGrpcError`, with one of gRPC's
  17 status codes (`gsNotFound`), a text and, if there are, details (a
  `google.rpc.Status`). What a handler raises as `EGrpcError` is raised again at the
  client; the text of any other exception stays on the server (`OnError`), and the
  client gets `gsUnknown`.
- **A channel** connects at its first call, and again when the connection was lost.
  Any number of tasks and threads may call through it at once, on one connection.
- **Limits:** a message of more than `MaxReceiveBytes` (4 MB, if nothing else is
  said) ends its call with `gsResourceExhausted`, at both ends.
- `TGrpcServer.Answer` answers one `THttpStream`: a server of `nethttp2` can answer gRPC
  calls among other requests.
- **Without a `.proto` file:** `Server.Add('/greet.Greeter/SayHello', @Handler)` and
  `Channel.Call(Path, Request, Reply)`, with messages or with any bytes in a string. A
  handler gets the call, and a stream is one that has more messages than one each way:
  `Receive` gives the next one, or `False` after the last. `Send` waits while the
  other end does not read.

  ```pascal
  while Call.Receive(Q) do            { a handler: an answer to each request }
    Call.Send(AnswerTo(Q));

  K := Channel.Open('/chat.Chat/Talk', GrpcOptions(5000));    { a client: 5 seconds }
  K.Send(Q);
  K.CloseSend;
  while K.Receive(A) do Show(A);      { raises the server's error, if there is one }
  K.Free;                             { cancels the call if it is not over }
  ```
- **Deadlines and cancelling:** `GrpcOptions(Ms)` is the time for all of the call. Both
  ends end it with `gsDeadlineExceeded` when that is over, and with `gsCancelled` when
  either gives it up; the handler's task is cancelled then, whatever it waits for. A
  handler that makes calls passes on the time that is left:
  `GrpcOptions(Call.TimeLeft)`.
- **Metadata:** `Options.Add('x-token', 'abc')` at the client, `Call.Metadata('x-token')`
  in the handler, which has `SetHeader` and `SetTrailer` for the way back. The value of
  a name that ends in `-bin` may be any bytes.
- **For all calls:** `Around` of a server runs in place of each handler (authentication,
  logs); `OnStart` and `OnEnd` of a channel see each call begin and end.
- **Compression:** messages that come compressed with gzip are taken, and may not be
  larger than `MaxReceiveBytes` when they are expanded. `Compress` of a server or a
  channel sends them so, when that is smaller.
- **Health:** `TGrpcHealth` (unit `grpchealth`) is the standard service
  `grpc.health.v1.Health`, by which load balancers and Kubernetes ask whether a server
  can take calls: `Health.Register(Server)`, then `Health.SetStatus(Greeter_Service, true)`.
- Not supported: gRPC-Web, load balancing, retries and server reflection.

## WebSockets

Unit `netws` adds WebSockets (RFC 6455) to `nethttp`'s two engines, and
has a client:

```pascal
uses sysutils, netasync, netrouter, nethttp, netws;

{ the async engine: the session runs in its connection's task }
r.Get('/echo', procedure(C: THttpContext; R: TRouteContext) =>
  WsAccept(C, procedure(Ws: TWebSocket) => begin
    var M: TWsMessage;
    while Ws.Receive(M) do       { parks the task until a message comes }
      Ws.Send(M);
  end));

{ the loop engine: callbacks on the loop's thread }
var E: TWsEvents;
E.OnMessage := procedure(Ws: TWebSocket; const M: TWsMessage) => Ws.Send(M);
r.Get('/echo', procedure(C: THttpContext; R: TRouteContext) => WsAcceptLoop(C, E));

{ a client (ws:// or wss://): await WsConnect(...) in a task, Wait(...) elsewhere }
Ws := Wait(WsConnect('ws://127.0.0.1:8080/echo'));
Ws.SendText('hello');
if Ws.Receive(M) then writeln(M.Data);
Ws.Close;
Ws.Free;
```

- **Handshake:** `WsAccept` and `WsAcceptLoop` check it. A request that
  isn't a WebSocket one gets 400 (426 for another version), and the call
  returns false. `WsIsUpgrade(C)` tells first. The server offers
  subprotocols in its order of preference (`'chat, superchat'`), and
  `Ws.Subprotocol` is the one chosen.
- **Messages** arrive whole: fragments are joined, and a text message must
  be valid UTF-8. Pings are answered. The size limit is
  `WsLimits.MaxMessageBytes` (16 MB).
- **Closing:** `Close(Code, Reason)` starts the closing handshake.
  `Receive` returns false when the connection is closing or closed, and
  `CloseCode` and `CloseReason` give the peer's. A protocol error closes
  with its code: 1002, 1007 or 1009.
- **Sending:** on the async engine, any task may send (one message at a
  time). On the loop engine, send only from the loop's own thread.
- Under it is `nethttp`'s upgrade hook, `C.Upgrade`, which hands a
  connection to another protocol after a 101. See
  `examples/wschat` for a chat room.
- **TLS (`wss://`):** `WsConnect('wss://...')` verifies against
  `TlsSystemRoots` (or an explicit `TTlsClientConfig`), and `WsAccept` /
  `WsAcceptLoop` serve `wss://` automatically when mounted on
  `HttpsServeAsync` / `HttpsServeLoop`.
- Not supported: extensions such as `permessage-deflate` compression.

## raylib

Unit `raylib` is [raylib](https://www.raylib.com) 6.2, the small library for
2D and 3D games (windows, input, drawing, textures, fonts, audio, models),
imported from `raylib.h` by `utils/gen-raylib.py`: every routine as a
`cdecl; external 'raylib'` declaration, the structs as records, the
enumerators as constants and the predefined colors as `TColor` constants, all
with raylib's names. raylib is not part of p3: install it (`brew install
raylib`, or a release from github.com/raysan5/raylib) and point the linker at
it with `"libraryPaths"` in `p3.json`; the program links with it
(`"libraries": ["raylib"]` or the `external 'raylib'` names do it by
themselves).

raylib passes its structs by value, so p3 passes and returns records to C by
value, as C does, on x86-64 (System V and Windows) and AArch64 (Linux and
Apple): a record of integers, reals, chars, pointers, `Boolean`s, arrays and
other such records can be a value parameter or the result of an `external`
routine, and `var` or `const` parameters are pointers as before.
Through a variable of a `cdecl` procedural type a record by value goes the
same way, whether the variable holds a C routine or a Pascal one.
A struct is `T<Name>` (`TVector2`, `TColor`, `TRectangle`, `TTexture2D`) and a
pointer to it `P<Name>`; `Boolean` is C's `bool`:

```pascal
uses raylib;

var
  Ball: TVector2;
begin
  InitWindow(800, 450, 'hello');
  SetTargetFPS(60);
  Ball.x := 400; Ball.y := 225;
  while not WindowShouldClose do
  begin
    if IsKeyDown(KEY_RIGHT) then Ball.x := Ball.x + 4;
    BeginDrawing;
    ClearBackground(RAYWHITE);
    DrawCircleV(Ball, 20, MAROON);
    DrawText(TextFormat('x = %.0f', Ball.x), 10, 10, 20, DARKGRAY);
    EndDrawing;
  end;
  CloseWindow;
end.
```

The unit's header comment lists the mapping (a `PChar` parameter takes a
literal or `PChar(S)`, an array pointer is the pointer type of its element,
the one struct a routine changes is a `var` parameter, callbacks are bare
routine names) and what is left out (`SetTraceLogCallback`, raymath, rlgl).
[`examples/asteroids`](examples/asteroids/README.md) is a complete game with it
(a README on running it, and on how it uses the binding).

## ODBC

Unit `odbc` is ODBC 3.x, imported from the specification: the driver manager's
routines as `external 'odbc'` declarations, like the `sqlite3` and `libpq`
units. It links with unixODBC on Linux and macOS (`-lodbc`; on macOS from
Homebrew, `brew install unixodbc`, with `-L/opt/homebrew/lib` or
`"libraryDirs"` in `p3.json`; iODBC is not supported) and with `odbc32.dll`
on Windows, where the driver maps the name by itself. Debian and Ubuntu need
`unixodbc-dev` to link; the drivers (`libsqliteodbc`, `odbc-postgresql`, the
Microsoft ones, ...) are installed and registered the usual way.

All the text routines are the `W` ones, whose `SQLWCHAR` is a UTF-16 `word`:
on Windows the narrow ones are not UTF-8. `OdbcToWide` and `OdbcFromWide`
convert a string, and these take and give strings: `OdbcDriverConnect`,
`OdbcExecDirect`, `OdbcPrepare`, `OdbcColumnName`, `OdbcGetString` (a value
of any length) and `OdbcDiag` (the diagnostic records as `[SQLSTATE] message`
lines). `SQLLEN` and the indicators are 64 bits.

```pascal
uses odbc;
var
  env, dbc, stmt: SQLHANDLE;
  conn, id: string;
  isNull: boolean;
begin
  SQLAllocHandle(SQL_HANDLE_ENV, nil, env);
  SQLSetEnvAttrInt(env, SQL_ATTR_ODBC_VERSION, SQL_OV_ODBC3, 0);
  SQLAllocHandle(SQL_HANDLE_DBC, env, dbc);
  if not SQL_SUCCEEDED(OdbcDriverConnect(dbc, 'DSN=sales;UID=me;PWD=secret', conn)) then
    writeln(OdbcDiag(SQL_HANDLE_DBC, dbc))
  else
  begin
    SQLAllocHandle(SQL_HANDLE_STMT, dbc, stmt);
    OdbcExecDirect(stmt, 'select name from customer');
    while SQLFetch(stmt) = SQL_SUCCESS do
    begin
      OdbcGetString(stmt, 1, id, isNull);
      writeln(id);
    end;
  end;
end.
```

The calls block the calling thread. Binding parameters and result columns
(`SQLBindParameter`, `SQLBindCol`, `SQLGetData`) take pointers, in `unsafe`
blocks, and the buffers have to live as long as the statement uses them; the
tests (`tests/run/rtl-odbc.pas` against the driver manager alone, and
`rtl-odbc-sqlite.pas` with SQLite's driver) show both ways.

## Repository layout

| Path | Contents |
| --- | --- |
| `src/`, `include/` | the C++ compiler (lexer, parser, sema, codegen, driver) |
| `selfhost/` | the self-hosted compiler, written in Pascal |
| `runtime/`, `rtl/` | the C runtime and the Pascal unit library |
| `tests/`, `bench/` | lit tests and benchmarks |
| `examples/` | example projects built with the self-hosted compiler |
| `editors/vscode/` | the VS Code extension ([README](editors/vscode/README.md)) |
| `src/lsp/`, `tools/lsp/` | the language server, p3-lsp ([docs/lsp.md](docs/lsp.md)) |
| `utils/`, `tools/` | helper scripts |
| `docs/` | documentation: [building](docs/build.md), [compiler parameters and directives](docs/compiler-params-and-directives.md), [editor integration](docs/integration.md), [profiling](docs/profiling.md) |

## Compiler parameters and directives

The full list of [compiler directives](docs/compiler-params-and-directives.md#compiler-directives)
and [compiler parameters](docs/compiler-params-and-directives.md#compiler-parameters)
is in [docs/compiler-params-and-directives.md](docs/compiler-params-and-directives.md).

## The project file (p3.json)

A project file holds settings for compiling a project's programs and units
(mode, unit and library paths, defines, libraries, optimization, debug info,
target, warnings, checks) and its main program and output. It is one JSON
object; its paths are relative to its own directory. It is parsed in
`selfhost/pcproject.pas` (a port of `src/driver/Project.cpp`, same
diagnostics).

It is looked for in the input file's directory (the current directory without
an input file) and its parents; `--project=<file>` names one explicitly, and
`--no-project` ignores project files altogether (recommended when compiling
untrusted files inside shared directories, since `p3.json` can configure
`generators`, `libraries`, and paths). The command line wins over
the project in value settings (`mode`, `output`, `optimize`, `target`, `cpu`,
`errorLimit`); the boolean flags combine — the project can turn on
`debug`/`separateUnits`/warnings-as-errors just as `-g`/`--fseparate-units`/
`--Werror` can, and it can turn off checks just as `--fno-range-checks` can.

| Setting | Meaning | Default when absent |
| --- | --- | --- |
| `formatVersion` | the version of this file's format (see below), an integer | 1 |
| `name`, `version`, `description` | for people and tools; not used by p3 (`version` is the project's own) | — |
| `main` | the main program to build when p3 runs with no input file | — (an error then) |
| `output` | where the executable goes for a `main` build (parent directories are created) | the input name |
| `mode` | `"iso"`, `"tp"`, `"objfpc"` or `"delphi"` (`objfpc`, with a part of Delphi mode) | `iso` |
| `params` | command line options, in one string, read as if they came after the command line's (below) | — |
| `optimize` | optimization level, an integer from 0 to 3 | 0 |
| `errorLimit` | stop after this many errors; 0 means no limit | 20 |
| `debug` | generate debug information | false |
| `debugFormat` | `"dwarf"` or `"codeview"` (like `--debug-format`: Windows targets, implies `debug`, and the executable gets a `<program>.pdb`; from macOS or Linux this needs `clang` and `lld`) | `dwarf` |
| `verbose` | report on the compilation (like `--verbose`): `true` or `"text"`, or `"json"` | false |
| `tests` | files and directories with the project's unit tests, which `p3 test` runs when it is given none | none |
| `benches` | files and directories with the project's benchmarks, which `p3 bench` runs when it is given none | none |
| `separateUnits` | link separately compiled units (like `--fseparate-units`) | false |
| `wholeProgram` | with `separateUnits`, optimize the units as part of the program (like `--fwhole-program`) | false |
| `incremental` | with `separateUnits`, compile the units whose object is missing or out of date before linking (like `--fincremental`) | false |
| `unitPaths` | array of directories added to the unit search path (like `-I`) | — |
| `defines` | array of symbols defined for conditional compilation (like `-d`): `"NAME"`, or `"NAME=value"` with a value for `{$if}` | — |
| `libraryPaths` | array of directories added to the linker's search path (like `-L`) | — |
| `libraries` | array of libraries to link with (like `-l`) | — |
| `generators` | array of source generator programs (like `--generator`) | — |
| `generatedDir` | where the generators' code goes (like `--generated-dir`) | `gen` |
| `generatorTimeout` | seconds a generator may run, 1 to 86400 | 30 |
| `target` | the target triple | host |
| `cpu` | the target CPU (like `-mcpu`) | generic |
| `features` | target features (like `-mattr`), e.g. `"+avx2,-sse4.2"` | — |
| `warnings` | object: `asErrors`, `unusedVariable`, `deprecated` | all `true` |
| `checks` | object: `range`, `overflow` | all `true` |
| `safety` | object: `safe` (`"standard"`, `"checked"`, or `"verified"`) | `"standard"` |
| `tasks` | array of objects, each a `name` and any of the settings above: see Tasks below | — |

A duplicate setting is an error; an unknown one is warned about and ignored.

`formatVersion` says which format the file is written in. The format is 1
today, and a file without the setting is read as 1. The number goes up only
when an existing file would be read differently; a p3 that finds a number
newer than the one it reads stops with an error instead of guessing. It is a
setting of the file, not of a task. `p3 init` writes it. (p3 releases from
before it existed warn that it is unknown and carry on.)

Example (`examples/httploopserver/p3.json`):

```json
{
  "name": "httploopserver",
  "version": "0.1.0",
  "description": "An HTTP/1.1 server on a single-threaded poll() event loop (non-blocking sockets, keep-alive) routed by netrouter",
  "main": "src/httploopserver.pas",
  "output": "bin/httploopserver",
  "mode": "objfpc",
  "unitPaths": ["src/lib"],
  "optimize": 2
}
```

`params` gives any option that has no setting of its own:

```json
{
  "main": "src/app.pas",
  "tasks": [
    { "name": "profile", "optimize": 2, "debug": true,
      "params": "--fno-omit-frame-pointer" }
  ]
}
```

Options are separated by blanks; quotes keep them (`"-I 'my units'"`). Because
they come last, an option in `params` wins over the same one on the command
line, unlike the other settings. A task's `params` replaces the project's.
Paths in it are relative to the current directory, not to the project file.
`--project`, `--task` and `--no-project` are not allowed, and the string is
limited to 255 characters. The editor's analysis (the language server) does
not read it.

### Starting a project: `p3 init`

`p3 init [<name>] [--mode=iso|tp|objfpc]` writes a new project: a `p3.json`
(with `dev` and `release` [tasks](#tasks)), `src/<name>.pas`, an empty
`src/lib/` for units (kept in git by a `.gitkeep`) and a `.gitignore` for
what the build writes (`bin/`, `gen/`, `*.o`, `*.p3i`, `*.dSYM/`). The mode
is `objfpc` unless `--mode` says otherwise.

```
$ p3 init hello          # in the new directory hello/
$ cd hello && p3         # builds bin/hello
$ bin/hello
Hello from hello
```

With a name it makes the directory `<name>`; without one (or with `.`) it
works in the current directory, named after it (lowercase, with anything but
letters and digits turned into `_`: `My-Tool` is `my_tool`). A name is a
Pascal identifier: letters, digits and `_`, not starting with a digit, and
not a reserved word (of any mode). It writes nothing over what is there: if any
of its files exists it stops, with none written. There are no shell
commands in it, so it works the same on Windows.

### Formatting source: `p3 fmt`

`p3 fmt [--check] [--stdout] [--indent=N] <file|directory|->...` reformats
Pascal source in place: indentation by structure (`begin`/`end`, `try`,
`case`, `repeat`, records, classes and their visibility sections,
`var`/`const`/`type` sections, nested routines, `unsafe`/`checked`
blocks), and spaces around operators and after commas and colons. It keeps
your line breaks (it does not wrap or join lines), your comments, strings
and `{$...}` directives (a directive line keeps its indentation, and the text
of every `{$IFDEF}` branch is formatted), and leaves `asm` blocks as written.
An argument that continues under an open parenthesis, or a continued
expression, keeps the alignment you gave it when it is to the right of the
line that began it. Letter case is not changed. Formatting formatted text
changes nothing.

A directory is searched for `.pas`, `.pp`, `.p`, `.lpr` and `.dpr` files
(not in hidden directories). `--check` writes nothing: it lists the files that
would change and exits with 1 if there are any. `--stdout` (and `-`, which
reads the standard input) writes the result to the standard output, which is
what an editor's format-on-save uses. `--indent=N` sets the spaces per level
(default 2). Before a file is written the formatter checks that the new text
has the tokens and comments of the old; if not (an unterminated comment, say)
it leaves the file alone and reports it.

### Separately compiled units and `.p3i` files

`p3 -c unit.pas` compiles a unit to `unit.o` and leaves `unit.p3i` beside it
(and beside the source): the unit's interface text, with a header of comment
lines. A program built with `-fseparate-units` (or `separateUnits` in
`p3.json`) links the objects and reads the `.p3i` of each unit instead of
parsing its implementation. The header says:

- `// interface <hash>`: the hash of the interface without comments and
  spacing. The `.p3i` stands in for the source as long as that is still the
  source's interface: a change of the *implementation* leaves it valid (and so
  the `.p3i` files of the units that use the unit). A unit with generic
  declarations is always read from its source.
- `// dep <unit> <fingerprint>`: every unit it was compiled against. A unit's
  fingerprint is `i:` and its interface hash, so an implementation change of
  the unit does not change it; or `f:` and the hash of its whole source, for
  a unit with generics or `compiletime` functions (whose bodies are used by
  what depends on them) or without a current `.p3i`.
- `// eff <key> <mask>`: what a routine of the interface may change of the
  strings and dynamic arrays a caller holds (`1` a string, `2` a dynamic array,
  `4` anything else; routines that may change anything have no line). A program
  that reads the `.p3i` has no bodies, and without this a call such as
  `Compare(Items[I].Name, S)` into the unit must keep the string alive for the
  call (a count taken and released). The unit's fingerprint includes these
  lines: when an implementation change changes one, the units that use it are
  compiled again.
- `// embed <hash> <path>`: every file that `Embed` read while compiling it,
  the units it uses included. A unit with one is always read from its source.
- `// object <hash>`: the hash of the source and of everything that makes
  another object (the compiler's version, mode, safety level, optimization
  level, debug information, target, CPU, features, checks, `-d` symbols).

`p3 -c` of a unit whose object exists and matches all of that **writes
nothing**: its object (and its time) stay as they are, so what links it, or a
build tool that compares times, does not redo anything. After a change of a
unit's implementation only that unit is compiled again; a change of its
interface also recompiles the units that use it, and changing a flag
recompiles them all. A unit with `{$I file}` is never skipped (the stamps do not
see the included file), nor is one compiled with source generators. A compile that fails leaves the
object and its stamp as they were.

**`--fincremental`** (or `"incremental": true` in `p3.json`), with
`-fseparate-units`, does the whole build: before linking, the program compiles
the units whose object is missing or out of date, and those that the units'
implementations use, by running `p3 -c` on each with the program's options
(the ones that leave an object alone leave it alone), then links. After
editing one unit, `p3 --fincremental main.pas` compiles that unit (and those
whose interface it changed) and links; a unit that does not compile stops the
build. Units that do not use each other are compiled at the same time, one per
processor (with source generators, one at a time). The units of p3's library
are not built: they come precompiled.

### Profiling: `p3 profile`

```sh
p3 profile [--profiler=samply|perf] [--save=FILE] [options] [file] [-- args]
```

Builds the program (the project's `main` without a file) as
`<program>.profile`, with debug information, frame pointers and `-O2` unless a
level is given, and runs it under [samply](https://github.com/mstange/samply),
or on Linux `perf` when samply is not installed. See
[docs/profiling.md](docs/profiling.md).

### Unit tests: `p3 test`

A test is a procedure without parameters, in the interface of a unit, marked
`[Test]`. It fails by calling `Fail` or one of the `Check` routines of the
`testing` unit (`Check`, `CheckEquals` for integers, strings and floats), or
by raising an exception; otherwise it passes.

```pascal
unit calctests;
interface
uses testing, calc;
procedure AddWorks;
implementation
[Test]
procedure AddWorks;
begin
  CheckEquals(5, Add(2, 3));
end;
end.
```

```
p3 test [--list] [--filter=TEXT] [--json] [--coverage] [--leaks] [-I dir]... [<file|directory>...]
```

For each unit with tests, `p3 test` makes a small runner program in memory
(one per unit, so that names of different units cannot clash), compiles it with
the settings of the project file (`--mode=objfpc` if it has none: the `testing`
unit needs exceptions) and runs it. It writes a line for each test and a
summary, and exits with status 1 if a test failed or a unit does not compile:

```
ok    calctests.AddWorks
FAIL  calctests.AddIsWrong: expected 6 but got 5 (sum)
p3 test: 1 passed, 1 failed
```

Without files, it runs the `"tests"` of the project file. `--list` lists the
tests without running them, `--filter` runs those whose name (`Unit.Procedure`)
has the text in it, and `--json` writes one JSON object (the tests with their
file and line, status and message) for tools. The self-hosted compiler does the
same.

`--leaks` makes a test that passes but leaves blocks allocated (`New`, `GetMem`,
objects) fail, with how many (`leaked 2 block(s), 48 bytes`); a test that
failed keeps its own message. The runner is built with `{$heapstats on}`, so
the check costs what the counters cost. What a test keeps on purpose (state a
unit makes on first use) is marked in it with `RegisterExpectedMemoryLeak`.
Strings and dynamic arrays are not counted, so they never fail a test.

`--coverage` adds what the tests did not run:

```
p3 test: 4 passed, 0 failed

coverage: 6 of 8 lines run (75%)
  src/cart.pas  75% (6 of 8)
    never called: Discount (line 6)
  src/stock.pas  not used by any test
```

For each source file it gives the lines of routines that ran, the ranges that
did not (`not run: 28, 51-54`) and the routines never called, including ones
that nothing refers to. The files that hold tests and the units that come with
p3 are left out. With a project file, units under its `"unitPaths"` and next to
its `"main"` that no test uses are listed too (they are not in the totals).
With `--json` the same is in `"coverage"`.

It counts lines, not branches: a line with `if a then b else c` is run when any
of it is. For this the runners are built without optimization, with debug
information. A runner that is killed (not one that stops with `halt` or a
runtime error) records nothing. A generic that nothing specializes has no code,
so it is not listed.

### Benchmarks: `p3 bench`

A benchmark is a procedure without parameters, in the interface of a unit,
marked `[Bench]`. One call is one operation; `p3 bench` decides how many calls
to make. Setup goes in the unit's `initialization`, which is not timed.

```pascal
unit parsebench;
{$H+}
interface
uses benchmarking, parse;
procedure ParseSmall;
implementation

var
  Input: string;

[Bench]
procedure ParseSmall;
begin
  Keep(Parse(Input));
end;

initialization
  Input := MakeSmallInput;
end.
```

```
p3 bench [--list] [--filter=TEXT] [--json] [--time=SECONDS] [--count=N]
         [--save=FILE] [--compare=FILE] [--fail-above=PERCENT]
         [-O level] [-I dir]... [<file|directory>...]
```

```
$ p3 bench
bench                      time/op     spread  allocs/op       B/op
parsebench.ParseSmall       182 ns    +/-1.2%          2         96
parsebench.ParseLarge      4.31 ms    +/-0.8%       1204     981344
```

It takes `--count` samples (10) over `--time` seconds (1) for each benchmark,
spread over up to ten launches of the program (the unit's `initialization`
runs in each), and reports the **median** time of a call, with the spread of the samples (the
median absolute deviation, in percent). Without files it runs the `"benches"`
of the project file. As `p3 test` does, it makes one runner program per unit,
built with the project's settings, but at `-O2` unless `-O` says otherwise.
The self-hosted compiler does the same.

**Allocations.** `allocs/op` and `B/op` are the blocks and bytes the runtime
hands out in one call: `New`, `GetMem`, objects, reallocations, strings,
dynamic arrays, closures, tasks and generators. A block taken from the
runtime's free lists counts too. What C libraries allocate does not. They are
counted in calls of their own, after the timed ones.

**Keep the optimizer honest.** At `-O2`, work whose result nobody uses is
removed, and work on constants is done when compiling; either gives a
benchmark that measures nothing. Say that a result is used with `Keep(x)`,
and hide a constant input with `Opaque(x)`:

```pascal
Keep(Sqrt(Opaque(2.0)));
```

A call of the procedure itself costs a nanosecond or so, which counts in the
time: put a loop inside a benchmark of something that small.

**Sizes.** A procedure with one integer parameter is run once for each size
its attribute lists (integer literals), as `name/size`:

```pascal
[Bench(100, 10000)]
procedure SortRandom(n: Integer);
```

Setup that depends on the size can be kept between calls (make the data when
`n` changes, then work on a copy).

**Where does a benchmark spend its time?** `p3 profile --bench=NAME` builds
the program of that one benchmark, runs it for 5 seconds (`--time`) under the
[profiler](docs/profiling.md), and takes the same files or `"benches"`.
`NAME` is the benchmark's name, or a part that only one has.

**Did my change help?** Save the times before it, and compare after it:

```
$ p3 bench --save=before.json
  ... change the code ...
$ p3 bench --compare=before.json
bench                       before        now    allocs/op  change
parsebench.ParseSmall       182 ns     151 ns       2 -> 1  -17.0%
parsebench.ParseLarge      4.31 ms    4.33 ms         1204  ~ (within noise)
```

A difference is called noise when a
[Mann-Whitney U test](https://en.wikipedia.org/wiki/Mann%E2%80%93Whitney_U_test)
on the samples of the two runs does not find it at the 5% level, or when it is
under 2%. With fewer than four samples (`--count`), where the test can never
say yes, the rule is three times the larger spread of the two, or 2%. `--fail-above=P` exits with status 1 if a benchmark is more than
P percent slower, beyond the noise. Compare runs made on the same machine;
timings of shared CI runners vary too much for this.

### Reporting on a compilation: `--verbose`

`p3 --verbose` (also `"verbose": true` in `p3.json`, or in a task) prints on
the standard error, after the compilation, how many source files and lines
it read, the warnings and errors, and where the program turns safety checks
off or on: each `unsafe` block and `unsafe(...)` expression, each `unchecked`
and `checked` one, with file, line and column. It also lists every
[`asm` block](#inline-assembly-asm), with its routine, its syntax and the
registers it changes, and each routine whose body is one, with those it uses. `--verbose=json` (or
`"verbose": "json"`) prints the same as a JSON object on one line, for tools.
The report is given also when the compilation fails.

```
$ p3 --verbose app.pas
p3: report: ok, 1 file, 15 lines, 0 warnings, 0 errors
p3:   app.pas: 15 lines
p3: unsafe: 1 block, 1 expression
p3:   app.pas:5:3: unsafe block
p3:   app.pas:13:8: unsafe expression
...
p3: asm: 1 block
p3:   app.pas:21:3: asm block in 'AddNumbers': x86-64, AT&T, changes EAX
...
```

### What a build relied on: `--report-unsafe`

`p3 --report-unsafe` (or `--report-unsafe=json`) prints on the standard error
every place the program leaves the language's safety net: `unsafe` and
`unchecked` regions, escape-hatch constructs used outside `unsafe` (pointer
arithmetic, an untyped `@`, `absolute`, `GetMem`, ...), `external`
declarations, `asm` blocks, and `{$R-}` / `{$Q-}`, with the `--safe` level and whether the
range and overflow checks are on. The JSON has totals by kind, so CI can fail
when one grows. `--report-unsafe-exclude=rtl/` leaves out files by path, and
`"reportUnsafe": true` in `p3.json` turns the report on. See
[docs/threat-model.md](docs/threat-model.md).

```
$ p3 --report-unsafe app.pas
p3: unsafe report: 3 entries (safe=standard, range checks on, overflow checks on, memtracking auto)
p3:   app.pas:7:3: range-off: range checks off ({$R-})
p3:   app.pas:12:3: unsafe: unsafe block
p3:   app.pas:15:10: escape: unchecked pointer arithmetic outside 'unsafe'
p3: totals: unsafe 1, unchecked 0, escape 1, external 0, range-off 1, overflow-off 0, pointermath-unchecked 0, memtracking-off 0, asm 0
```

### Tasks

A task is a named set of settings over the project's own: `p3 task dev`
(or `p3 --task=dev`) builds with the project file's settings and then the
settings of the task whose `"name"` is `dev`. A setting the task does not
mention stays as the project has it; one it gives replaces the project's, and
that includes the lists (`defines`, `unitPaths`, `libraryPaths`, `libraries`,
`generators`: the task's list is the whole list, not an addition). Inside
`warnings`, `checks` and `safety` the task's keys go over the project's one by
one. A task has no `tasks` of its own.

```json
{
  "name": "pg",
  "main": "src/pg.pas",
  "output": "bin/pg",
  "mode": "objfpc",
  "libraryPaths": ["/opt/homebrew/opt/libpq/lib"],
  "tasks": [
    { "name": "dev", "optimize": 0, "debug": true },
    { "name": "release", "optimize": 2, "output": "bin/pg-release",
      "defines": ["RELEASE"] }
  ]
}
```

`p3 task release` writes `bin/pg-release`; `p3` alone ignores the tasks, and
the command line still wins over a task as it does over the project
(`p3 task release -o /tmp/pg`, `p3 task dev --check`). The task name is the
first argument, or follows options of the `--name=value` form (for example
`p3 -fdiagnostics-color=never task dev`); `--task=<name>` can go anywhere.
It is an error when the project file has no such task, when there is no
project file, and with `--no-project`. A task needs a `name`, which must be
unique; its settings are checked like the project's (messages name them
`tasks[dev].optimize`), and the tasks you do not run are checked too.

## License

p3 (both compilers, the runtime and the unit library) is licensed under the
[Apache License 2.0 with LLVM Exceptions](LICENSE), LLVM's own license
(SPDX: `Apache-2.0 WITH LLVM-exception`). The exception means that programs
you compile with p3 may be distributed under terms of your choice without
p3's license notices, although they contain parts of its runtime and unit
library.

Some material has other terms, listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). **Windows programs that
wait on sockets contain wepoll and must carry its notice.** Versions of p3
published before this change were under the GNU GPL version 2.
