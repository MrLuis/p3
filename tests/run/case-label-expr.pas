{ A case label is any constant expression, as in Free Pascal: Ord('x'),
  a typecast, Succ(K), (1 shl 2) or 1; alone, in a list or a range; in a
  variant record and, in objfpc, in a case expression and a string case.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/case-label-expr.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/case-label-expr.expected
}
program caselabelexpr;
type
  TE = (ea, eb, ec);
  TPart = record
    case Tag: longint of
      Ord('i'): (I: longint);
      Ord('i') + 1, (200): (B: array[0..3] of byte);
  end;
  TShape = union
    Circle(R: longint);
    Rect(W, H: longint);
    Empty;
  end;
const
  K = 5;
  Prefix = 'ab';

function F(N: longint): longint;
begin
  case N of
    Ord('x'): F := 1;
    Ord('a')..Ord('c'), Ord('z'): F := 2;
    Ord(eb) + 10: F := 3;
    Succ(K): F := 4;
    longint(40): F := 5;
    (50): F := 6;
    (51) + 1..(60): F := 7;
    -1: F := 8;
    -(2): F := 9;
    SizeOf(longint) * 100: F := 10;
    Low(byte): F := 11;
    Abs(-70): F := 12;
    Length('abcdefg') + 70: F := 13;
    not 5: F := 14;
    (1 shl 10) or 1: F := 15;
  else
    F := 0;
  end;
end;

function G(C: char): longint;
begin
  case C of
    Chr(65): G := 1;
    char(66)..Chr(68): G := 2;
    #9: G := 3;
  else
    G := 0;
  end;
end;

function H(E: TE): longint;
begin
  H := 9;
  case E of
    TE(0): H := 1;
    Succ(ea): H := 2;
    High(TE): H := 3;
  end;
end;

function Digit(Q: qword): boolean;
begin
  case Q of
    qword(0)..qword(9): Digit := true;
  else
    Digit := false;
  end;
end;

function Name(const S: string): longint;
begin
  Result := case S of
    Prefix + 'c': 1;
    Chr(65): 2;
  else 0;
  end;
end;

{ In a case on a union, names in parentheses are still a pattern. }
function Area(const S: TShape): longint;
begin
  case S of
    Circle(R): Result := R * R * 3;
    Rect(W, _): Result := W;
    Empty: Result := 0;
  end;
end;

var
  P: TPart;
  N: longint;
begin
  writeln(F(120), ' ', F(98), ' ', F(122), ' ', F(11), ' ', F(6), ' ', F(40),
          ' ', F(50), ' ', F(55), ' ', F(-1), ' ', F(-2), ' ', F(400), ' ',
          F(0), ' ', F(70), ' ', F(77), ' ', F(-6), ' ', F(1025), ' ', F(999));
  writeln(G('A'), G('C'), G(#9), G('z'), ' ', H(ea), H(eb), H(ec));
  writeln(Digit(3), ' ', Digit(10), ' ', Name('abc'), Name('A'), Name('b'));
  P.Tag := Ord('j');
  P.I := 258;
  writeln(P.B[0], ' ', P.B[1]);
  N := K;
  N := case N of Ord('a'): 1; K * 1: 2; else 3; end;
  writeln(N, ' ', Area(Circle(2)), ' ', Area(Rect(7, 1)), ' ', Area(Empty));
end.
