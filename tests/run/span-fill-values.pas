{ SpanFill takes any ordinal value for elements of one byte, of whatever
  type: the self-hosted compiler once asked for the element's own type.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/span-fill-values.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/span-fill-values.expected
}
program spanFillValues;
type
  TColor = (red, green, blue);
var
  bytes: array[0..3] of Byte;
  chars: array[0..3] of Char;
  flags: array[0..3] of Boolean;
  c: Char;
  color: TColor;
begin
  SpanFill(bytes, 'a');
  writeln(bytes[0], ' ', bytes[3]);
  c := 'z';
  SpanFill(bytes, c);
  writeln(bytes[0], ' ', bytes[3]);
  color := blue;
  SpanFill(bytes, color);
  writeln(bytes[0], ' ', bytes[3]);
  SpanFill(bytes, true);
  writeln(bytes[0], ' ', bytes[3]);
  SpanFill(chars, 65);
  writeln(chars[0], chars[3]);
  SpanFill(flags, 1);
  writeln(flags[0], ' ', flags[3]);
  SpanCopy(chars, bytes);
  writeln(bytes[0], ' ', bytes[3]);
  SpanCopy('wxyz', chars);
  writeln(chars[0], chars[1], chars[2], chars[3])
end.
