# `p3 verify` (experimental)

Proves that a routine cannot fail a check, for every input, without running
it. It asks an SMT solver, [z3](https://github.com/Z3Prover/z3) or
[cvc5](https://cvc5.github.io/), which you install yourself.

```
p3 verify bank.pas
```

```
bank.pas:8:1: failed   Withdraw: ensures (line 5)
    when Balance = 1, Amount = 1
bank.pas:10: proved   Mid (5 checks)
bank.pas:20:17: failed   BadMid: overflow in '+'
    when lo = 1073741824, hi = 1073741824
bank.pas:42: unknown  Pick: a 'with' statement (line 44)
assumed: parameters and globals start with values of their types
p3 verify: 1 proved, 2 failed, 1 unknown
```

## What is checked

Integer overflow, division and `mod` by zero, values out of a type's range,
`Assert`, and each `ensures` where the `requires` hold (see
[contracts.md](contracts.md)). The rules about Pascal it relies on are in
[verification-semantics.md](verification-semantics.md).

| Result | Meaning |
|---|---|
| `proved` | no input makes a check fail, given what is listed under `assumed` |
| `failed` | the solver found values that do; they are shown |
| `unknown` | nothing was proved: a construct that is not supported yet (named), or the solver gave up |

A routine without `requires` is checked for every value of its parameters, so
`n + 1` is reported: add a `requires` saying what callers pass.

## What it understands so far

Numbers, Booleans, characters and enumerations, [arrays](#arrays),
[records and strings](#records-and-strings) of them, and local [objects](#objects); `:=`, `if`, `case` (on an integer), `Exit`, `Inc`,
`Dec`, `Abs`, `Sqr`, `Odd`, `Ord`, `Chr`, `Succ`, `Pred`, `Assert`; `and`, `or`,
`xor`, `not`, `shl` and `shr` of integers, `Double` arithmetic and comparisons (IEEE 754, with `Abs`, `Sqr` and `Sqrt`; not `Single`), and typecasts between integer types
(which wrap) and to subranges and enumerations (not checked, cut to the host type); `requires`,
`ensures`, `old`, `modifies`; calls of procedures and functions; `while`,
`repeat` and `for`, `Break` and `Continue`. Anything else makes its routine `unknown`; nothing is
skipped silently. That includes an operator mixing a `QWord` with a signed
number, which compiled code does as unsigned.

## Calls

A call is not followed into the routine. Its `requires` must hold at the call;
then what it may change is forgotten and its `ensures` are taken to be true.
So a routine is only as well known as its contract, and each contract relied
on is listed under `assumed` (it is proved where its own routine is).

A routine without a `modifies` clause may change any global. With one, it
changes only those named (and its `var` parameters), which `verify` also
checks:

```pascal
procedure Count;
  modifies Total;
  requires Total < 100;
  ensures Total = old(Total) + 1;
```

A routine that changes no global says `modifies nothing`: without it, a caller
forgets every global at the call.

Not supported yet: methods, procedural values, a global passed as a `var`
argument, and calls inside contracts.

## Loops

A loop is not run. Its `invariant`s must hold when it is reached and after
each time round; beyond that, nothing is known of the variables it changes.
So say what the code after the loop needs:

```pascal
function Count(n: Integer): Integer;
  requires (n >= 0) and (n < 1000);
  ensures Result = n;
var i: Integer;
begin
  i := 0;
  while i < n do
  begin
    invariant (i >= 0) and (i <= n);   // also when the condition is false
    decreases n - i;                   // why it ends
    Inc(i);
  end;
  Result := i;
end;
```

In a `for` loop the invariant speaks of the counter's next value: before the
body, `s <= 100 * (i - 1)`; it need not hold past the last value.

Whether a routine ends is reported apart from whether a check can fail:

| | |
|---|---|
| `proved (7 checks); ends` | every `while` and `repeat` has a `decreases` that goes down |
| `proved (4 checks); may not end: ...` | no check fails, but a loop has no `decreases`, or the routine calls itself |

A routine that calls others ends only if they do, which is listed under
`assumed`.

## Operations on bits

`and`, `or`, `xor` and shifts by a variable are hard for a solver that also
reasons about numbers. It is first told only their bounds (`0 <= A and B <= A`
for numbers that are not negative, the range of the type for `shl`), which is
enough for an index such as `Look[Buf and 1023]`. What that does not prove is
asked again with their exact meaning, and only that answer can be `failed`.
`--emit-smt` shows the exact script, with the bounds in comments
(`; weaker: ...`).

## Arrays

An index out of range is one of the things looked for. A contract speaks of
all the elements with `forall` (see [contracts.md](contracts.md)). A binary
search, proved to find the key or to say truly that it is not there, and to
end:

```pascal
function Search(const A: array of Integer; Key: Integer): Integer;
  requires forall i in 0..High(A): forall j in i..High(A): A[i] <= A[j];
  ensures (Result >= 0) implies (A[Result] = Key);
  ensures (Result = -1) implies (forall i in 0..High(A): A[i] <> Key);
var lo, hi, mid: Integer;
begin
  lo := 0; hi := High(A);
  while lo <= hi do
  begin
    invariant (0 <= lo) and (hi <= High(A)) and (lo <= hi + 1);
    invariant forall i in 0..High(A):
      (A[i] = Key) implies ((lo <= i) and (i <= hi));
    decreases hi - lo + 1;
    mid := lo + (hi - lo) div 2;
    if A[mid] < Key then lo := mid + 1
    else if A[mid] > Key then hi := mid - 1
    else Exit(mid);
  end;
  Result := -1;
end;
```

With `hi := mid` it is reported: `decreases may not get smaller`.

Arrays are understood (static, open and dynamic), with `Length`, `Low`,
`High`, reading and assigning elements, and assigning a whole array. So are
arrays of up to three more static dimensions (`T.Look[k][i]`), their rows
(`Row := M[i]`, or a row as a `const` or value argument), and arrays that are
fields of a record. `FillChar` and `Move` are understood when they work on
whole elements of an array (write the size as `n * SizeOf(A[0])`), and
`FillChar(x, SizeOf(x), 0)` of any variable; past the end is a failed check
(rules M1 and M2 of [verification-semantics.md](verification-semantics.md)).
These make a routine `unknown`:

- writing an element of a dynamic array, or `SetLength`: another variable may
  be the same array;
- passing a global array by `var`, or by `const` to a routine that may change
  it (one with no `modifies` clause, or one that names it). Copy it into a
  local first;
- passing a static array as an open array when it does not start at 0;
- passing a row of an array of arrays by `var`.

A call forgets the contents of every dynamic array, and a loop those of the
arrays it writes: say what is kept in the contract or the `invariant`. A
solver can give up on a `forall`; that is `failed` or `unknown`, never
`proved`.

## Objects

A local variable of a class is followed when the class has only number, Boolean,
character or enumeration fields (no `Double`), no constructor, destructor or
`Free` of its own, and no interfaces. `x := T.Create` zeroes the fields,
`x := nil` and `x.Free` are tracked (`Free` leaves `x` pointing at the freed
object, as the compiled program does), and `x = nil` / `x <> nil` compare the
pointer. A field of a nil object is a failed check (`'x' is nil`), of a freed
one `'x' was freed`, and `Free` twice `'x' is freed twice`.

### Owned fields

An owned field of a class type (`Next: TNode owned`) may hold another local
object. `p3 verify` tracks who owns each object: giving an object a second
owner, an object owning itself (directly or through others: an ownership
cycle) and freeing an object that an owner holds are failed checks; assigning
an owned field frees what it held, and freeing an object frees what it owns.
This is the compile-time counterpart of the runtime errors for a second owner
and for a cycle (rule O10). An object variable that is made twice, or in a
loop, and then given to an owner is `unknown`, and so is giving an owned field
anything but a variable, `nil` or `move b.G`.

The variable must be local and have no other name: passing it to a call, returning it, storing it in a
field, capturing it or assigning it to another variable makes the routine
`unknown` ("assigning this to an object variable", ...). That is what makes it sound without a model of
the heap (rule O9 of [verification-semantics.md](verification-semantics.md)); owned
fields and cycles are not followed yet.

## Records and strings

The fields of a record are followed one by one: reading and assigning a field,
assigning a whole record, and passing a record to a call. Not the fields of a
record with variants, of an advanced record (one with methods or operators),
or that are themselves records, strings or dynamic arrays; a record with such
a field cannot be copied or passed. (A static array of numbers can be a field.) A function's record result can be verified where it is
made, but not used by a caller.

A string is its characters and its length: `s[i]`, `Length`, assigning a
string variable, a literal or a character, `s = ''`, and passing one to a
call. Joining, comparing and the string routines are not understood, and
neither is assigning a string to a shorter `string[n]`.

As for arrays, a global passed by `const` to a routine that may change it is
refused.

Some of the run-time library has contracts and is verified: the integer
functions of `math` (`p3 verify rtl/math.pas`), and `textAt` in `strutils`.

## Options

| | |
|---|---|
| `--checks-only` | look only for what can fail at run time: leave the `ensures` out |
| `--json` | the result as JSON |
| `--solver=PATH` | `z3` or `cvc5` (the one found on the `PATH`) |
| `--timeout=SECONDS` | for each check (5) |
| `--no-cache` | ask the solver again, keeping no answers |
| `--write-proofs=FILE` | write the checks that were proved, for [auditing](#auditing-the-proofs) |
| `--mode=MODE`, `-I dir` | as for compiling |

The exit status is 1 when a check failed or a file did not compile; `unknown`
alone is not a failure. In p3.json:

```json
{"verify": {"solver": "z3", "timeout": 10, "checksOnly": false}}
```

## Auditing the proofs

A proof is only as good as the rules it assumes about Pascal
([verification-semantics.md](verification-semantics.md)) and the encoder
that applies them. To test both against real runs, write down what was proved
and build with the audit:

```
p3 verify --write-proofs=proofs.txt prog.pas
p3 --audit-proofs=proofs.txt prog.pas -o prog
```

The build keeps every check (`-fno-check-elision`) and checks the contracts
(`--fcontracts`: a call that breaks a `requires` is the caller's fault, and
fails as a contract before any proof is blamed). A check that `p3 verify`
proved and that fails anyway stops the program with
`Runtime error: proof violated: integer overflow at prog.pas:12:7`. That is
a bug in the verifier, the encoder, or `verification-semantics.md`; report
it. Nothing is removed and the output of a correct program does not change.

`proofs.txt` has a line for each proved overflow, division, range and index
check: `<absolute path>:<line>:<column> <overflow|div|range|index>`. A proof
of an `ensures` is not in it. `utils/random-programs.py --audit` does this
for random programs, with both compilers, and also checks that they write the
same proofs. Build from the directory `p3 verify` was run in
if the paths were relative. The audit is for testing: do not ship its output.

The audit looks at the checks of overflow, division, range and index. What is
proved about an `Assert` or an `ensures` is not in `proofs.txt`, and is held
against a second evaluator of the rules instead:
`utils/p3-verify-reference.py` writes random integer routines with a
`requires`, `Assert`s and an `ensures`, gives them to `p3 verify`, and runs
them in the reference interpreter (`utils/p3-reference.py`, which shares nothing
with the encoder or the compilers). A routine that was proved must run clean
on inputs that satisfy its `requires`; the values shown for a failed one must
make it fail, at the line of the check named. With the encoder's `shr` of a
negative number or its `mod` planted wrong, 9 of 80 and 4 of 60 files showed it,
where `random-programs.py --audit` saw nothing in 120 and 80 programs.

## Answers are kept

Each answer is kept under a hash of everything the solver was told up to that
check, so a routine that has not changed (nor what it assumes: the contracts
it calls) does not start the solver again, even if its lines have moved. Only
`proved` and `failed` answers are kept; a check the solver gave up on is asked
again. They are in `verify/` under `P3_CACHE_DIR`, else `$XDG_CACHE_HOME/p3`,
else `~/.cache/p3`, one small file each; deleting the folder is safe.

`p3 --emit-smt file.pas` prints what is asked, as SMT-LIB.
