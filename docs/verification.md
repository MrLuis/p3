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
bank.pas:42: unknown  Pick: a 'case' statement (line 44)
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

Numbers, Booleans, characters and enumerations; `:=`, `if`, `Exit`, `Inc`,
`Dec`, `Abs`, `Sqr`, `Odd`, `Ord`, `Succ`, `Pred`, `Assert`; `requires`,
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

## Options

| | |
|---|---|
| `--checks-only` | look only for what can fail at run time: leave the `ensures` out |
| `--json` | the result as JSON |
| `--solver=PATH` | `z3` or `cvc5` (the one found on the `PATH`) |
| `--timeout=SECONDS` | for each check (5) |
| `--mode=MODE`, `-I dir` | as for compiling |

The exit status is 1 when a check failed or a file did not compile; `unknown`
alone is not a failure. In p3.json:

```json
{"verify": {"solver": "z3", "timeout": 10, "checksOnly": false}}
```

`p3 --emit-smt file.pas` prints what is asked, as SMT-LIB.
