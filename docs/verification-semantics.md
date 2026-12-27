# What the verifier assumes about Pascal

`p3 verify` turns a routine into logical formulas. A wrong assumption about
what the compiled program does would let it "prove" something false, so each
rule it relies on is written here and shown by a test in `tests/run/`
(`semantics-*.pas`, which cite the rule numbers).

## Integers

| # | Rule |
|---|---|
| T1 | `Integer` and `LongInt` are 32-bit signed in every mode (`maxint` = 2147483647). |
| T2 | Operands narrower than 32 bits (`Byte`, `ShortInt`, `Word`, `SmallInt`, subranges of them) are widened to 32-bit signed before an operator: `Byte(200) + Byte(200)` is 400. |
| T3 | The operation is done in: `Int64` if either operand is `Int64`; `QWord` if either is `QWord` (and the other is not `Int64`); `Cardinal` for two `Cardinal`s, or a `Cardinal` with an unsigned or non-negative constant operand; `Int64` for a `Cardinal` with a signed operand; otherwise 32-bit signed. A `Cardinal` with a `Byte` or a `Word` counts as one with an unsigned operand (`Cardinal(3) - Word(60000)` is a `Cardinal` operation), though T2 widened that `Word` for every other operator. A constant that is not negative takes the `Cardinal` or `QWord` of the other operand, an `Int64` constant too (`qw + Int64(5)` is a `QWord` sum); an `Int64` *variable* with a `QWord` makes an `Int64` operation. |
| T6 | A constant expression has two values. Its *value* is the program's: it is computed in the type of T2–T5 and wraps (or stops, `{$Q+}`) like the same expression on variables, so `Cardinal(1) - 2` is 4294967295 and `Sqr(100000)` stops. The compilers also *fold* it, in 64 bits without wrapping to the narrower type (`Sqr(131070)` folds to 17179344900, `-128 mod 5` to 2, not −3), and the fold, not the value, decides the type of a `Cardinal`/`QWord` operation next to it: a constant takes the `Cardinal` or `QWord` of the other operand when its fold is not negative (and, for a `Cardinal`, at most 4294967295), otherwise the operation is `Int64`; the value of the constant is then converted to that type. So `c + Sqr(131070)` with a `Cardinal` `c` is an `Int64` sum of `c` and −524284, and `c > Sqr(46341)`, whose value is negative, is compared as `Cardinal`s (false for every `c` below 2147488281); `c + (-128 mod 5)` is a `Cardinal` sum of `c` and −3, which wraps. The fold is the same wherever the constant stands; `p3 verify` takes its operand types from it too. Free Pascal differs here (checked with `fpc` 3.2.2, `{$Q-}`, `c = 3`): its constants are exact 64-bit numbers, so `c + Sqr(131070)` is 17179344903 there and −524281 here; the other two results are the same. This is a deliberate difference that stays (a program that depends on it should not rely on either). |
| T7 | A subrange type is computed in its *host* type: `LongInt` when its whole range fits `LongInt`, `Int64` otherwise (`0..4294967295` is an `Int64`, not a `Cardinal`), and it is always signed. So `b * 100000000` for `b: 0..200` wraps in 32 bits, `f + f` for `f: 0..4294967295` does not, and with a `Cardinal` the operation is an `Int64` one (T3). `not`, `shl`, `shr` and `abs` act in the host type. A cast to a subrange (`Small(x)`) is not checked and keeps the host's value (`p3 verify` cuts the number to the host type: 32 or 64 bits), which can be outside the range, as can a subrange variable after a store with `{$R-}`. Such a value is computed as its host type's value, whatever the optimizer knows (check elision uses only what the host type guarantees, never the declared range: `-fno-check-elision` changes nothing); but whether a later store of it is checked depends on the types (a value of subrange type goes unchecked into a variable of a wider subrange, and a cast between subranges keeps the inner type's), so this is not defined here, and `p3 verify` does not model it. |
| T4 | The width of the destination does not widen an operation: `q := x * x` multiplies in 32 bits and overflows for `x` = 100000; `Int64(x) * x` does not. |
| T5 | A typecast of an integer to a whole machine integer type wraps (two's complement), whatever `{$R}` says: `Byte(300)` = 44, `ShortInt(200)` = -56, `Cardinal(-1)` = 4294967295. A typecast to a subrange, a Boolean, a character or an enumeration is not encoded. |

## Arithmetic

| # | Rule |
|---|---|
| A1 | `div` truncates toward zero: `-7 div 2` = -3, `7 div -2` = -3. (SMT-LIB's `div` does not.) |
| A2 | `mod` in `tp` and `objfpc` takes the dividend's sign: `-7 mod 2` = -1, `7 mod -2` = 1. `x mod -1` is 0. |
| A3 | `mod` in ISO mode is never negative: `-7 mod 2` = 1. A divisor of zero or less is an error. |
| A4 | Division or `mod` by zero is an error, whatever `{$Q}` and `{$R}` say. |
| A5 | `Low(T) div -1` is an overflow error, whatever `{$Q}` says. |
| A6 | With `{$Q+}` (the default), `+ - *`, unary `-`, `Abs`, `Sqr`, `Inc` and `Dec` are errors when the result does not fit the operation's type. |
| A7 | With `{$Q-}` or in `unchecked`, they wrap (two's complement), except `Inc` and `Dec` (A13). |
| A8 | `shr` is a logical shift of the widened value: `-7 shr 1` = 2147483644; a `ShortInt` of -1 gives 2147483647. |
| A9 | A shift count is taken modulo the width (32 or 64): `1 shl 33` = 2. |
| A10 | On integers `and`, `or`, `xor` and `not` work on the bits, and both operands are evaluated. |
| A11 | `and`, `or` and `xor` of integers are done in the width of rule T3 (narrower operands are widened first); `not` of a narrower type stays in it: `not Byte(5)` = 250, `not ShortInt(5)` = -6. The verifier writes them with bit vectors (`int2bv`, `bvand`, `bvshl`, `bv2nat`), which both z3 and cvc5 read, and a mask `x and (2^k - 1)` as `mod`. |
| A12 | The unary minus of a `Cardinal` or a `QWord` is done in `Int64`; a `QWord` is first read as an `Int64`: `-Cardinal(5)` = -5, and `-QWord(18446744073709551615)` = 1. |
| A13 | `Inc(v, n)` and `Dec(v, n)` take `n` as an `Int64`. For a `v` narrower than 64 bits the sum is done in the type of rule T3 for `v` and `n`, and the result must fit `v`: if it does not, it is an `EIntOverflow` (with `{$Q+}` as A6 says, and with `{$Q-}` too while `{$R+}` is on, since the store is range-checked); it wraps only with `{$Q-}` and `{$R-}`. For a 64-bit `v` the sum is done in `v`'s own type (`Inc(qw, j)` of a `QWord` and an `Int64` is a `QWord` sum, where `qw + j` is an `Int64` one), and with `{$Q-}` it wraps. |

## Ranges

| # | Rule |
|---|---|
| R1 | With `{$R+}` (the default), storing a value outside the destination's range (subrange, narrower integer, `Cardinal` from a negative) is an error, and so is an index outside an array's bounds. With `{$R-}` neither is checked, and the value is cut to the width of the destination's host type (T7), so a subrange can then hold a value outside its range. `Inc` and `Dec` out of the range of a subrange stop with `{$R+}`: an overflow for a `LongInt` host, a range error for an `Int64` one (A13). |

## Evaluation order

| # | Rule |
|---|---|
| O1 | The operands of an operator, and the arguments of a call, are evaluated left to right. |
| O2 | In `x[i] := e` and `r[i].f := e`, `e` is evaluated before `i`. |
| O3 | `and` and `or` on Booleans evaluate the right operand only if needed. `{$B+}` does not change this. |
| O4 | A `for` loop evaluates its bounds once, at the start; a final value of `maxint` ends normally. The encoder treats the control variable as unknown after the loop. |
| O5 | A `case` takes the first arm with a matching label (a value, a list or a range `a..b`; on an integer, a `Char` or an enumeration) and does nothing when none matches and there is no `else`; in `--mode=iso` no match without an `else` is an error. `p3 verify` encodes a `case` on an integer (a number, not a `Char`, a Boolean or an enumeration yet) as the chain of `if`s over its arms, the selector evaluated once; a string selector or a union pattern is `unknown`. |
| O7 | `Succ`, `Pred` and `Chr` work on the ordinal value. With `{$R+}` `Succ` of the last value of the type, `Pred` of the first and `Chr` of a number above 255 are errors (a range error); with `{$R-}` the value wraps in the byte that holds a `Char` (`Chr(300)` is `#44`, `Succ(#255)` is `#0`). `Ord` of a `Char` or of an enumeration constant is its number; a `Char` and an enumeration have no arithmetic and compare by that number. A cast of an integer to an enumeration is not checked, as one to a subrange (T7), and is cut to 32 bits (a `LongInt`). An enumeration's values can have numbers of their own, `(A = -3, B = 5, C, D = 5)`: one without a number has the next (`C` is 6), and two can share one. `Low` and `High` are the least and the greatest. A number between them that is no value's (a gap) can be in a variable (`Inc`, a `for` loop, a cast): the encoder knows only that the number is from `Low` to `High`. `Succ`, `Pred` and `for ... in` over a type with gaps do not compile. |
| O8 | An assignment to `a[i, j]`, `a[i][j]`, `r.f` or any such place evaluates the value first, then checks it against the type of the place (a range error), then evaluates the indexes from left to right, each checked against its bounds as soon as it is evaluated (`m[i, j]` checks `i` before evaluating `j`), then stores. `Inc(a[i], e)` and `Dec` take the place first and the amount after. An index outside the bounds is an error with `{$R+}` and, with `{$R-}`, writes or reads whatever lies there (not defined here). A whole array or record assigned is copied. `Low(a)` and `High(a)` are the bounds of the first dimension, and `Length(a)` the number of its elements, a `LongInt` (the array is not evaluated). |
| M1 | `FillChar(x, n, v)` writes `n` bytes from the start of `x`, each the low 8 bits of `v`; an `n` of zero or less writes nothing. It is not checked against the size of `x` when it runs, so writing past the end is undefined here. Zeros are the value 0, `False`, `0.0` and the character `#0`. Encoded: any variable, record or array with exactly its size and 0; elements of an array with 0, or (of one byte, 0..255) with any value, when `n` is written as a number of elements (`k * SizeOf(a[0])`). |
| M2 | `Move(a, b, n)` copies `n` bytes as if they were all read before any is written, so `a` and `b` may overlap; an `n` of zero or less copies nothing. Reading or writing past the end is undefined here. Encoded: between arrays of the same elements, for a number of elements. |
| M3 | `forall i in lo..hi: p` in ordinary code is a Boolean: `lo` and `hi` are evaluated once and stored in an `Integer` (a range error if they do not fit), then `p` for `lo`, `lo + 1`, ... until one is `False`. |
| O9 | An object of a class is a heap block that its variable points at; `Create` zeroes its fields, `Free` releases it and leaves the variable pointing at the released block (it is **not** nil), and `x := nil` makes it nil. A field read or written through a nil variable is an error (`use of a nil object reference`); through a variable whose object was freed it is undefined (the block may be reused), so `p3 verify` reports it as failing; `Free` of nil does nothing, `Free` of a freed object frees twice (undefined, reported as failing). `x = nil` and `x <> nil` compare the pointer. Followed only for a local variable of a class whose fields are all numbers, Booleans, characters or enumerations (no `Double`), with no constructor, destructor or `Free` of its own and no interfaces; the variable is never passed, returned, stored, captured or assigned to another variable (any of those is `unknown`), so the object has no other name and no call can change it. |
| O10 | An owned field of a class type (`Next: TNode owned`) holds the object of a local variable, and that object has one owner: giving it to a second owned slot is a runtime error (`an object that has an owner cannot be given to a second one`) and a failed check (`already has an owner`) for `p3 verify`; an object that would own itself, directly or through the objects above it, is an ownership cycle (a runtime error when it is freed: `owned fields form a cycle`), a failed check (`would own itself`). Assigning an owned field (`a.F := nil`, or another variable) frees the object it held, and `Free` of an object frees the objects its owned fields hold, and theirs, so any of them used afterwards is `was freed`; freeing an object that an owner holds frees it twice and is a failed check. Each object variable is a number (its place among the variables met); the owner of each, and each owned slot, hold such a number or 0, and the rules are encoded exactly. Followed only for an object variable that is made once and not in a loop when it is given to an owner (otherwise `unknown`), and an owned field is given a variable, `nil` or `move b.G` (the place `b.G` is left nil and its object has no owner until stored; `move` of a variable needs an owned variable, which is not followed) — not `Create` or a call. |
| O6 | Two `var` parameters can be the same variable. |
| O11 | A number, a field, an element or a character that is an operand or an argument is read when it is evaluated: a call in a later operand does not change it (`i + F` where `F` changes `i`). The elements of an array are read, and written, after its index: `a[F]` is an element of the array that `F` leaves. A whole array, record or string is read when the operation or the call is done, or before, so which value `s + F`, `s[F]` or `P(a, F)` uses when `F` changes `s` or `a` is not defined here, and the routine is `unknown`. What an operation makes (`Copy(s, 1, 3)`) is not the variable any more. |
| S1 | A `Char` or a string literal is taken as a string where a string is wanted (`+`, comparison, assignment, an argument). `+` joins. Strings compare by their bytes as unsigned numbers (`'B' < 'a'`, `Chr(200) > 'x'`), and of two strings that start alike the shorter is smaller. These are the rules of Free Pascal for an `AnsiString` (`string` is one with `{$H+}`; in `objfpc` mode without it, and in `tp`, it is a `ShortString`: S6). |
| S2 | `Length(s)` is a `LongInt`. `Pos(a, b)` is the place of the first `a` in `b` from 1, and 0 when it is not there; the empty string is not found. `UpCase(c)` changes `a` to `z` only. `Copy(s, i, n)`: an `i` below 1 is 1 and `n` stays, a `n` below 1 or an `i` above `Length(s)` gives `''`, a long `n` stops at the end. `Delete(s, i, n)` does nothing when `i` is below 1 or above `Length(s)` or when `n` is below 1, and cuts to the end when `n` is long. `Insert(a, s, i)` takes `i` below 1 as 1 and above `Length(s) + 1` as `Length(s) + 1`. The arguments are `LongInt`s. |
| S3 | `s[i]` is the `i`-th byte, from 1 to `Length(s)`; any other `i` is an error that is not a range error (`string index out of bounds`) with `{$R+}`, and with `{$R-}` reads or writes whatever lies there (not defined here). `s[i] := c` evaluates `c` first, then `i`, as in O8. |
| S5 | `SetLength(s, n)` keeps the first characters; the ones it adds are any (not defined here), and an `n` below 1 gives `''`. `Concat(a, b, ...)` is `a + b + ...`. The integers given to `Copy`, `Delete`, `Insert` and `SetLength` are cut to a `LongInt`: an `Int64` of 4294967297 is 1. An `AnsiString` variable or function result that is not assigned is `''`. A string of more than `MaxInt` characters stops the program (`out of memory in a string`); as with memory that runs out, `p3 verify` does not report it, and takes what follows to be of a string that fits. |
| S6 | A `ShortString` (`string[n]`) follows S1 to S5, with at most `n` characters: `+` of two of them gives at most 255, `SetLength` stops at `n`, and a longer string is cut when it is stored. Encoded, but for a store that may cut and an `Insert` (`a string that may be cut to fit`). |
| S7 | `x in [a, b..c]` evaluates `x` once and is whether `x` is one of the elements; those outside 0..255 are not in the set, and `b..c` with `b` above `c` is empty. Encoded when the set is written there, of constants. |
| S4 | `WriteLn(e:w)` writes `e` as it would without the width, padded on the left with spaces to `w` characters; a `w` below the length, zero or negative, changes nothing. A `Boolean` is `TRUE` or `FALSE`, a `Char` its byte. (Floats are not covered.) |
| C1 | In a `checked` block an overflow, and a number stored into a place it does not fit (a `Byte` that is given 300), stop with an `EIntOverflow` whatever `{$Q}` and `{$R}` say; a subrange still gives its range error when `{$R+}` is on, and is not checked when it is off. In an `unchecked` block neither is an error: the result wraps, also in a store into a narrower number. |
| F1 | `Double` and `Real` are IEEE 754 binary64. `+`, `-`, `*` and `/` round to nearest, ties to even. An integer operand of a real operator (or an integer stored in a `Double`) is converted first, rounded to nearest (a `Int64` above 2^53 loses its low bits), and `i / j` of two integers divides the converted numbers. A `Single` is not encoded: a routine that uses one is `unknown`, and so is a `Trunc`, a `Round` or another real function than `Abs`, `Sqr` and `Sqrt`. |
| F2 | A real result that is too large is an infinity, and `Inf - Inf` or `0 * Inf` is a NaN: neither stops the program, whatever `{$Q}` and `{$R}` say. `Abs` and the unary minus are exact (`-0.0` is a number). |
| F3 | Comparisons are IEEE's: a NaN is not equal to anything, itself included, is not less or greater than anything, and `<>` is true of it; `-0.0 = 0.0`. So `x = x` is not provable of a `Double`. |
| F4 | `/` with a divisor that is zero (`-0.0` too) stops with a `division by zero`, and `Sqrt` of a number below zero with a `'sqrt' of a negative number` (a NaN passes through it). Both are stops only with `{$R+}`; `p3 verify` reports them whatever `{$R}` says, as it does an out of range store. |
| F5 | A refuted claim about a `Double` shows the numbers as their bits: `0x3FF8000000000000` is 1.5; `0.0`, `-0.0`, `Infinity`, `-Infinity` and `NaN` are written out. (A decimal text would depend on the formatting of each compiler.) |

## What follows for the encoder

- It takes the width of each operation from the type checker (T3), never from
  the source types alone.
- It encodes `div` and `mod` with its own definitions (A1–A3).
- It does not rely on an order (O1, O2) where an operand can change what
  another reads: an expression with a call that can write is `unknown`.
- It says nothing of what an `asm` block does: a routine with one, or whose
  body is one, is `unknown`,
  and a caller knows only its contract, which is then assumed, not proved.
- A routine with `var` parameters that could be aliased (O6) is verified
  assuming they are different, and the report says so.
- The checks inside `p` of a `forall` that runs (M3) must hold for every `i` of
  the range, also for those after the first that is `False`.
- A value of a subrange or an enumeration can be outside its type (R1, T7), so a
  proof that is used to remove checks (`--write-elision`, `--emit-smt
  --fverify-strict`) also asks for what is otherwise assumed: that a value
  converted to such a type fits, that a value or an array given to a routine,
  copied or returned holds values of its type, and that a `for` loop's bounds
  fit its variable. The routine's own parameters are checked when the program
  runs, by the entry the compiler makes (O6 too).
- `{$R-}` and `{$Q-}` code is checked against the rules in force there: an
  unchecked index is still an obligation, because it is undefined behavior.
