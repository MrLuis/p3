{ SpanFill takes a value that can be assigned to an element, converted and
  range-checked as there; and, for elements of type char or byte, a
  constant of the other one ('a' for bytes, 65 for chars).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/span-fill-values.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/span-fill-values.expected
  With checks on, a variable out of the element's range stops the program:
  RUN: %p3 --mode=objfpc %S/Inputs/span-fill-range.pas -o %t.range
  RUN: not %t.range 2>&1 | FileCheck %s
  CHECK: Runtime error: value out of range at
  CHECK-SAME: span-fill-range.pas:8:19
}
program spanFillValues;
const
  space = ' ';
  digitZero = 48;
type
  TLetter = 'a'..'z';
var
  bytes: array[0..3] of Byte;
  shorts: array[0..3] of ShortInt;
  chars: array[0..3] of Char;
  flags: array[0..3] of Boolean;
  c: Char;
  n: Integer;
  letter: TLetter;

begin
  { the element's type, or one assignable to it }
  SpanFill(bytes, 7);
  writeln(bytes[0], ' ', bytes[3]);
  n := 200;
  SpanFill(bytes, n);
  writeln(bytes[0], ' ', bytes[3]);
  SpanFill(shorts, -1);
  writeln(shorts[0], ' ', shorts[3]);
  c := 'z';
  SpanFill(chars, c);
  writeln(chars[0], chars[3]);
  letter := 'q';
  SpanFill(chars, letter);
  writeln(chars[0], chars[3]);
  SpanFill(flags, true);
  writeln(flags[0], ' ', flags[3]);
  { a constant char for bytes, a constant integer for chars }
  SpanFill(bytes, 'a');
  writeln(bytes[0], ' ', bytes[3]);
  SpanFill(bytes, space);
  writeln(bytes[0], ' ', bytes[3]);
  SpanFill(chars, 65);
  writeln(chars[0], chars[3]);
  SpanFill(chars, digitZero);
  writeln(chars[0], chars[3]);
  { with checks off a variable's value is cut to the element's size }
  {$R-}{$Q-}
  n := 300;
  SpanFill(bytes, n);
  writeln(bytes[0])
end.
