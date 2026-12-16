program spanstale;
{$H+}
type TInts = array of Integer;

procedure Resized;
var
  a: TInts;
  s: specialize TSpan<Integer>;
begin
  SetLength(a, 8);
  s := a[0..3];
  WriteLn(s[0]);
  SetLength(a, 100);
  WriteLn(s[0]);
  s := a[0..3];
  WriteLn(s[1]);
end;

procedure Cleared;
var
  a: TInts;
  s: specialize TSpan<Integer>;
begin
  SetLength(a, 8);
  s := a[0..3];
  a := nil;
  WriteLn(s[0]);
end;

procedure Text;
var
  t: string;
  u: specialize TReadOnlySpan<Char>;
begin
  t := 'hello';
  u := t[1..2];
  t := 'bye';
  WriteLn(u[0]);
end;

procedure Fine;
var
  a: TInts;
  s: specialize TSpan<Integer>;
begin
  SetLength(a, 8);
  SetLength(a, 100);
  s := a[0..3];
  WriteLn(s[0]);
  SetLength(a, 4);
  s := a[0..3];
  a := nil;
  s := a[0..0];
  WriteLn(Length(a));
end;

begin
  Resized; Cleared; Text; Fine;
end.
