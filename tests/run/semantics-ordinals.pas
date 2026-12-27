// The rules of docs/verification-semantics.md about chars, enumerations and case (O5, O7):
// a case takes the first arm with a matching label, ranges and lists included, and does
// nothing when none matches and there is no else; Succ, Pred and Chr work on the ordinal value.
// The errors (Succ of the last value, Chr of 256) are in semantics-errors.pas.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=tp -O2 %s -o %t.tp && %t.tp | FileCheck %s
program semanticsordinals;
type
  Color = (red, green, blue, cyan);
  Level = (low3 = -3, five = 5, six, again = 5); // (numbers of its own)
var
  e: Color;
  v: Level;
  ch: Char;
  i, j: Integer;
begin
  ch := 'a'; e := green; j := 0;
  ch := Succ(ch);
  WriteLn('O7 ', ch, ' ', Ord(ch), ' ', Pred(ch), ' ', Chr(Ord(ch) + 1), ' ', Ord(Succ(e)), Ord(Pred(cyan)));
  // CHECK: O7 b 98 a c 22
  WriteLn('O7c ', ch < 'c', ' ', ch = 'a', ' ', e < blue, ' ', e >= cyan);
  // CHECK: O7c TRUE FALSE TRUE FALSE
  for i := 0 to 12 do
  begin
    case i of
      1, 3: j := j + 1;
      4..6: j := j + 10;
      -2: j := j + 1000;
    else
      j := j + 100
    end;
  end;
  WriteLn('O5 ', j);
  // CHECK: O5 832
  case i of
    99: j := 0;
  end;
  WriteLn('O5n ', j);
  // CHECK: O5n 832
  j := 0;
  case ch of
    'a'..'b': j := 1;
    'c': j := 2;
  end;
  case e of
    red: j := j + 10;
    green, blue: j := j + 20;
  end;
  WriteLn('O5c ', j);
  // CHECK: O5c 21
  // O7: the numbers of an enumeration's values: a value without one has the next, two can
  // share one; a number between them is no value's, but a variable can hold it.
  v := low3;
  WriteLn('O7e ', Ord(v), ' ', Ord(six), ' ', again = five, ' ', v < five, ' ',
          Ord(Low(Level)), ' ', Ord(High(Level)));
  // CHECK: O7e -3 6 TRUE TRUE -3 6
  Inc(v);
  WriteLn('O7g ', Ord(v), ' ', Ord(Level(0)));
  // CHECK: O7g -2 0
{$R-}
  // O7: with {$R-} Chr and Succ wrap in the byte.
  ch := Chr(300);
  WriteLn('O7w ', Ord(ch));
  // CHECK: O7w 44
  ch := #255;
  ch := Succ(ch);
  WriteLn('O7x ', Ord(ch));
  // CHECK: O7x 0
end.
