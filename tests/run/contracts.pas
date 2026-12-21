// requires and ensures at run time: off unless {$contracts on} or
// --fcontracts; a false one raises EAssertionFailed, naming the routine and
// the clause's line. ensures runs on every normal exit, not when an
// exception leaves; old(x) is x's value at the start.
// RUN: %p3 --mode=objfpc %s -o %t
// RUN: not %t 2>&1 | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2
// RUN: not %t.o2 2>&1 | FileCheck %s
program contractsrun;
{$H+}
{$contracts on}
var
  Balance, Calls: Integer;
  Log: string;

function Small(n: Integer): Boolean;
begin Inc(Calls); Result := n < 100; end;

procedure Withdraw(Amount: Integer);
  requires (Amount > 0) and (Amount <= Balance);
  ensures Balance = old(Balance) - Amount;
begin
  Balance := Balance - Amount;
end;

function Broken(n: Integer): Integer;
  requires Small(n);
  ensures Result = n * 2;
begin
  if n > 5 then Exit(n * 2);
  try
    Exit(n * 3);
  finally
    Log := Log + 'f';
  end;
end;

procedure Raises(var n: Integer);
  ensures n = 0;
begin
  n := 5;
  raise Exception.Create('boom');
end;

function Greet(const Name: string): string;
  requires Length(Name) > 0;
  ensures Length(Result) = old(Length(Name)) + 3;
var s: string;
begin
  s := 'Hi ' + Name;
  Result := s;
end;

procedure Fill(var A: array of Integer);
  requires High(A) >= 0;
  ensures A[0] = old(A[0]) + 1;
var s: string;
begin
  s := 'managed local';
  Inc(A[0]);
end;

type
  TCounter = class
    N: Integer;
    procedure Add(k: Integer);
  end;

procedure TCounter.Add(k: Integer);
  requires k > 0;
  ensures N = old(N) + k;
begin
  if k < 10 then N := N + k;
end;

{$contracts off}
procedure Unchecked(n: Integer);
  requires n > 0;
begin end;
{$contracts on}

procedure Attempt(n: Integer);
begin
  try
    case n of
      1: Withdraw(0);
      2: Broken(1);
      3: WriteLn(Broken(7));
      4: Broken(200);
      5: Greet('');
    end;
  except
    on E: EAssertionFailed do WriteLn(E.Message);
  end;
end;

var
  i, x: Integer;
  C: TCounter;
  Items: array[0..1] of Integer;
begin
  Balance := 10;
  Withdraw(3);
  WriteLn(Balance);
  for i := 1 to 5 do Attempt(i);
  WriteLn('finally ran: ', Log, ', requires calls: ', Calls);
  try Raises(x); except on E: Exception do WriteLn(E.Message); end;
  WriteLn(Greet('Ana'));
  Fill(Items);
  C := TCounter.Create;
  C.Add(2);
  Unchecked(-1);
  WriteLn(Items[0], ' ', C.N);
  C.Add(50);
end.

// CHECK:      7
// CHECK-NEXT: Precondition of Withdraw failed (contracts.pas, line [[#]])
// CHECK-NEXT: Postcondition of Broken failed (contracts.pas, line [[#]])
// CHECK-NEXT: 14
// CHECK-NEXT: Precondition of Broken failed (contracts.pas, line [[#]])
// CHECK-NEXT: Precondition of Greet failed (contracts.pas, line [[#]])
// CHECK-NEXT: finally ran: f, requires calls: 3
// CHECK-NEXT: boom
// CHECK-NEXT: Hi Ana
// CHECK-NEXT: 1 2
// CHECK-NEXT: Runtime error: unhandled exception EAssertionFailed at {{.*}}: Postcondition of Add failed (contracts.pas, line [[#]])
