// The main block's variables after an exception: what a handler, a finally
// part or the code after them reads is what was last stored, with and
// without optimization (where a variable that only the main block uses is a
// local of main: see codegen/main-globals.test).
// RUN: %p3 --mode=objfpc -O0 %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O3 %s -o %t && %t | FileCheck %s
program mainglobalsexceptions;
uses SysUtils;

type
  TPart = class
    Size: Integer;
    constructor Create(N: Integer);
    destructor Destroy; override;
  end;

constructor TPart.Create(N: Integer);
begin
  Size := N;
  if N > 3 then
    raise Exception.Create('size ' + IntToStr(N));
end;

destructor TPart.Destroy;
begin
  WriteLn('destroy ', Size);
  inherited Destroy;
end;

{ Not a constant for the optimizer. }
[NoInline]
function Id(N: Integer): Integer;
begin
  Id := N + ParamCount;
end;

var
  Part: TPart;
  I, J, Made, Tries, Last, Deep, After, Plain: Integer;
  Sum: Int64;

begin
  { A constructor outside every try: its frame only. }
  Plain := Id(1);
  Part := TPart.Create(Id(2));
  for I := 1 to Id(10) do
    Plain := Plain + Id(I);
  // CHECK: plain 56 2
  WriteLn('plain ', Plain, ' ', Part.Size);
  // CHECK-NEXT: destroy 2
  Part.Free;

  { The constructor raises in a try: the handler reads what the loop left. }
  Made := 0;
  Last := -1;
  Sum := 0;
  try
    for I := Id(1) to Id(6) do
    begin
      Last := I;
      Sum := Sum + I * 10;
      Part := TPart.Create(I);
      Made := Made + 1;
      Part.Free;
    end;
    WriteLn('not reached');
  except
    on E: Exception do
      // CHECK-NEXT: destroy 1
      // CHECK-NEXT: destroy 2
      // CHECK-NEXT: destroy 3
      // CHECK-NEXT: destroy 4
      // CHECK-NEXT: size 4: made 3 last 4 sum 100
      WriteLn(E.Message, ': made ', Made, ' last ', Last, ' sum ', Sum);
  end;
  // CHECK-NEXT: after 3 4 100
  WriteLn('after ', Made, ' ', Last, ' ', Sum);

  { A handler that does nothing: only the code after it reads. }
  After := 0;
  try
    for I := Id(2) to Id(9) do
    begin
      After := After + Id(I);
      Part := TPart.Create(After);
      Part.Free;
    end;
  except
  end;
  // CHECK-NEXT: destroy 2
  // CHECK-NEXT: destroy 5
  // CHECK-NEXT: after 5
  WriteLn('after ', After);

  { The try is in a loop: the next pass reads what the last one left. }
  Tries := 0;
  Deep := 0;
  for J := Id(1) to Id(3) do
  begin
    try
      Tries := Tries + J;
      Part := TPart.Create(Id(J + 2));
      Deep := Deep + 100;
      Part.Free;
    except
      Deep := Deep + Tries;
    end;
  end;
  // CHECK-NEXT: destroy 3
  // CHECK-NEXT: destroy 4
  // CHECK-NEXT: destroy 5
  // CHECK-NEXT: loop 6 109
  WriteLn('loop ', Tries, ' ', Deep);

  { A finally part in a try, both of which read. }
  Made := 0;
  Deep := 0;
  try
    try
      for I := Id(1) to Id(8) do
      begin
        Made := Made + I;
        Deep := I;
        if Made > 9 then
          Part := TPart.Create(Made);
      end;
    finally
      // CHECK-NEXT: destroy 10
      // CHECK-NEXT: finally 10 4
      WriteLn('finally ', Made, ' ', Deep);
      Made := Made + 1000;
    end;
  except
    // CHECK-NEXT: outer 1010 4
    WriteLn('outer ', Made, ' ', Deep);
  end;
  // CHECK-NEXT: end 1010 4
  WriteLn('end ', Made, ' ', Deep);
end.
