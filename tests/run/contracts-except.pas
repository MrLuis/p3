// ensures after a handled exception: it reads the variables as the try left
// them, so a variable that only the ensures reads after the try is kept in
// memory like one that the handler reads. With optimization the clause used
// to see the value from before the try: it stopped routines that kept their
// promise, and let pass ones that did not.
// RUN: %p3 --mode=objfpc -fcontracts -O0 %s -o %t
// RUN: %t | FileCheck %s
// RUN: %p3 --mode=objfpc -fcontracts -O2 %s -o %t.o2
// RUN: %t.o2 | FileCheck %s
program contractsexcept;
{$H+}
uses sysutils;
type
  TPair = record A, B: Integer; end;
  TBox = class
    V: Integer;
    [NoInline] procedure Keep(N: Integer);
  end;

[NoInline] function Id(N: Integer): Integer;
begin Result := N + ParamCount; end;

[NoInline] procedure Boom;
begin
  if Id(1) = 1 then raise Exception.Create('boom');
end;

{ keeps its promise }
[NoInline] procedure Kept(N: Integer);
  ensures N = 11;
begin
  try
    N := N + Id(10);
    Boom;
  except
    WriteLn('  handled');
  end;
end;

{ does not: N was 1 only before the try }
[NoInline] procedure Broken(N: Integer);
  ensures N = 1;
begin
  try
    N := N + Id(10);
    Boom;
  except
    WriteLn('  handled');
  end;
end;

{ old(N) is the value from the start, N the one from the try }
[NoInline] procedure Grown(N: Integer);
  ensures N = old(N) + 10;
begin
  try
    N := N + Id(10);
    Boom;
  except
    WriteLn('  handled');
  end;
end;

[NoInline] procedure Rec(P: TPair);
  ensures (P.A = 5) and (P.B = 7);
begin
  try
    P.A := Id(5);
    P.B := Id(7);
    Boom;
  except
    WriteLn('  handled');
  end;
end;

[NoInline] procedure Str(S: string);
  ensures S = 'ab';
begin
  try
    S := S + 'b';
    Boom;
  except
    WriteLn('  handled');
  end;
end;

{ each pass has its own exception; the exit is inside the handler }
[NoInline] procedure Loop(N: Integer);
  ensures N = 3;
begin
  while True do
    try
      N := N + Id(1);
      Boom;
    except
      if Id(0) = 0 then
        if N = 3 then Exit;
    end;
end;

{ through a finally, and a try around it }
[NoInline] procedure Nested(N: Integer);
  ensures N = 111;
begin
  try
    try
      N := N + Id(10);
      Boom;
    finally
      N := N + Id(100);
    end;
  except
    WriteLn('  handled');
  end;
end;

procedure TBox.Keep(N: Integer);
  ensures N = V + 11;
begin
  try
    N := N + V + Id(10);
    Boom;
  except
    WriteLn('  handled');
  end;
end;

var
  P: TPair;
  Box: TBox;
begin
  Kept(1);
  WriteLn('kept');
  try
    Broken(1);
    WriteLn('broken: not noticed');
  except
    on E: EAssertionFailed do WriteLn('broken: ', E.Message);
  end;
  Grown(1);
  WriteLn('grown');
  P.A := 1; P.B := 2;
  Rec(P);
  WriteLn('record');
  Str('a');
  WriteLn('string');
  Loop(0);
  WriteLn('loop');
  Nested(1);
  WriteLn('nested');
  Box := TBox.Create;
  Box.V := 4;
  Box.Keep(1);
  WriteLn('method');
  Box.Free;
end.
// CHECK: handled
// CHECK-NEXT: kept
// CHECK-NEXT: handled
// CHECK-NEXT: broken: Postcondition of Broken failed
// CHECK-NEXT: handled
// CHECK-NEXT: grown
// CHECK-NEXT: handled
// CHECK-NEXT: record
// CHECK-NEXT: handled
// CHECK-NEXT: string
// CHECK-NEXT: loop
// CHECK-NEXT: handled
// CHECK-NEXT: nested
// CHECK-NEXT: handled
// CHECK-NEXT: method
