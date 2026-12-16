{ What a span (TSpan<T>, TReadOnlySpan<T>), a const parameter and an element
  passed as var keep viewing when the owner (a dynamic array or a string) is
  cleared, reassigned or resized meanwhile: the old contents, which they hold
  (G1 of localdocs/todo.md). Each case then makes arrays of the owner's old
  size, so that a block freed too early is reused and shows 99, or garbage.
  The stale uses here are a warning (an error in --safe=verified, see
  tests/sema/span-stale.test): run without it.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/span-owner.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/span-owner.expected
}
program spanowner;
{$H+}

type
  TInts = array of Integer;
  TMany = array of TInts;

var
  G: TInts;
  S: string;

{ Arrays of 8 integers, all 99: whatever block was freed is likely to be one. }
procedure Clobber(var keep: TMany);
var
  i, j: Integer;
  t: TInts;
begin
  SetLength(keep, 8);
  for i := 0 to High(keep) do
  begin
    t := nil;
    SetLength(t, 8);
    for j := 0 to 7 do
      t[j] := 99;
    keep[i] := t;
  end;
end;

{ The owner is set to nil. }
procedure OwnerNil;
var
  a: TInts;
  s: specialize TSpan<Integer>;
  keep: TMany;
begin
  SetLength(a, 8);
  a[0] := 1; a[1] := 2; a[2] := 3; a[3] := 4;
  s := a[0..3];
  a := nil;
  Clobber(keep);
  WriteLn('nil ', s[0], ' ', s[3]);
end;

{ The owner is resized in the same routine; a write through the span goes to
  the old contents. }
procedure ResizeHere;
var
  a: TInts;
  s: specialize TSpan<Integer>;
  keep: TMany;
begin
  SetLength(a, 8);
  a[0] := 1; a[1] := 2;
  s := a[0..3];
  SetLength(a, 100000);
  Clobber(keep);
  s[0] := 42;
  WriteLn('resize ', s[0], ' ', s[1], ' ', a[0]);
end;

{ The owner is a var parameter that the callee resizes while it uses the span. }
procedure Fill(var a: TInts; s: specialize TSpan<Integer>);
var
  keep: TMany;
begin
  SetLength(a, 100000);
  Clobber(keep);
  WriteLn('fill ', s[0], ' ', s[1]);
end;

procedure ResizeInCallee;
var
  a: TInts;
begin
  SetLength(a, 8);
  a[0] := 1; a[1] := 2;
  Fill(a, a[0..3]);
end;

{ A string reassigned while a span views it. }
procedure StringReassigned;
var
  t, u: string;
  s: specialize TReadOnlySpan<Char>;
  i: Integer;
begin
  t := 'h';
  t := t + 'ello world';
  s := t[1..5];
  t := 'X';
  t := t + 'XXXX YYYYY ZZZZZ';
  u := 'Q';
  u := u + 'QQQQQQQQQQ';
  Write('string ');
  for i := 0 to 4 do
    Write(s[i]);
  WriteLn;
end;

{ An element passed as var, and the callee resizes the array: the write goes
  to the old block, not to the 99s that took its place. }
procedure Bump(var x: Integer);
var
  keep: TMany;
begin
  SetLength(G, 100000);
  Clobber(keep);
  x := 42;
  WriteLn('bump ', keep[0][0], ' ', keep[7][7]);
end;

procedure ElementAsVar;
begin
  SetLength(G, 8);
  G[0] := 1;
  Bump(G[0]);
  WriteLn('global ', G[0]);
end;

{ A const array parameter, and the callee clears the global it came from. }
procedure UseArray(const a: TInts);
var
  keep: TMany;
begin
  G := nil;
  Clobber(keep);
  WriteLn('constarray ', a[0], ' ', a[3]);
end;

procedure ConstArray;
begin
  SetLength(G, 8);
  G[0] := 1; G[3] := 4;
  UseArray(G);
end;

{ The same for a const string. }
procedure UseString(const a: string);
var
  u: string;
begin
  S := 'X';
  S := S + 'XXXXXXXXXXX';
  u := 'Q';
  u := u + 'QQQQQQQQQQ';
  WriteLn('conststring ', a);
end;

procedure ConstString;
begin
  S := 'h';
  S := S + 'ello world';
  UseString(S);
end;

{ Right today, and to stay so: the array of a for..in is held. }
procedure ForInArray;
var
  x: Integer;
  keep: TMany;
begin
  SetLength(G, 8);
  for x := 0 to 7 do
    G[x] := x + 1;
  Write('forin');
  for x in G do
  begin
    if x = 1 then
    begin
      G := nil;
      Clobber(keep);
    end;
    Write(' ', x);
  end;
  WriteLn;
end;

begin
  OwnerNil;
  ResizeHere;
  ResizeInCallee;
  StringReassigned;
  ElementAsVar;
  ConstArray;
  ConstString;
  ForInArray;
end.
