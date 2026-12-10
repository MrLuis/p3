{ record moveonly (objfpc): a value that owns something, like an OS handle,
  is moved, never copied. `move h` takes it and leaves the place zeroed;
  Finalize runs once for each handle, on a zeroed one with nothing to do.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/moveonly.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/moveonly.expected
}
program moveonly;
{$modeswitch advancedrecords}
uses sysutils;

type
  THandle = record moveonly
    Fd: Integer;
    class operator Finalize(var H: THandle);
  end;

  TConn = record moveonly
    H: THandle;
    Name: string;
  end;

  TBox = class
    H: THandle;
  end;

class operator THandle.Finalize(var H: THandle);
begin
  if H.Fd <> 0 then
    WriteLn('  close ', H.Fd);
end;

function Open(N: Integer): THandle;
begin
  Result.Fd := N;
end;

procedure Take(H: THandle);
begin
  WriteLn('  took ', H.Fd);
end;

procedure Peek(const H: THandle);
begin
  WriteLn('  peek ', H.Fd);
end;

function Pass(H: THandle): THandle;
begin
  Result := move H;
end;

function Pick(Early: Boolean): THandle;
var
  A: THandle;
begin
  A := Open(40);
  if Early then
  begin
    Exit(move A);
  end;
  Result := Open(41);
end;

function Connect(const Name: string; N: Integer): TConn;
begin
  Result.H := Open(N);
  Result.Name := Name;
end;

procedure Fail;
var
  A: THandle;
begin
  A := Open(50);
  raise Exception.Create('boom');
end;

procedure Basics;
var
  A, B: THandle;
begin
  WriteLn('basics');
  A := Open(1);
  Peek(A);
  B := move A;
  WriteLn('  a=', A.Fd, ' b=', B.Fd);
  Take(move B);
  WriteLn('  b=', B.Fd);
  A := Pass(Open(2));
  Take(Pass(move A));
end;

procedure Containers;
var
  C, D: TConn;
  X: TBox;
  Y: THandle;
begin
  WriteLn('containers');
  C := Connect('one', 10);
  D := move C;
  WriteLn('  ', D.Name, ' ', D.H.Fd, ' / ', C.H.Fd);
  X := TBox.Create;
  X.H := Open(11);
  Y := move X.H;
  WriteLn('  y=', Y.Fd, ' x=', X.H.Fd);
  X.H := Open(12);
  X.Free;
  Y := Open(13);
  WriteLn('  leaving');
end;

procedure Returns;
var
  A: THandle;
begin
  WriteLn('returns');
  A := Pick(True);
  WriteLn('  ', A.Fd);
  A := Pick(False);
  WriteLn('  ', A.Fd);
end;

procedure Unwinds;
var
  A: THandle;
begin
  WriteLn('unwinds');
  A := Open(60);
  try
    Fail;
  except
    on E: Exception do
      WriteLn('  caught ', E.Message);
  end;
  WriteLn('  after');
end;

begin
  Basics;
  Containers;
  Returns;
  Unwinds;
  WriteLn('done');
end.
