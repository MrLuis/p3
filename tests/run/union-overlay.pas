{ The payloads of a union's variants share one place after the tag (G3 of
  localdocs/todo.md): the size is the tag plus the largest payload, not the
  sum, and the managed payloads (strings, dynamic arrays) are released,
  copied and counted by the tag. Each case is built so that a payload read
  as another variant's, or released twice, or not at all, shows.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/union-overlay.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/union-overlay.expected
  RUN: %p3 --mode=objfpc -g %s -o %t.dbg
  RUN: %t.dbg | diff - %S/union-overlay.expected
}
program unionoverlay;
{$H+}

uses sysutils;

type
  TInts = array of integer;

  { three variants of four Int64 and an empty one: 8 + 32 }
  TWide = union
    A(P, Q, R, S: Int64);
    B(P, Q, R, S: Int64);
    C(P, Q, R, S: Int64);
    Empty;
  end;

  TShape = union
    Circle(Radius: Double);
    Rect(W, H: Double);
    Named(Name: string; Sides: integer);
    Point;
  end;

  TValue = union
    Num(N: Int64);
    Text(S: string);
    List(Items: TInts);
    Nothing;
  end;

  TBox = record
    Id: integer;
    V: TValue;
  end;

  generic TResult<T, E> = union
    Ok(Value: T);
    Err(Error: E);
  end;
  TParse = specialize TResult<integer, string>;

function Describe(const V: TValue): string;
var
  I, Sum: integer;
begin
  case V of
    Num(N): Result := 'num ' + IntToStr(N);
    Text(S): Result := 'text ' + S;
    List(Items):
      begin
        Sum := 0;
        for I := 0 to High(Items) do
          Sum := Sum + Items[I];
        Result := 'list ' + IntToStr(Length(Items)) + ' sum ' + IntToStr(Sum);
      end;
    Nothing: Result := 'nothing';
  end;
end;

function Make(K: integer; const S: string): TValue;
var
  L: TInts;
  I: integer;
begin
  case K mod 4 of
    0: Result := Num(Int64(K) * 1000000007);
    1: Result := Text(S + IntToStr(K));
    2:
      begin
        SetLength(L, K mod 5 + 1);
        for I := 0 to High(L) do
          L[I] := I + K;
        Result := List(L);
      end;
    else Result := Nothing;
  end;
end;

function Parse(const S: string): TParse;
begin
  if S = '' then
    Result := Err('empty')
  else
    Result := Ok(Length(S));
end;

var
  W: TWide;
  Sh: TShape;
  V, V2: TValue;
  Box: TBox;
  Boxes: array of TBox;
  Vs: array[0..5] of TValue;
  I, N: integer;
  Total: Int64;
  P: TParse;
begin
  { sizes: the tag, padding, the largest payload }
  WriteLn('wide ', SizeOf(TWide), ' shape ', SizeOf(TShape),
          ' value ', SizeOf(TValue));

  { the payloads share their place: the second variant's data is its own }
  W := B(1, 2, 3, 4);
  case W of
    A(P1, Q1, R1, S1): WriteLn('A ', P1 + Q1 + R1 + S1);
    B(P1, Q1, R1, S1): WriteLn('B ', P1 + Q1 + R1 + S1);
    C(P1, Q1, R1, S1): WriteLn('C ', P1 + Q1 + R1 + S1);
    Empty: WriteLn('empty');
  end;
  W := Empty;
  case W of
    Empty: WriteLn('empty');
    else WriteLn('?');
  end;

  { variants of other types, one after the other, in one variable }
  Sh := Named('hello', 3);
  Sh := Circle(2.5);
  case Sh of
    Circle(R): WriteLn('circle ', R:0:1);
    else WriteLn('?');
  end;
  Sh := Rect(2, 3);
  Sh := Named('x' + 'y', 4);
  case Sh of
    Named(Nm, Sd): WriteLn(Nm, ' ', Sd);
    else WriteLn('?');
  end;
  Sh := Point;
  case Sh of
    Point: WriteLn('point');
    else WriteLn('?');
  end;

  { managed payloads, assigned over each other, copied, in arrays }
  for I := 0 to 5 do
    Vs[I] := Make(I, 'item');
  for I := 0 to 5 do
    WriteLn(I, ' ', Describe(Vs[I]));
  V := Vs[2];
  Vs[2] := Vs[1];
  Vs[1] := V;
  V2 := Vs[1];
  Vs[1] := Nothing;
  WriteLn(Describe(Vs[1]), ', ', Describe(Vs[2]), ', ', Describe(V2));

  { in a record and in a dynamic array of records }
  Box.Id := 7;
  Box.V := Make(1, 'in a box ');
  WriteLn(Box.Id, ' ', Describe(Box.V));
  SetLength(Boxes, 6);
  for I := 0 to High(Boxes) do
  begin
    Boxes[I].Id := I;
    Boxes[I].V := Make(I + 5, 'boxed ');
  end;
  SetLength(Boxes, 3);
  SetLength(Boxes, 8);
  for I := 0 to High(Boxes) do
    WriteLn(Boxes[I].Id, ' ', Describe(Boxes[I].V));

  { many values built and dropped: a payload not released shows as memory }
  Total := 0;
  for N := 1 to 200000 do
  begin
    V := Make(N, 'a string long enough to take a block of its own, number ');
    V2 := V;
    if N mod 4 = 1 then
      Total := Total + Length(Describe(V2));
  end;
  WriteLn('total ', Total);

  { generic unions }
  P := Parse('abc');
  case P of
    Ok(Val): WriteLn('ok ', Val);
    Err(Er): WriteLn('err ', Er);
  end;
  P := Parse('');
  case P of
    Ok(Val): WriteLn('ok ', Val);
    Err(Er): WriteLn('err ', Er);
  end;
end.
