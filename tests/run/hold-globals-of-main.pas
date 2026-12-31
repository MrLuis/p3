{ A dynamic array or string in a global variable that the program's own body
  passes as a const parameter, or part of it as a var parameter or a span, is
  held while the call runs, as when a routine passes it: the callee may resize
  or assign the variable. (It was not, and the callee read freed memory.)
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/hold-globals-of-main.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/hold-globals-of-main.expected
}
{$H+}
program holdglobalsofmain;

type
  TInts = array of Integer;
  TRec = record
    F: TInts;
  end;

var
  G: TInts;
  R: TRec;
  A: array[0..1] of TInts;
  S: string;
  N, K: Integer;

procedure Fill(out X: TInts);
var
  I: Integer;
begin
  SetLength(X, 5);
  for I := 0 to 4 do
    X[I] := I + 10;
end;

procedure Reset;
var
  I: Integer;
begin
  Fill(G);
  Fill(R.F);
  Fill(A[1]);
  S := '';
  for I := 1 to 40 do
    S := S + Chr(Ord('a') + I mod 26);
end;

{ takes the memory that was freed }
procedure Litter;
var
  L: array[0..7] of TInts;
  I, J: Integer;
begin
  for I := 0 to 7 do
  begin
    SetLength(L[I], 5);
    for J := 0 to 4 do
      L[I][J] := -1;
  end;
end;

function Resized(const X: TInts): Integer;
begin
  SetLength(G, N);
  SetLength(R.F, N);
  SetLength(A[1], N);
  Litter;
  Result := Length(X) * 1000 + X[4];
end;

function Cleared(const X: TInts): Integer;
begin
  G := nil;
  Litter;
  Result := Length(X) * 1000 + X[4];
end;

function Text(const X: string): Integer;
begin
  S := '';
  Litter;
  Result := Length(X) * 1000 + Ord(X[40]);
end;

procedure Element(var E: Integer);
begin
  SetLength(G, N);
  Litter;
  E := E + 1;
  WriteLn('element ', E);
end;

function Total(X: specialize TSpan<Integer>): Integer;
var
  I: Integer;
begin
  SetLength(G, N);
  Litter;
  Result := 0;
  for I := 0 to Length(X) - 1 do
    Result := Result + X[I];
end;

begin
  for K := 1 to 3 do
  begin
    case K of
      1: N := 2;
      2: N := 9;
      3: N := 5000;
    end;
    WriteLn('-- ', N);
    Reset;
    WriteLn('resized ', Resized(G));
    Reset;
    WriteLn('of a record ', Resized(R.F));
    Reset;
    WriteLn('of an array ', Resized(A[1]));
    Reset;
    WriteLn('cleared ', Cleared(G));
    Reset;
    WriteLn('string ', Text(S));
    Reset;
    Element(G[4]);
    Reset;
    WriteLn('span ', Total(G[1..4]));
  end;
end.
