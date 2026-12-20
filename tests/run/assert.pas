// Assert (Free Pascal): off unless --fassertions or {$C+} says so; then a
// false condition raises EAssertionFailed (objfpc), with the message and the
// place. The message is evaluated only when the condition is false.
// RUN: %p3 --mode=objfpc %s -o %t
// RUN: not %t 2>&1 | FileCheck %s --check-prefixes=CHECK,OFF
// RUN: %p3 --mode=objfpc -O2 --fassertions %s -o %t.on
// RUN: not %t.on 2>&1 | FileCheck %s --check-prefix=ON
program assertdemo;
{$H+}
var
  calls, x: Integer;

function Message: string;
begin
  Inc(calls);
  Result := 'x is ' + 'small';
end;

function Seen(b: Boolean): Boolean;
begin
  Write('[cond] ');
  Result := b;
end;

procedure SwitchedOff;
begin
  {$push}{$C-}
  Assert(Seen(False), 'never');
  {$pop}
end;

begin
  x := 1;
  Assert(Seen(False), 'by default');
  WriteLn('default is off');
  {$C+}
  SwitchedOff;
  Assert(x = 1, Message);
  WriteLn('messages made: ', calls);
  try
    Assert(x = 2, Message);
  except
    on E: EAssertionFailed do WriteLn(E.ClassName, ': ', E.Message);
  end;
  try
    Assert(x = 2);
  except
    on E: Exception do WriteLn(E.Message);
  end;
  try
    Assert(False, 'c');
  except
    on E: Exception do WriteLn(E.Message);
  end;
  try
    Assert(False, '');
  except
    on E: Exception do WriteLn(E.Message);
  end;
  {$ASSERTIONS OFF}
  Assert(False);
  {$ASSERTIONS ON}
  WriteLn('end');
  Assert(x = 3, 'unhandled');
end.

// OFF:      default is off
// CHECK:    messages made: 0
// CHECK-NEXT: EAssertionFailed: x is small (assert.pas, line [[#]])
// CHECK-NEXT: Assertion failed (assert.pas, line [[#]])
// CHECK-NEXT: c (assert.pas, line [[#]])
// CHECK-NEXT: Assertion failed (assert.pas, line [[#]])
// CHECK-NEXT: end
// CHECK-NEXT: Runtime error: unhandled exception EAssertionFailed at {{.*}}assert.pas:[[#]]:{{[0-9]+}}: unhandled (assert.pas, line [[#]])
// ON: [cond] Runtime error: unhandled exception EAssertionFailed at {{.*}}: by default (assert.pas, line [[#]])
