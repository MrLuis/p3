program addrescape;
{$H+}
type
  PInt = ^Integer;
  TInts = array of Integer;
  TRec = record X: Integer; end;
  PRec = ^TRec;
  TBox = class
    P: PInt;
  end;

var
  G: PInt;

function Dead: PInt;
var x: Integer;
begin
  Result := @x;
end;

function DeadRec: PRec;
var r: TRec;
begin
  Result := @r;
end;

function DeadField: PInt;
var r: TRec;
begin
  Result := @r.X;
end;

function DeadByExit: PInt;
var x: Integer;
begin
  Exit(@x);
end;

function DeadViaLocal: PInt;
var x: Integer; p: PInt;
begin
  p := @x;
  Result := p;
end;

function DeadElement: PInt;
var a: TInts;
begin
  SetLength(a, 4);
  Result := @a[1];
end;

function DeadParam(x: Integer): PInt;
begin
  Result := @x;
end;

function DeadConstParam(const x: Integer): PInt;
begin
  Result := @x;
end;

procedure ToGlobal;
var x: Integer;
begin
  G := @x;
end;

procedure ToField(b: TBox);
var x: Integer;
begin
  b.P := @x;
end;

procedure ToVarParam(var p: PInt);
var x: Integer;
begin
  p := @x;
end;

function OfVarParam(var x: Integer): PInt;
begin
  Result := @x;
end;

function OfVarArray(var a: TInts): PInt;
begin
  Result := @a[0];
end;

function OfConstRecord(const r: TRec): PInt;
begin
  Result := @r.X;
end;

function OfObject(b: TBox): PInt;
begin
  Result := b.P;
end;

procedure Fine;
var x: Integer; p, q: PInt; a: TInts;
begin
  p := @x;
  q := p;
  q^ := 3;
  SetLength(a, 4);
  p := @a[0];
  p^ := 1;
  SetLength(a, 8);
  p := @a[0];
  p^ := 2;
end;

procedure Unsafely;
var x: Integer;
begin
  unsafe
    G := @x;
  end;
end;

begin
end.
