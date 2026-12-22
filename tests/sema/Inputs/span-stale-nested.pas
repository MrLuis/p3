program spanstalenested;
{$H+}
type
  TInts = array of Integer;
  TSp = specialize TSpan<Integer>;

procedure InIf(c: Boolean);
var
  a: TInts;
  s: TSp;
begin
  SetLength(a, 8);
  s := a[0..3];
  if c then
    SetLength(a, 100);
  WriteLn(s[0]);
end;

procedure InLoop;
var
  a: TInts;
  s: TSp;
  i: Integer;
begin
  SetLength(a, 8);
  s := a[0..3];
  for i := 1 to 2 do
  begin
    a := nil;
    SetLength(a, 8 * i);
  end;
  WriteLn(s[0]);
end;

procedure InBranchOfCase(n: Integer);
var
  a: TInts;
  s: TSp;
begin
  SetLength(a, 8);
  s := a[0..3];
  case n of
    1: SetLength(a, 100);
  end;
  WriteLn(s[0]);
end;

procedure Fine(c: Boolean);
var
  a: TInts;
  s: TSp;
begin
  SetLength(a, 8);
  if c then
    SetLength(a, 100);
  s := a[0..3];
  WriteLn(s[0]);
  if c then
  begin
    SetLength(a, 4);
    s := a[0..3];
  end;
  WriteLn(s[0]);
end;

begin
  InIf(True); InLoop; InBranchOfCase(1); Fine(True);
end.
