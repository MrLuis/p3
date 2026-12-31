# Contracts

`requires` says what a caller must make true, `ensures` what the routine
makes true in return, and `invariant` and `decreases` what a loop keeps true
and how it gets closer to its end. Available with `--mode=tp` and `--mode=objfpc`.

```pascal
{$contracts on}
var
  Balance: Integer;

procedure Withdraw(Amount: Integer);
  requires (Amount > 0) and (Amount <= Balance);
  ensures Balance = old(Balance) - Amount;
begin
  Balance := Balance - Amount;
end;
```

```
Runtime error: unhandled exception EAssertionFailed at bank.pas:6:3: Precondition of Withdraw failed (bank.pas, line 6)
```

## Turning them on

They are **off** by default, and then cost nothing: `{$contracts on}` /
`{$contracts off}` in the source, `--fcontracts`, or
`"checks": {"contracts": true}` in p3.json (which `p3 test` uses too).

## Loops

```pascal
while lo < hi do
begin
  invariant (lo >= 0) and (hi <= Length(a));
  decreases hi - lo;
  ...
end;
```

They come first in the body of a `while`, `repeat` or `for` loop, and are
checked each time an iteration starts (`p3 verify` finds
[the simplest ones](verification.md#invariants-that-are-found) itself). `invariant` is a Boolean. `decreases`
is an integer that must not be negative and must be smaller than the time
before, so a loop that stops getting closer to its end is reported instead of
running forever:

```
Loop measure did not decrease (search.pas, line 12)
```

A `for` loop always ends, so it takes only `invariant`. The invariant of a
`while` loop is not checked after its last iteration. A variable or procedure
of your own called `invariant` or `decreases` keeps its meaning.

## Recursion

A routine that calls itself can say why it ends, with a `decreases` among the
clauses after its heading:

```pascal
function Gcd(A, B: Integer): Integer;
  requires (A >= 0) and (B >= 0);
  decreases B;
begin
  if B = 0 then
    Result := A
  else
    Result := Gcd(B, A mod B);
end;
```

It is an integer that sees parameters and globals, one for each routine. At
each call that comes back to the routine it must be smaller than it was at the
start of the caller, and not negative. Routines that call each other each need
one, and the same rule holds from one to the next.

[`p3 verify`](verification.md) checks this. It is **not** checked at run time,
also with `--fcontracts`: that would need the caller's value.

## `forall` and `implies`

```pascal
  requires forall i in 0..High(a): a[i] >= 0;
  ensures (Result >= 0) implies (a[Result] = key);
```

`p implies q` is `(not p) or q`. It binds loosest and groups to the right.

`forall i in lo..hi: p` says that `p` holds for each integer `i` from `lo` to
`hi` (it is true when `hi < lo`). In a contract or a loop clause it is for
[`p3 verify`](verification.md): **a clause that contains a `forall` is not
checked at run time**, the whole clause, so keep what should be checked in
clauses of its own. Inside `p`, arithmetic is that of mathematics (it does not
overflow), and `old(x)` may be used in an `ensures` or an `invariant`.

Elsewhere `forall` is a Boolean expression that runs: it tries each `i` in
turn and stops at the first for which `p` is false.

The two are words only where nothing else can be meant (`forall` before a
name, `implies` after an expression), and not in ISO mode.

## `permutation`

A sort that says only that its result is sorted could fill the array with
zeros. `permutation(A, B)` says that two arrays have the same elements, each as
often:

```pascal
procedure Sort(var A: array of Integer);
  ensures forall i in 0..High(A) - 1: A[i] <= A[i + 1];
  ensures permutation(A, old(A));
```

It takes two arrays of the same element type (static, open or dynamic), and is
false for arrays of different lengths. Only here can `old` take a whole array.
Like a clause with a `forall`, **a clause with a `permutation` is not checked at
run time**: it is for [`p3 verify`](verification.md). It is a word only in a
clause, and only where nothing else is called `permutation`.

## Named predicates

A clause can call a function, so what several contracts say can be given a
name:

```pascal
function Valid(const T: TTable; Max: Integer): Boolean;
begin
  Valid := forall i in 0..High(T.Look): (T.Look[i] >= 0) and (T.Look[i] <= Max);
end;

function Decode(const T: TTable; I: Integer): Integer;
  requires Valid(T, 287) and (I >= 0) and (I <= High(T.Look));
  ensures Result <= 287;
```

`p3 verify` reads the call as the expression in the function. For that, the
body must be one assignment to the result, with no locals, no `requires`, no
`var` parameters, no call of itself and no use of the result before it is set (it can be a method of `Self` that is not
virtual); any other function in a clause makes the routine `unknown`. At run time it is an ordinary call: with contracts on,
`Valid` above **is** run, and costs a pass over the table each time.

## Rules

| | |
|---|---|
| Where | after the heading, on the declaration that has the body (the implementation, not the interface or the class) |
| `requires` | checked at the start; sees parameters and globals |
| `ensures` | checked on every normal exit, including `Exit`; not when an exception leaves |
| `Result` | the function's result, in `ensures` |
| `old(x)` | the value `x` had at the start of the routine, in `ensures` and in a loop's `invariant` (of parameters and globals, not of locals): a number, Boolean, character, enumeration or pointer. For a string, take a part: `old(Length(s))` |
| `modifies a, b` | the variables outside the routine that it changes, in a method the fields of its object, and of another object by one of its names (`modifies S.Size`, `modifies S.Next.Size`): not checked at run time; [`p3 verify`](verification.md) checks and uses it |
| `decreases n` | after a heading, why a recursion ends: not checked at run time; [`p3 verify`](verification.md) checks it |
| `modifies nothing` | it changes no variable outside the routine and no field of any object (its `var` parameters are not counted). `nothing` is a word only here, and not if something of yours is called that |
| Locals | not visible: a contract is about what a caller can see |
| Failure | `EAssertionFailed` in `objfpc`, a runtime error in `tp` |

`old(x)` is evaluated at the start whatever the rest of the clause says, so
`old(A[i])` needs `i` in range there. Put that in a `requires`.

A contract should not change anything. Passing a variable to a `var` or `out`
parameter is an error; a function that writes a global is not detected.

Not supported yet: contracts on `async` routines and iterators, and on
declarations without a body.
