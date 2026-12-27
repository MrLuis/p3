{ The initial value of a typed constant, of an element or of a field can start
  with a parenthesis and go on after it: (0, (1 shl 2) or (1 shl 3)). A
  parenthesis around a whole element is still just that, or the list of an
  inner array.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/typedconst-paren.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/typedconst-paren.expected
}
program typedconstparen;
type
  TR = record
    X, Y: longint;
  end;
  TGrid = array[0..1, 0..1] of longint;
  TE = (ea, eb);
  TProc = procedure;
const
  K = 3;

procedure Hello;
begin
  writeln('hello');
end;

const
  A: array[0..1] of longint = (0, (1 shl 2) or (1 shl 3));
  B: array[0..1] of longint = ((1 + 2) * 3, 4);
  C: array[0..2] of longint = ((5), ((6)), (K));
  D: TGrid = (((1 + 1) * 2, (3)), (4, (5) - 1));
  E: TR = (X: (1 + 2) * 2; Y: (7));
  F: array[0..1] of TR = ((X: (1) + 1; Y: 2), (X: 3; Y: ((4) + 1) * 2));
  G: array[0..1] of double = ((1.5 + 2) / 2, (3));
  H: array[0..1] of string[10] = (('ab') + 'c', ('d'));
  J: array[0..2] of boolean = ((1 < 2) and true, (false), (K) = 3);
  L: array[0..1] of TE = ((ea), TE((1)));
  M: longint = (1 + 2) * 3;
  N: longint = (5);
  O: array[0..1] of char = (('a'), (#66));
  P: TProc = (@Hello);
  PA: array[0..1] of TProc = ((nil), ((@Hello)));
  { one element: a value, or the list of the only inner array }
  Q: array[0..0] of longint = ((1 + 1) * 2);
  R: array[0..0, 0..0] of longint = ((5));
  S: array[0..0, 0..0] of longint = (((5)));
  T: array[0..0, 0..0] of longint = (((5) + 1));
var
  V: longint = (K + 1) * (K - 1);

begin
  writeln(A[1], ' ', B[0], ' ', C[0], C[1], C[2]);
  writeln(D[0, 0], D[0, 1], D[1, 0], D[1, 1], ' ', E.X, E.Y);
  writeln(F[0].X, F[0].Y, F[1].X, ' ', F[1].Y);
  writeln(G[0]:0:2, ' ', G[1]:0:2, ' ', H[0], H[1]);
  writeln(J[0], ' ', J[1], ' ', J[2], ' ', L[0], L[1]);
  writeln(M, N, O[0], O[1], ' ', V);
  writeln(Q[0], R[0, 0], S[0, 0], T[0, 0]);
  P;
  PA[1];
  writeln(Assigned(PA[0]));
end.
