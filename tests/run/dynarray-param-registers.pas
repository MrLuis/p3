{ An optimized routine keeps the pointer and the length of a value or const
  parameter that is a dynamic array in registers (see dynarray-registers.pas
  for its own variables). Its caller's array may be resized during the call:
  the parameter stays the array that was passed, of the length it had. A var
  parameter follows the caller's variable.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/dynarray-param-registers.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/dynarray-param-registers.expected
  RUN: %p3 --mode=objfpc -O2 -fno-check-elision %s -o %t.checks
  RUN: %t.checks | diff - %S/dynarray-param-registers.expected
  RUN: not %t.fast 1 2>&1 | FileCheck %s --check-prefix=CONST
  RUN: not %t.fast 2 2>&1 | FileCheck %s --check-prefix=CONST
  RUN: not %t.fast 3 2>&1 | FileCheck %s --check-prefix=CONST
  RUN: not %t.fast 4 2>&1 | FileCheck %s --check-prefix=VALUE
  RUN: not %t.fast 5 2>&1 | FileCheck %s --check-prefix=VALUE
  RUN: not %t.fast 6 2>&1 | FileCheck %s --check-prefix=VALUE
  RUN: not %t.fast 7 2>&1 | FileCheck %s --check-prefix=VAR
}
{$H+}
program dynarrayparamregisters;
uses SysUtils;

type
  TInts = array of Integer;
  TRec = record
    F: TInts;
  end;
  TLook = function(const A: TInts): Integer;
  TBox = class
    FItems: TInts;
    R: TRec;
    procedure Go;
    function Look(const A: TInts): Integer; virtual;
    property Items: TInts read FItems write FItems;
  end;
  TKid = class(TBox)
    function Look(const A: TInts): Integer; override;
  end;

var
  G, H: TInts;
  Rec: TRec;
  Arr: array[0..1] of TInts;
  Grid: array of TInts;
  Box: TBox;
  N: Integer;

{ every array that a call below passes gets N elements }
procedure Change;
begin
  SetLength(G, N);
  SetLength(H, N);
  SetLength(Rec.F, N);
  SetLength(Arr[1], N);
  SetLength(Grid[1], N);
  SetLength(Box.FItems, N);
  SetLength(Box.R.F, N);
end;

procedure Fill(out A: TInts);
var
  I: Integer;
begin
  SetLength(A, 5);
  for I := 0 to 4 do
    A[I] := I + 10;
end;

procedure Reset;
begin
  Fill(G);
  Fill(H);
  Fill(Rec.F);
  Fill(Arr[1]);
  Fill(Grid[1]);
  Fill(Box.FItems);
  Fill(Box.R.F);
end;

{ length before, length after, last index, last element }
function See(const A: TInts): Integer;
var
  Before: Integer;
begin
  Before := Length(A);
  Change;
  Result := Before * 100000 + Length(A) * 10000 + High(A) * 1000 + A[High(A)];
end;

function SeeValue(A: TInts): Integer;
var
  Before: Integer;
begin
  Before := Length(A);
  Change;
  Result := Before * 100000 + Length(A) * 10000 + High(A) * 1000 + A[High(A)];
end;

function Pass(const A: TInts): Integer;
begin
  Result := See(A);
end;

function PassValue(A: TInts): Integer;
begin
  Result := See(A);
end;

function Both(const A: TInts; var B: TInts): Integer;
begin
  SetLength(B, N);
  B[0] := 1;
  Result := Length(A) * 100000 + A[0] * 1000 + Length(B) * 10 + B[0];
end;

function TBox.Look(const A: TInts): Integer;
begin
  Result := See(A);
end;

function TKid.Look(const A: TInts): Integer;
begin
  Change;
  Result := inherited Look(A) + 1;
end;

procedure TBox.Go;
begin
  Reset;
  WriteLn('field ', See(FItems));
  Reset;
  WriteLn('record ', See(R.F));
  Reset;
  WriteLn('property ', See(Items));
  Reset;
  WriteLn('field by value ', SeeValue(FItems));
end;

procedure Captured;
var
  L: TInts;

  procedure Inner;
  begin
    SetLength(L, N);
  end;

  function SeeLocal(const A: TInts): Integer;
  begin
    Inner;
    Result := Length(A) * 1000 + A[High(A)];
  end;

begin
  Fill(L);
  WriteLn('captured ', SeeLocal(L));
  Fill(L);
  WriteLn('const and var ', Both(L, L));
end;

procedure Callers;
var
  F: TLook;
begin
  WriteLn('-- ', N);
  Reset;
  WriteLn('global ', See(G));
  Reset;
  WriteLn('by value ', SeeValue(G));
  Reset;
  WriteLn('passed on ', Pass(G), ' ', PassValue(H));
  Reset;
  WriteLn('of a record ', See(Rec.F));
  Reset;
  WriteLn('element ', See(Arr[1]));
  Reset;
  WriteLn('of the grid ', See(Grid[1]));
  Reset;
  WriteLn('of an object ', See(Box.FItems));
  Reset;
  WriteLn('of its record ', See(Box.R.F));
  Reset;
  WriteLn('virtual ', Box.Look(G));
  Reset;
  F := @See;
  WriteLn('variable ', F(G));
  Reset;
  WriteLn('conditional ', See(if N > 0 then G else H));
  Reset;
  WriteLn('const and var ', Both(G, G));
  Box.Go;
  Captured;
end;

{ routines that change their own parameter }
function Changed(A: TInts; Kind: Integer): Integer;
var
  I: Integer;
begin
  case Kind of
    0: SetLength(A, 2);
    1: SetLength(A, 9);
    2: A := nil;
    3: A := G;
    4: A := Copy(A, 1, 3);
    5: A[0] := 50; { the caller's too: one array }
    6: Fill(A);
    7: A := [7, 8];
  end;
  Result := 0;
  I := 0;
  while I < Length(A) do
  begin
    Result := Result + A[I];
    I := I + 1;
  end;
  Result := Result * 100 + Length(A);
end;

function ChangedInside(A: TInts): Integer;

  procedure Inner;
  begin
    SetLength(A, Length(A) + 1);
    A[High(A)] := 40;
  end;

begin
  Inner;
  Inner;
  Result := A[High(A)] + Length(A);
end;

function ChangedByPointer(A: TInts): Integer;
var
  P: ^TInts;
begin
  P := @A;
  SetLength(P^, 3);
  Result := Length(A) * 100 + A[High(A)];
end;

function ChangedInTry(A: TInts): Integer;
begin
  try
    SetLength(A, 7);
    A[6] := 5;
    raise Exception.Create('x');
  except
    Result := Length(A) * 100 + A[6];
  end;
end;

function Shorter(A: TInts): TInts;
begin
  if Length(A) < 3 then
    Exit(A);
  SetLength(A, Length(A) - 1);
  A[High(A)] := Length(A);
  Result := Shorter(A);
end;

{ no call and only its own variables written: the caller's reference will do }
function Borrowed(A: TInts; const B: TInts): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(A) do
    if I < Length(B) then
      Result := Result + A[I] * B[I]
    else
      Result := Result + A[I];
end;

{ the checks }
procedure WrongConst(const A: TInts; I: Integer);
begin
  Change;
  WriteLn(A[I]);
  // CONST: array index out of bounds at {{.*}}dynarray-param-registers.pas:[[@LINE-1]]:
end;

procedure WrongValue(A: TInts; I, Size: Integer);
begin
  SetLength(A, Size);
  WriteLn(A[I]);
  // VALUE: array index out of bounds at {{.*}}dynarray-param-registers.pas:[[@LINE-1]]:
end;

procedure WrongVar(var A: TInts; I: Integer);
begin
  A[I] := 1;
  Change;
  WriteLn(A[I]);
  // VAR: array index out of bounds at {{.*}}dynarray-param-registers.pas:[[@LINE-1]]:
end;

var
  K: Integer;
begin
  SetLength(Grid, 2);
  Box := TKid.Create;
  Reset;
  N := 2;
  if ParamCount > 0 then
  begin
    case StrToInt(ParamStr(1)) of
      1: WrongConst(G, 5);
      2: WrongConst(G, -1);
      3: WrongConst(nil, 0);
      4: WrongValue(G, 4, 4);
      5: WrongValue(G, -1, 9);
      6: WrongValue(G, 0, 0);
      7: WrongVar(G, 4);
    end;
    Halt(0);
  end;
  Callers;
  N := 9;
  Callers;
  N := 5000;
  Callers;
  Reset;
  for K := 0 to 8 do
    WriteLn('changed ', K, ' ', Changed(H, K), ' ', Length(H), ' ', H[0]);
  WriteLn('inside ', ChangedInside(G), ' ', Length(G));
  WriteLn('pointer ', ChangedByPointer(G), ' ', Length(G));
  WriteLn('try ', ChangedInTry(G), ' ', Length(G));
  WriteLn('shorter ', Length(Shorter(G)), ' ', Length(G), ' ', G[4]);
  WriteLn('borrowed ', Borrowed(G, Copy(G, 0, 3)), ' ', Borrowed(nil, G));
  Box.Free;
end.
