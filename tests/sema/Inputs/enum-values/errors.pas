{ Errors in the numbers of enumeration values, and what an enumeration whose
  numbers have gaps does not allow. }
program err;
type
  TGap = (A = 1, B = 5, C);
  TBig = (D = 2147483648, E2);
  TOver = (F = 2147483647, G);
  TReal = (H = 1.5);
  TStr = (I1 = 'ab');
  TChr = (J = 'x', K);
  TBool = (L = true);
  TOther = (M = A);
  TAdd = (N = Ord(A) + 1, O = N, P = Q1);
  TNeg = (R = -1, S);
  TSetNeg = set of TNeg;
  TSetBig = set of (T1 = 256);
  TQ = (U = $FFFFFFFFFFFFFFFF);
  TSb = A..B;
  TDup = (V = 1, V = 2);
var
  X: TGap;
  Y: longint;
  Z: TGap;
  Sb: TSb;
begin
  Y := Ord(Succ(X)) + Ord(Pred(X));
  for X in TGap do writeln(X);
  for Sb in TSb do writeln(Sb);
  case X of A: ; B: ; B: ; end;
  Y := case X of A: 1; C: 2; end;
  X := 5;
  X := D;
end.
