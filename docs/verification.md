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
| `proved ..., if F is right (it failed)` | the same, but the contract of `F`, which it relies on, is [not proved](#calls) |
| `failed` | the solver found values that do; they are shown |
| `unknown` | nothing was proved: a construct that is not supported yet (named), or the solver gave up |

A routine without `requires` is checked for every value of its parameters, so
`n + 1` is reported: add a `requires` saying what callers pass.

## What it understands so far

Numbers, Booleans, characters and enumerations, [arrays](#arrays),
[records and strings](#records-and-strings) of them, the fields of `Self` in
a [method](#methods), local [objects](#objects), and [pointers and other objects](#pointers-and-other-objects)
as values; `:=`, `if`, `case` (on an integer, a character or an enumeration), `Exit`, `Inc`,
`Dec`, `Abs`, `Sqr`, `Odd`, `Ord`, `Chr`, `Succ`, `Pred`, `Assert`; `and`, `or`,
`xor`, `not`, `shl` and `shr` of integers, `Double` and `Single` arithmetic and comparisons (IEEE 754, with `Abs`, `Sqr`, `Sqrt`, `Trunc` and `Round`; `Ln`, `Exp`, `Sin`, `Cos` and `ArcTan` as any number), and typecasts between integer types
(which wrap) and to subranges and enumerations (not checked, cut to the host type); `requires`,
`ensures`, `old`, `modifies`; calls of procedures and functions; `while`,
`repeat` and `for`, `Break` and `Continue`. Anything else makes its routine `unknown`; nothing is
skipped silently. That includes an operator mixing a `QWord` with a signed
number, which compiled code does as unsigned, and an `asm` block.

The statements of the program are verified too, as `(main program)`: its
variables start as 0 or as their initial value, so a `requires` that the program
breaks is reported. So are those of a unit's initialization, where the variables
may hold anything of their type, or 0 (rule O19 of
[verification-semantics.md](verification-semantics.md)).

## Calls

A call is not followed into the routine. Its `requires` must hold at the call;
then what it may change is forgotten and its `ensures` are taken to be true.
So a routine is only as well known as its contract, and each contract relied
on is listed under `assumed` (it is proved where its own routine is).

If that routine is in the same file and is not proved, the line of the caller
says so, also when there are proved routines in between:

```
bad.pas:9: failed   Bad: ensures (line 7)
bad.pas:14: proved   UseBad (3 checks), if Bad is right (it failed)
bad.pas:20: proved   UseUseBad (1 check), if Bad is right (it failed)
```

Read such a line as "nothing wrong here, and nothing known until `Bad` is
repaired". In `--json` it is the list `restsOn`. It does not change the exit
status. (With `--checks-only` no `ensures` is asked, so nothing is known of
one that is wrong: it is only listed under `assumed`.)

A contract that nothing can satisfy proves whatever follows it. That gets a
warning (`warnings` in `--json`), for a routine that is proved:

- `no value satisfies the requires of F`: a `requires` such as
  `(n > 10) and (n < 5)`, or two that exclude each other. No call can be right.
- `nothing satisfies what F ensures here`: at a call of a routine of another
  unit, whose own proof this run does not make.

The solver is asked for this apart from the checks. If it gives up, nothing is
said.

A routine that always raises can say `ensures False`: it never returns, so
nothing after a call of it has to be proved.

```pascal
procedure TReader.Fail(const Reason: string);
  ensures False;
  modifies nothing;
begin
  raise EReader.Create(Reason);
end;
```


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

A small function needs no contract. When its body is one assignment to the
result, a call is read as the expression in it, and forgets nothing:

```pascal
function LastDigit(N: Integer): Integer;
begin
  Result := N mod 10;
end;

Assert(LastDigit(13) = 3);     // proved
```

The report then says `assumed: LastDigit returns (looked into)`: a change of
that body can change what is proved of its callers. This is done for a function
of the same program or unit, also a method of `Self` that is not virtual, with a
result that is a number, Boolean, character, enumeration, pointer or string,
and no locals, no `var` parameters and no recursion. What it calls must be such
a function too, so nothing changes in it. A function **with a contract** is never
looked into: a caller knows what the contract says, and the body is free to
change. A check that can fail in the body, such as an overflow, is reported
there, not at the call; where the expression does not fit the result, nothing
is known of the call.

The same goes for a variable whose address may have been kept. A routine that
gets it by `var`, or a record or an array by `const`, can store `@X` somewhere,
and a later call can write there. So after such a call, a call without a
`modifies` clause makes the caller forget that variable too:

```pascal
Keep(X);         // procedure Keep(var X: Integer); without modifies
X := 1;
Poke;            // no modifies: it may change X
Assert(X = 1);   // failed
```

A `modifies` clause on either of the two is enough. On the first, it has to
leave no place for an address: no pointer or object among what it names, its
parameters and its result.

A global, or a field of `Self`, can be given to a `var` parameter when the
routine does not use it by its own name as well:

```pascal
var
  Total: Integer;

procedure Add(var Sum: Integer; N: Integer);   // names no global
procedure Count(var Sum: Integer);             // has: Total := 0

Add(Total, 5);    // understood
Count(Total);     // unknown: Count sees Total under two names
```

That is looked for in the routine, in its contracts and in the routines it
passes the parameter to; of one that is not understood, the report says what is
assumed (`Add, not all of which is understood, does not use 'Total' by its own
name`). One of another unit is not looked into: it can be given
a variable of your program or of your `implementation` part, which it cannot
name, but not a variable of an `interface` part.

Not supported yet: procedural values, and, inside contracts, a call of anything
but a [named predicate](contracts.md#named-predicates).

## Exceptions and output

A `raise` ends the routine there, and an `ensures` is not asked of a routine
that an exception leaves. So a check with a `raise` works like a `requires` for
what comes after it, except that the program makes the check:

```pascal
function Share(Total, Count: Integer): Integer;
  ensures Result = Total div Count;
begin
  if (Count = 0) or (Total < 0) then
    raise EArgument.Create('nothing to share');
  Result := Total div Count;     // proved: Count is not 0 here
end;
```

What is raised may be a new object or an object that is not `nil` (which is
checked). The arguments of its constructor are checked too. A constructor of
your own without a `modifies` clause may change any global, like any routine;
the fields that its clause names are those of the new object.

In a `try`, an exception can come from each call of a routine and from each
`raise`. The other part starts with what the variables hold then:

```pascal
X := 1;
try
  X := 2;
  Work;
  X := 3;
finally
  Assert(X = 3);   // failed: when an exception from Work at line 4
end;
Assert(X = 3);     // proved: after an exception this is not reached
```

- A `finally` part also runs before an `Exit`, a `Break` or a `Continue` goes on,
  and the `ensures` is asked after it.
- A call that raises has done anything its `modifies` clause and `var`
  parameters allow, and nothing of what it `ensures`.
- Which handler takes an exception is not followed: each `on` may, and without
  an `else` perhaps none. In it, `E` is an object that is not `nil`.
- A check that fails is reported, also where a handler would take the exception
  (`EDivByZero`). Other run-time errors, such as an index out of range, end the
  program and are not taken by a `try`.

`Write` and `WriteLn` to the output or a text file change nothing that is
followed. The values and the field widths written are checked. The report lists
`Write and WriteLn have no output error` among what is `assumed`. Text behind a
`PChar`, and files that are not text files, are not understood.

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

### Invariants that are found

Most invariants are dull, and `verify` looks for those itself. When a routine is
not proved, it is asked again with the simple ones that all its loops keep, and
the report says which were needed:

```
find.pas:3: proved   Find (3 checks); may not end: a loop without decreases (line 7)
    found: invariant I >= 0 (line 7)
```

What it tries, for each loop:

- a number that the loop changes never gets below, or above, its first value;
- the condition of a `while` as it is a step later (`I <= High(A) + 1`), or what
  `until` does not say yet;
- the comparisons in the routine's `requires` and `ensures`;
- two numbers that change alike, with the counter of a `for` too (`N <= I`).

They are guesses until the solver has proved each of them, where the loop starts
and where it goes round, as it does for one that is written. So a guess cannot
make a proof wrong. It costs time where a routine is not proved: a second at most
for each question. What is found is kept with the other answers.

Nothing has to be done about them. Copied into the loop they give the same proof,
sooner, and a reader sees why it is right. Without that the compiler does not know
of them: a routine that needs one
[keeps its checks](#a-build-without-the-proved-checks). One that is said in words
(`I >= its value before the loop`) has no Pascal: give that value a name first.

Nothing is found about the contents of an array, a product, or a number that
grows by more than another does. In `--json` it is the list `found`, with `line`,
`text` and `exact` (`false`: in words).

Whether a routine ends is reported apart from whether a check can fail:

| | |
|---|---|
| `proved (7 checks); ends` | every `while` and `repeat`, and every recursive call, has a `decreases` that goes down |
| `proved (4 checks); may not end: ...` | no check fails, but a loop has no `decreases`, or the routine calls itself (or another that calls it back) without [one](contracts.md#recursion) |

A routine that calls others ends only if they do, which is listed under
`assumed`.

## Operations on bits

`and`, `or`, `xor` and shifts by a variable are hard for a solver that also
reasons about numbers. It is first told only their bounds (`0 <= A and B <= A`
for numbers that are not negative, the range of the type for `shl`), which is
enough for an index such as `Look[Buf and 1023]`.

What that does not prove is asked again with every number as a bit vector,
which solvers are good at. Each gets as many bits as its value can need, so
that nothing wraps that does not wrap in the program. These are proved in less
than a second:

```pascal
function Up(N: Integer): Integer;
  requires (N >= 0) and (N <= 1000000);
  ensures Result mod 16 = 0;
  ensures (Result >= N) and (Result < N + 16);
begin
  Result := (N + 15) and not 15;
end;

procedure Swap(var A, B: Integer);
  ensures (A = old(B)) and (B = old(A));
begin
  A := A xor B;
  B := A xor B;
  A := A xor B;
end;
```

A quantifier, what is stored in an array, a real number and a `div` or `mod`
by a variable cannot be written so. They are left out, and then this can prove
a check but not say that it is `failed`. What is still open is asked a last
time with the numbers and the exact meaning of the operations.

`--emit-smt` shows this last script, with the bounds in comments
(`; weaker: ...`). The one in bit vectors is made from it when it is needed.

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

- writing an element of a dynamic array when another variable may be the same
  array (see below);
- a dynamic array whose elements are strings, records or dynamic arrays, or that
  is a field of a record;
- passing a global array by `var` to a routine that also names it, or by `const`
  to one that may change it (it does, or is in another unit and has no
  `modifies` clause). Copy it into a local first;
- passing a static array as an open array when it does not start at 0;
- passing a row of an array of arrays by `var`;
- an element of what a function returns (`F(x)[0]`), or a dynamic array that a
  function returns as an open array. Put it into a variable first.

Two dynamic array variables can be the same array, and then an element written
through one changes the other. So an element can be written when the variable is
known to be the only one: a local variable or `Result` that has not been given
away yet, and any variable, a field of `Self` too, after `SetLength`:

```pascal
function Squares(N: Integer): TInts;
  requires (N >= 0) and (N <= 1000);
  ensures Length(Result) = N;
  ensures forall k in 0..N - 1: Result[k] = k * k;
  modifies nothing;
var I: Integer;
begin
  SetLength(Result, N);         // N >= 0 is checked; new elements are 0
  for I := 0 to N - 1 do
  begin
    invariant Length(Result) = N;
    invariant forall k in 0..I - 1: Result[k] = k * k;
    Result[I] := I * I;
  end;
end;
```

After `B := A`, or after a call that got `A` as a dynamic array, `A[0] := 1` is
`unknown`; `SetLength(A, Length(A))` gives `A` a copy of its own, in the compiled
program too, and it is followed again (rule O18).

A call forgets the contents of every dynamic array that something else may be,
unless the callee has a `modifies` clause, and a loop those of the
arrays it writes: say what is kept in the contract or the `invariant`. A
solver can give up on a `forall`; that is `failed` or `unknown`, never
`proved`.

### Sorts

`permutation(A, old(A))` says that a sort loses nothing and adds nothing (see
[contracts.md](contracts.md#permutation)). An exchange keeps it, so in a loop it
is one more `invariant`:

```pascal
while I < Length(A) - 1 do
begin
  invariant permutation(A, old(A));
  ...
  T := A[I];
  A[I] := A[Least];
  A[Least] := T;
```

Followed are writes of an element (`A[i] := v`), whole arrays that are assigned,
and what a called routine's `ensures` says. Nothing is known of the elements
after a `FillChar` or a `Move`. The elements are numbers, Booleans, characters
or enumerations; for others, and for strings, the routine is `unknown`.

## Objects

A local variable of a class is followed when the class has only number, Boolean,
character or enumeration fields (no `Double`), no constructor, destructor or
`Free` of its own, and no interfaces. `x := T.Create` zeroes the fields,
`x := nil` and `x.Free` are tracked (`Free` leaves `x` pointing at the freed
object, as the compiled program does), and `x = nil` / `x <> nil` compare the
pointer. A field of a nil object is a failed check (`'x' is nil`), of a freed
one `'x' was freed`, and `Free` twice `'x' is freed twice`.

### Methods

In a method, the fields of `Self` are followed one by one: numbers (`Double`
too), Booleans, characters, enumerations, static arrays of them and
[strings](#records-and-strings), pointers and objects
([as values](#pointers-and-other-objects)), written `F`, `Self.F` or as a
property that reads or stores the field itself. Fields of other types (dynamic
arrays, records) are not, and a method that uses one is `unknown`. The fields of
[other objects](#pointers-and-other-objects) are followed too, by what the object is.

```pascal
type
  TStack = class
  private
    FCount: Integer;
    FItems: array[1..8] of Integer;
  public
    function Valid: Boolean;
    procedure Push(X: Integer);
  end;

function TStack.Valid: Boolean;
begin
  Valid := (FCount >= 0) and (FCount <= 8);
end;

procedure TStack.Push(X: Integer);
  requires Valid and (FCount < 8);
  ensures Valid and (FCount = old(FCount) + 1) and (FItems[FCount] = X);
  modifies FCount, FItems;
begin
  Inc(FCount);
  FItems[FCount] := X;
end;
```

- **What a call may change.** Another variable can hold the same object, so any
  call (of a routine or of a method) makes every field any value of its type,
  unless the callee has a `modifies` clause: then only the fields that it names
  are. `modifies nothing` keeps them all.
- **What is always true of the object.** A class has no invariant: a method can
  be called at any time, from another method too, so nothing is taken to hold
  when it starts but that each field is of its type. Write a function (`Valid`)
  and put it in the `requires` and `ensures`, as above.
- **Which calls.** Methods of `Self` that are not virtual, by their contracts,
  and `inherited`. A virtual call is `unknown`: what the method of a derived class
  promises is not known. A constructor may be called on an object that
  exists, so it does not know that the fields are 0.
- **What is assumed**: that `Self` is an object, which no call frees and no other
  thread changes. In a [build without the proved
  checks](#a-build-without-the-proved-checks) the entry of a method looks at the
  fields that it names, and a method that uses `Self` as a value keeps its checks.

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
the heap (rule O9 of [verification-semantics.md](verification-semantics.md)).

### Pointers and other objects

A pointer, and an object that is not a followed local (a parameter, a global, a
field, one of a class with a constructor), is a value: it can be stored, passed,
returned, and compared with `nil` or another one.

```pascal
function TList.Pick(A, B: TNode): TNode;
  ensures (A <> nil) implies (Result = A);
  ensures (B <> nil) implies (Result <> nil);
begin
  if A <> nil then
    Result := A
  else
    Result := B;
end;
```

The fields of such an object can be read, in the code and in contracts:
`S.Window`, `Node.Next.Size`, `S.Items[I]`, `Length(S.Name)`, or a property that
is the field itself.

```pascal
function Room(S: TStream; C: TConnection): Integer;
  requires (S <> nil) and (C <> nil);
  ensures (Result <= S.Window) and (Result <= C.Window);
  modifies nothing;
begin
  Result := S.Window;
  if Result > C.Window then
    Result := C.Window;
end;
```

- The object must not be `nil`: that is a check (`'S' is nil`), which usually
  needs a `requires S <> nil`, and in a loop over a list an `invariant`.
- A field has the same value each time it is read, whatever name the object has,
  until a call of a routine without a `modifies` clause: that may change any
  field of any object. In a method, `X.F` is `F` when `X` is `Self`, so a store in
  `F` changes it unless `X <> Self` is known.
- A store (`S.Window := 0`, `Inc(S.Window, N)`, `S.Items[I] := 0`, or `S.Window` as
  a `var` argument) changes that field of `S`, and so of each other variable that
  can be the same object. A `requires A <> B` says that two are not.
- Calling a method of another object, storing an element of a dynamic array that
  is a field, and fields of the types that are not followed (records, sets, owned
  ones) are `unknown`.
- **What is assumed**: that an object which is not `nil` was not freed, that its
  fields hold values of their types, that no other thread changes them, and that
  a `var` parameter is not one of them (rule O21 of
  [verification-semantics.md](verification-semantics.md)).

Nothing is known of what a pointer points to. A routine that reads or stores
there (`P^`, `P^.F`), takes an address (`@X`) or does arithmetic on a pointer is
`unknown`. In a report a pointer or an object is `nil` or `not nil`.

A `modifies` clause names the field of an object by one of its names: a
parameter, a global or a field of `Self`, or a field of one of those.

```pascal
procedure Widen(S: TStream; N: Integer);
  requires (S <> nil) and (N >= 0) and (S.Window <= MaxInt - N);
  ensures S.Window = old(S.Window) + N;
  modifies S.Window;
begin
  S.Window := S.Window + N;
end;
```

The object is the one that `S` is when the routine is called, whatever is
assigned to `S` later. After `Widen(A, 1)` a caller has forgotten `A.Window`, and
`B.Window` unless it knows that `B <> A`; it still knows every other field. A
store in an object that no clause names fails (`changes 'Window' of an object,
which the modifies clause does not name`), so also in a routine that says
`modifies nothing`.

## Records and strings

The fields of a record are followed one by one: reading and assigning a field,
assigning a whole record, passing a record to a call, and the record that a
function returns, of which a caller knows what the `ensures` says:

```pascal
function Flip(const P: TPoint): TPoint;
  ensures (Result.X = P.Y) and (Result.Y = P.X);
```

Not the fields of an advanced record (one with methods or operators), or those
that are themselves records, strings or dynamic arrays; a record with such a
field cannot be copied, passed or returned. (A static array of numbers can be a
field.)

Of a record with variants, the fixed fields and those of the first variant are
followed, if the `case` has no tag field and the first variant holds only whole
integers, characters and static arrays of them. A field of another variant is
followed when it is the same field under another name: it and all those before
it have the types of the first variant's (`TGUID.D1` is `TGUID.Data1`). Any
other one is `unknown`.

A static array that a function returns is a new array, of which its `ensures` is
known: assign it (`d := Md5(s)`) or pass it on.

A string is its characters and its length. `s[i]`, `Length`, `+`, `Concat`,
`Copy`, `Pos`, `SetLength`, `Delete`, `Insert`, the comparisons, and the
string that a function returns (what its `ensures` says of it) are understood:

```pascal
function Before(const s: string; c: Char): string;
  ensures Length(Result) <= Length(s);
var
  p: Integer;
begin
  p := Pos(c, s);
  if p = 0 then
    Exit(s);
  Assert(s[p] = c);
  Before := Copy(s, 1, p - 1);
end;
```

The solver is first asked with what is known of the lengths, and of
characters that can be told one by one; that is enough for most checks of an
index. What ranges over all the characters of a string is told after that, for
the checks that are left. Not understood: assigning a string to a `string[n]`
that may be too short for it, a string that is an element or a field (but of
`Self`, see [Methods](#methods)), and a string made inside a `forall`.

As for arrays, a global passed by `const` to a routine that may change it is
refused.

Some of the run-time library has contracts and is verified: parts of `crypto`,
`inifiles`, `json`, `math`, `nethttp`, `nethttp2`, `netrouter`, `nettls`, `netws`,
`protobuf`, `runes`, `strutils`, `uuid` and `xml` (`p3 verify rtl/math.pas`).

## Options

| | |
|---|---|
| `--checks-only` | look only for what can fail at run time: leave the `ensures` out |
| `--json` | the result as JSON |
| `--why-unknown` | of each `unknown` routine all that is not understood, and [a table of it](#why-a-routine-is-unknown) |
| `--solver=PATH` | `z3` or `cvc5` (the one found on the `PATH`) |
| `--timeout=SECONDS` | for each check (5) |
| `--jobs=N` | how many solvers run at once (as many as there are processors, up to 16; or `P3_VERIFY_JOBS`) |
| `--no-cache` | ask the solver again, keeping no answers |
| `--write-proofs=FILE` | write the checks that were proved, for [auditing](#auditing-the-proofs) |
| `--write-elision=FILE` | write the routines that were proved, to build them [without their checks](#a-build-without-the-proved-checks); not with `--checks-only` |
| `--mode=MODE`, `-I dir` | as for compiling |

The exit status is 1 when a check failed, when a file did not compile, or when
a routine marked [`[Verified]`](#a-routine-that-must-be-proved) is not proved;
`unknown` alone is not a failure. In p3.json:

```json
{"verify": {"solver": "z3", "timeout": 10, "checksOnly": false}}
```

## Why a check failed

The values after `when` are those that the solver chose. Where they come from
matters: a parameter can really have the value, but what a loop or a call
changed has only a value that its invariants or `ensures` allow, which the
program may never reach. The report shows both, and names what is missing:

```
sum.pas:12:12: failed   SumTo: overflow in '+'
    when N = 1, and in the loop at line 10 S = 2147483647, I = 0
    this may never occur: the loop at line 10 has no invariant about S, I
```

`SumTo(1)` runs fine. Nothing says that `S` is small in the loop, so the solver
took a value that is not: add an invariant about `S` and `I`. For a call:

```
use.pas:19:3: failed   Use: assertion
    when X = 5, Y = 0, and after Largest at line 18 Largest = 5
    this may never occur: of Largest only what it ensures is known
```

| | what to do |
|---|---|
| no such line | the values shown before `and` are enough to make the check fail: run the routine with them |
| `the loop ... has no invariant about S` | say in an invariant what `S` is ([none that is simple](#invariants-that-are-found) was enough) |
| `the loop ... allows it by its invariants` | they are too weak for this check |
| `F ensures nothing about G` | `F` may change `G`, or returns it, and no `ensures` names it (a routine without `modifies` may change any global) |
| `of F only what it ensures is known` | its `ensures` are too weak for this check |

It says "may": the values can also be real ones. Only what the check depends on
is listed, and of a loop or a call met twice the last. An array or a string is
named but its elements are not shown. In `--json` it is the list `chosen` of a
failure, each with `at` (`loop` or `call`), `line`, `name` of a call,
`values`, and `unknown`, those that nothing is said about.

## Why a routine is unknown

The report gives the first thing in a routine that is not understood. Behind it
there may be more, so that rewriting it, or a new version of p3 that follows
it, may only bring up the next. `--why-unknown` lists them all, and ends with
how often each occurs in what was verified:

```
sum.pas:18: unknown  Three: 'SetLength' of this type: a dynamic array (line 21)
    and: writing an element of a dynamic array (line 24)
    and: a call of 'Flush' (line 25)
...
why unknown: the routines that have only this reason, and all that have it
     1      2  a call of 'page'
     0      2  'setlength' of this type: a dynamic array
     0      2  a call of 'flush'
```

The first number is how many routines have this reason and no other: that many
could be proved, or fail, if it were understood. `'...'` in the table stands
for a name of the program. In `--json`, `reasons` is always the whole list, and
`reason` its first.

The list is made by going on past what is not understood, and nothing in the
proofs comes from it. It is not complete: what is inside a `with` statement is
not looked at, a generic routine has one reason (nothing in it has a type), and
a check that the solver gives up on has a line of its own in the report, not
one here.

## A routine that must be proved

`unknown` does not fail a build, so a change that turns `proved` into `unknown`
would go unnoticed. Write `[Verified]` before a routine that must stay proved:

```pascal
[Verified]
function Clamp(N, Low, High: Integer): Integer;
  requires Low <= High;
  ensures (Result >= Low) and (Result <= High);
begin
  ...
end;
```

Then the exit status of `p3 verify` is 1 unless the routine is proved, and so
is each routine of the same file that its proof rests on (see
[Calls](#calls)). A `requires` that nothing satisfies does not count as a
proof. The report says what is missing, and `--json` has `"verified": false`:

```
prog.pas:10: unknown  Dark: a call of 'Flush' (line 13)
prog.pas:10: required Dark: it is [Verified], but it is unknown
prog.pas:19: proved   Rests (1 check), if Dark is right (it is unknown)
prog.pas:19: required Rests: it is [Verified], but it relies on Dark, which is unknown
p3 verify: 1 proved, 0 failed, 1 unknown; 2 [Verified] not proved
```

The attribute may also be on the heading in the interface or in the class. It
takes no arguments and needs a routine with a body. Compiling ignores it: it
asks nothing of `p3 build`, and it is not a claim that a proof was made. What a
routine of another unit promises is still only `assumed`: verify that unit too.
Its clauses are read from its source, as they are in the implementation, whether a
program or a unit is verified.
With `--checks-only` it asks only for what is checked then, which leaves the
`ensures` out.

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
`utils/p3-verify-strings.py` does it for strings, in both directions: random
routines whose inputs are few enough to run the compiled program on all of
them, so an `Assert` that was proved must hold in every run, and one that was
refuted must fail in some run.

`utils/p3-verify-reference.py` writes random integer routines with a
`requires`, `Assert`s and an `ensures`, gives them to `p3 verify`, and runs
them in the reference interpreter (`utils/p3-reference.py`, which shares nothing
with the encoder or the compilers). A routine that was proved must run clean
on inputs that satisfy its `requires`; the values shown for a failed one must
make it fail, at the line of the check named. With the encoder's `shr` of a
negative number or its `mod` planted wrong, 9 of 80 and 4 of 60 files showed it,
where `random-programs.py --audit` saw nothing in 120 and 80 programs.

## A build without the proved checks

A check that was proved cannot fail, so a build can leave it out:

```
p3 verify --write-elision=proved.txt prog.pas inflate.pas
p3 -O2 -felide-proved-checks=proved.txt prog.pas -o prog
```

`p3 verify` says of each proved routine whether `its checks can be removed`, or
that it `keeps its checks` and why. A routine loses its checks only as a
whole: when all that is asked of it is proved, the `ensures` too.

**What is proved for this is more than for a plain `p3 verify`.** There, what
is given to a routine is taken to be a value of its type. Here nothing checks
it at run time, so it is asked for: a variable that is not set yet may hold
any bytes, and an array of a subrange or an enumeration with such an element
is not to be read, returned or given to a routine (`FillChar` it first, or set
it in a loop with an `invariant`). A routine can so be `proved` without the
option and `failed` with it.

**What a proof takes for granted is checked at the entry.** Code that is not
proved (the main program, a routine that keeps its checks, a pointer to the
routine, another unit's object) calls a routine that lost its checks through an
entry that stops the program when

- a `requires` does not hold (`Precondition of At failed`), with or without
  `--fcontracts`, also one with a `forall`;
- a parameter, an element or a field of one, or a typed constant that the
  routine reads holds bytes that are no value of its type (`parameter 'd' of
  Pick is outside its type`), as a longer string does that is given for a
  `const s: string[5]`;
- a `var` parameter overlaps another parameter given by reference, such a typed
  constant, or the characters of a string that is one of these (`parameter 'x'
  of Both overlaps parameter 'y': its checks were removed for separate ones`).
  A `const` string is not a copy: `F(s, s)` for a `const` and a `var` one is
  stopped too, unless another variable has the same string (a store then makes a
  copy first). A program that does this on purpose, and correctly, must not
  build that routine without its checks;
- it is a method, and one of the fields that it names holds bytes that are no
  value of its type (`field 'FDay' of TBox.Pick is outside its type`), or is, as
  its characters or its elements are, what a parameter was given by reference
  (`Box.Put(Box.FCount)`: `parameter 'x' of TBox.Put overlaps field 'FCount'`).
  Two that the method only reads may be the same.

One proved routine calls another directly: its proof has shown all of this. (A
method is called through its entry from everywhere.) The
entry of a routine with a large array of a subrange looks at each element, so
put the contract on the routine that is called once, not only on those it calls
in its loop. A routine with nothing to remove, in itself or in what it calls,
gets no entry.

**What keeps a routine's checks.** One that is not proved keeps them, so also an
async routine and an iterator, which are `unknown`. So does one that is proved, and

- needs an invariant that was [found](#invariants-that-are-found), not written;
- calls a routine that keeps its own. The build finds this, and the report does
  not say it: `p3 verify` looks at one file at a time. Give it the files of the
  units that are called, too;
- uses a variable of others, a field of another object or an object that it made
  itself, has a typed constant of its own or changes one, is nested in another
  routine, or has a nested one that uses its variables or parameters;
- has a parameter that is a dynamic array, a pointer, an object or a set, a
  `constref` one, or an `out` one that is a record, an array, a string or of a type
  with a range;
- has a `requires` where checks are off, or one with a `permutation`.

A method keeps them too if it

- is one of a record or a helper, or a `static` one;
- uses `Self` as a value;
- names a field that is a pointer or an object, that is of a range without 0 (a new
  object has 0 there, and a call must not stop for that) or that is an array of a
  type with a range (an entry would look at all of it at each call);
- changes a dynamic array and gets a parameter by reference;
- calls a routine that may change any field: the entry would not know which ones to
  look at.

The last is the most frequent one in `rtl/`. A `modifies` clause on the routine that
is called ends it, also `modifies nothing`. Without the clause, a routine may change
any field if it is in another unit, if it is in the same file and not all of it is
understood, if it calls one that may, or if it and the method call each other.

```pascal
function Half(N: Integer): Integer;       // in another unit
  requires N >= 0;
  ensures (Result >= 0) and (Result <= N);
  modifies nothing;                       // without this, TBox.Pick keeps its checks
begin
  Result := N div 2;
end;

function TBox.Pick(I: TSmall): Integer;   // TSmall is 0..9, FItems an array[0..9]
begin
  Result := FItems[Half(I)];
end;
```

**The file is a claim about exact code.** Each line is a hash of all that the
solver was told and asked about a routine. The build encodes the routines again
and looks for the hash: a routine that changed since, or whose types, options
(`{$Q-}`, `{$R-}`) or callees' contracts did, is not found and keeps its checks,
without an error. So does every routine when the file is of another version of
`p3` (a warning says so). The file is trusted: whoever can write it can remove
checks, as whoever can write `{$R-}` in the source can. A unit's object is made
again when what the file says changes.

**A unit compiled alone** (`-c`, `-fseparate-units`) reads only the interfaces of the
units it uses, and is not compiled again when just their implementations change. The
contracts are there, so a routine whose proof needs one of another unit keeps its
checks. A program compiled as a whole removes them.

To see what a build did: `--report-checks` lists each check that was removed
(`check removed: proved: integer overflow`) before those that remain, and
`--report-unsafe` has an entry for each routine (`checks-proved`).
`--audit-proofs` and `-fno-check-elision` keep every check, and cannot be given
with it.

What is still assumed, and not checked: that no other thread writes what a
routine reads by reference while it runs, that `unsafe` code elsewhere does not
either, that the solver's `unsat` is right, and the rules of
[verification-semantics.md](verification-semantics.md).
`utils/random-elide.py` tests this against real runs: random routines, called
with values that keep and that break the assumptions, with and without the checks.

## Answers are kept

Each answer is kept under a hash of everything the solver was told up to that
check, so a routine that has not changed (nor what it assumes: the contracts
it calls) does not start the solver again, even if its lines have moved. A
check the solver gave up on is kept too, with the time it was given: it is
asked again only with a longer `--timeout`, or with `--no-cache`, and a
note says how many were not. The time is that of the clock, so
a solver can give up because the machine was busy: ask again before you change
the program. z3 may use 4 GB for a routine; it gives up on the checks that are
left when it needs more (or when its time ends between two checks), and those are asked again the next time. The answers are in `verify/` under `P3_CACHE_DIR`, else `$XDG_CACHE_HOME/p3`,
else `~/.cache/p3`, one small file each; deleting the folder is safe.

`p3 --emit-smt file.pas` prints what is asked, as SMT-LIB.
