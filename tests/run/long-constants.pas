{ Copy, Concat, Pos and + take a string constant of more than 255 characters as it
  is, as Free Pascal does with long strings: what they make from it is an AnsiString.
  It used to be a short string, which lost all after the 255th character without an
  error.

  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/long-constants.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/long-constants.expected
}
program longconstants;
{$H+}
const
  D = 'abcdefghijklmnopqrstuvwxyz0123456789ABCD';
  C = D + D + D + D + D + D + D + D + D + D;
  L = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnop';
  N = 'abcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmnopqrstuvwxyz0123456789ABCDabcdefghijklmno';
type
  TShort = string[20];

function Len(const S: string): Integer;
begin
  Len := Length(S);
end;

var
  S, T: string;
  I: Integer;
  Ch: Char;
  Sh: TShort;
begin
  S := C;
  I := 2;
  Ch := 'z';
  Sh := 'short';
  WriteLn('length    ', Length(C), ' ', Length(L), ' ', Length(N));
  WriteLn('copy      ', Length(Copy(C, 2, MaxInt)), ' ', Length(Copy(L, 1, 300)), ' ',
          Length(Copy(N, 1, 300)));
  WriteLn('           ', Copy(C, 300, 5), ' ', Copy(C, I + 390, 20), ' ', Copy(C, 401, 3), '|');
  T := Copy(C, 1, 400);
  WriteLn('assigned  ', Length(T), ' ', T = S, ' ', C = Copy(C, 1, 400));
  WriteLn('plus      ', Length(C + Copy(C, 2, MaxInt)), ' ', Length(C + Ch), ' ', Length(Ch + C),
          ' ', Length(C + Sh), ' ', Length(Sh + C), ' ', Length(C + Ch + Ch), ' ', Length(L + Ch));
  T := C + Ch;
  WriteLn('           ', Length(T), ' ', T = S + 'z', ' ', C + Ch = S + Ch);
  WriteLn('concat    ', Length(Concat(C, 'x')), ' ', Length(Concat(C, C)), ' ',
          Length(Concat(C, Ch)), ' ', Length(Concat(Sh, C)), ' ', Length(Concat(C)), ' ',
          Length(Concat(Ch, C, Ch)));
  WriteLn('pos       ', Pos('zA', C + 'zA'), ' ', Pos(Ch + 'A', C + Ch + 'A'), ' ', Pos(C, Sh + C),
          ' ', Pos(C + 'A', C), ' ', Pos(C, C), ' ', Pos(Sh, C), ' ', Pos(C, Sh));
  WriteLn('parameter ', Len(Copy(C, 2, 999)), ' ', Len(C + Ch));
  { into a short string, it is cut to fit }
  Sh := Copy(C, 300, 50);
  WriteLn('short     ', Sh);
end.
