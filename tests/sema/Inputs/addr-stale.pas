program addrstale;
{$H+}
type
  PInt = ^Integer;
  PChar_ = ^Char;
  TInts = array of Integer;

procedure Resized;
var a: TInts; p: PInt;
begin
  SetLength(a, 8);
  p := @a[0];
  p^ := 1;
  SetLength(a, 100000);
  p^ := 2;
end;

procedure Cleared;
var a: TInts; p: PInt;
begin
  SetLength(a, 8);
  p := @a[0];
  a := nil;
  p^ := 1;
end;

procedure InIf(c: Boolean);
var a: TInts; p: PInt;
begin
  SetLength(a, 8);
  p := @a[0];
  if c then
    SetLength(a, 100000);
  p^ := 1;
end;

procedure Fine;
var a: TInts; p: PInt;
begin
  SetLength(a, 8);
  SetLength(a, 100);
  p := @a[0];
  p^ := 1;
  SetLength(a, 4);
  p := @a[0];
  p^ := 2;
  a := nil;
  p := nil;
end;

begin
end.
