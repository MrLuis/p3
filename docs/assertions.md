# Assertions

`Assert` states something that must be true at that point of the program. If it
is not, the program says where, instead of carrying on with wrong data.

```pascal
Assert(Condition);
Assert(Condition, 'message');
```

It works as in Free Pascal, and is available with `--mode=tp` and
`--mode=objfpc` (not in ISO mode, the default).

## Turning it on

Assertions are **off** by default. Off, the condition is not evaluated and no
code is generated for it.

| Where | How |
|---|---|
| In the source | `{$C+}` / `{$C-}`, or `{$ASSERTIONS ON}` / `{$ASSERTIONS OFF}` |
| Command line | `p3 --fassertions app.pas` |
| Project file | `"checks": {"assertions": true}` in p3.json |

A directive wins over the other two for the code after it, and `{$push}` /
`{$pop}` save and restore it.

## What a failure looks like

| Mode | What happens |
|---|---|
| `objfpc` | raises `EAssertionFailed`; unhandled, the program stops |
| `tp` | the program stops with a runtime error |

The text is your message, or `Assertion failed`, followed by the file and line.
The message is evaluated only when the condition is false, so building one
costs nothing while things are right.

## Samples

Compile the `objfpc` ones with `p3 --mode=objfpc name.pas`.

### A precondition

```pascal
program average;
{$H+}
{$C+}

function Average(const A: array of Integer): Double;
var
  i, Sum: Integer;
begin
  Assert(Length(A) > 0, 'nothing to average');
  Sum := 0;
  for i := 0 to High(A) do
    Sum := Sum + A[i];
  Result := Sum / Length(A);
end;

begin
  WriteLn(Average([2, 4, 9]):0:1);
  WriteLn(Average([]):0:1);
end.
```

```
5.0
Runtime error: unhandled exception EAssertionFailed at average.pas:9:3: nothing to average (average.pas, line 9)
```

### Before and after, and catching the exception

```pascal
program account;
{$C+}
var
  Balance: Integer;

procedure Withdraw(Amount: Integer);
var
  Before: Integer;
begin
  Assert((Amount > 0) and (Amount <= Balance), 'bad amount');   // what the caller owes
  Before := Balance;
  Balance := Balance - Amount;
  Assert(Balance = Before - Amount);                            // what we promise
end;

begin
  Balance := 10;
  try
    Withdraw(25);
  except
    on E: EAssertionFailed do
      WriteLn(E.ClassName, ': ', E.Message);
  end;
  Withdraw(3);
  WriteLn(Balance);
end.
```

```
EAssertionFailed: bad amount (account.pas, line 10)
7
```

### Checking that a loop makes progress

A loop that stops getting closer to its end hangs without a word. An assertion
on the quantity that must shrink turns that into an error. Here, writing
`hi := mid` for `hi := mid - 1` would be caught:

```pascal
program search;
{$C+}

function IndexOf(const A: array of Integer; Key: Integer): Integer;
var
  lo, hi, mid, Width: Integer;
begin
  lo := 0;
  hi := High(A);
  while lo <= hi do
  begin
    Width := hi - lo;
    mid := lo + (hi - lo) div 2;
    if A[mid] < Key then lo := mid + 1
    else if A[mid] > Key then hi := mid - 1
    else Exit(mid);
    Assert(hi - lo < Width, 'the search does not get closer to its end');
  end;
  Result := -1;
end;

begin
  WriteLn(IndexOf([1, 3, 5, 7, 9], 7), ' ', IndexOf([1, 3, 5, 7, 9], 4));
end.
```

```
3 -1
```

### Turbo Pascal mode

```pascal
program tpdemo;
{$C+}
var n: Integer;
begin
  n := -1;
  Assert(n >= 0, 'n must not be negative');
end.
```

```
$ p3 --mode=tp tp.pas -o tp && ./tp
Runtime error: n must not be negative (tp.pas, line 6)
```

### With `p3 test`

With assertions on in p3.json, a test fails when an assertion does, in the test
or in the code it calls.

```json
{"checks": {"assertions": true}}
```

```pascal
unit mathx;
interface
function Half(n: Integer): Integer;
[Test] procedure HalvesEven;
[Test] procedure RejectsOdd;
implementation
function Half(n: Integer): Integer;
begin
  Assert(not Odd(n), 'Half needs an even number');
  Result := n div 2;
end;
procedure HalvesEven;
begin
  Assert(Half(8) = 4);
end;
procedure RejectsOdd;
begin
  Half(7);
end;
end.
```

```
$ p3 test mathx.pas
ok    mathx.HalvesEven
FAIL  mathx.RejectsOdd: Half needs an even number (mathx.pas, line 9)
p3 test: 1 passed, 1 failed
```

## Good practice

**No side effects in the condition.** It disappears when assertions are off:

```pascal
Assert(Remove(List, Item));                // wrong: nothing is removed when off

Removed := Remove(List, Item);             // right
Assert(Removed);
```

**Not for input.** Use assertions for mistakes in the program. A missing file
or a bad value typed by a user needs an `if` and a real error, which stays when
assertions are off.

**Constants can be checked while compiling** with `static assert` (`objfpc`),
which is always on:

```pascal
type
  TColor = (Red, Green, Blue);
static assert(Ord(High(TColor)) = 2, 'TColor changed: update the tables');
```
