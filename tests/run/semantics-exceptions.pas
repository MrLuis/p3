// raise, try, Write and WriteLn (O17 of docs/verification-semantics.md): what p3 verify
// relies on is printed here.
// RUN: rm -rf %t && mkdir %t
// RUN: %p3 --mode=objfpc %s -o %t/a && %t/a | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t/b && %t/b | FileCheck %s
// RUN: %p3 --mode=objfpc -dRANGE %s -o %t/c && not %t/c 2>&1 | FileCheck %s --check-prefix=RANGE
// RUN: %p3 --mode=objfpc -dNOTHING %s -o %t/d && not %t/d 2>&1 | FileCheck %s --check-prefix=NIL
program semanticsexceptions;
{$H+}
uses SysUtils;
type
  EMine = class(Exception) end;
  EOther = class(Exception) end;
var
  G, Zero: Integer;

procedure Work(var X: Integer; Which: Integer);
begin
  X := 10;
  G := G + 1;
  if Which = 1 then
    raise EMine.Create('mine');
  if Which = 2 then
    raise EOther.CreateFmt('%d', [Which]);
  X := 20;
end;

function Show(X: Integer): Integer;
begin
  WriteLn('show ', X);
  Show := X;
end;

function Fin(X: Integer): Integer;
begin
  Result := 1;
  try
    if X > 0 then Exit(5);
    Result := 2;
  finally
    Result := Result + 100;
  end;
  Result := Result + 1000;
end;

function InLoop: Integer;
var I: Integer;
begin
  Result := 0;
  for I := 1 to 5 do
    try
      if I = 2 then Continue;
      if I = 4 then Break;
      Result := Result + 1;
    finally
      Result := Result + 10;
    end;
end;

procedure Handlers(Which: Integer);
var X, Y: Integer;
begin
  X := 0; Y := 0;
  try
    try
      Work(X, Which);
      Y := 1;
    except
      on E: EMine do Y := 2;
    end;
    Y := Y + 10;
  except
    on E: Exception do Y := Y + 100;
  end;
  WriteLn('O17c ', X, ' ', Y);
end;

function Again: Integer;
begin
  Result := 0;
  try
    try
      raise EMine.Create('x');
    except
      Result := 1;
      raise;
    end;
    Result := 7;
  except
    on E: Exception do
      if E is EMine then Result := Result + 1;
  end;
end;

function Quotient: Integer;
begin
  Result := 0;
  try
    Result := 5 div Zero;
  except
    on EDivByZero do Result := 3;
  end;
end;

{ (these are not taken by the handler) }
{$IFDEF RANGE}
procedure Uncaught;
var A: array[1..3] of Integer; I: Integer;
begin
  I := 9 + Zero;
  try A[I] := 1; WriteLn(A[I]); except WriteLn('caught'); end;
end;
{$ELSE}
procedure Uncaught;
var N: Exception;
begin
  N := nil;
  try if Zero = 0 then raise N; except WriteLn('caught'); end;
end;
{$ENDIF}

begin
  Zero := 0;
{$IF DEFINED(RANGE) OR DEFINED(NOTHING)}
  Uncaught;
{$ELSE}
  if Zero = 1 then Uncaught;
  WriteLn('O17a ', Fin(1), ' ', Fin(0));
  // CHECK: O17a 105 1102
  WriteLn('O17b ', InLoop);
  // CHECK-NEXT: O17b 42
  Handlers(0); Handlers(1); Handlers(2);
  // CHECK-NEXT: O17c 20 11
  // CHECK-NEXT: O17c 10 12
  // CHECK-NEXT: O17c 10 100
  WriteLn('O17d ', Again, ' ', Quotient, ' ', G);
  // CHECK-NEXT: O17d 2 3 3
  WriteLn('O17e ', Show(1), ' ', Show(2));
  // CHECK-NEXT: O17e show 1
  // CHECK-NEXT: 1 show 2
  // CHECK-NEXT: 2
  WriteLn('O17f', 7:0, 7:-3, 'ab':1, 1.5:0:-2);
  // CHECK-NEXT: O17f77ab
{$ENDIF}
end.
// RANGE-NOT: caught
// RANGE: Runtime error: array index out of bounds
// NIL-NOT: caught
// NIL: Runtime error: 'raise' of a nil object
