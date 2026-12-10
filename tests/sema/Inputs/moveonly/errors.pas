program errors;
{$modeswitch advancedrecords}

type
  THandle = record moveonly
    Fd: Integer;
  end;
  TConn = record
    H: THandle;
    Name: string;
  end;
  TPlain = record
    N: Integer;
  end;

function Open(N: Integer): THandle;
begin
  Result.Fd := N;
end;

procedure Take(H: THandle);
begin
end;

procedure Look(const H: THandle);
begin
end;

procedure Copies(const C: THandle; var V: THandle);
var
  A, B: THandle;
  K, L: TConn;
begin
  A := Open(1);
  B := A;                          // copied
  Take(A);                         // copied into a parameter
  Look(A);                         // fine: const
  V := C;                          // copied
  K := L;                          // holds a moveonly field
  var D: THandle := A;             // copied
end;

function Gives(H: THandle): THandle;
begin
  Result := H;                     // copied
end;

function Gives2(H: THandle): THandle;
begin
  Exit(H);                         // copied
end;

procedure Moves(const C: THandle; P: TPlain);
var
  A, B: THandle;
  Q: TPlain;
begin
  A := Open(1);
  B := move A;                     // fine
  Take(move B);                    // fine
  B := move C;                     // a const parameter
  Q := move P;                     // not moveonly
end;

procedure Arrays;
var
  Hs: array of THandle;            // not as array elements
begin
end;

procedure Fine;
var
  A, B: THandle;
  K: TConn;
begin
  A := Open(1);
  B := move A;
  K.H := move B;
  K.H := Open(2);
  Take(Open(3));
  Look(K.H);
end;

begin
end.
