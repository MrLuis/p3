{ Value-semantic records (SH6), more: with copies in loops, nested in other
  with values, on function results, class fields and through pointers; managed
  fields; a generic readonly record; a closure that captures the record.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/records-with-more.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN: %t.O2 | diff - %S/records-with-more.expected
  RUN: %p3 --mode=objfpc -g %s -o %t.g
  RUN: %t.g | diff - %S/records-with-more.expected
}
program recordsWithMore;
uses sysutils;
{$modeswitch advancedrecords}
type
  TPoint = record readonly
    X, Y: Integer;
  end;
  TNamed = record readonly
    Name: string;
    P: TPoint;
    Tags: array of string;
  end;
  generic TPair<T> = record readonly
    V: T;
    N: Integer;
  end;
  TCls = class
    P: TPoint;
  end;
  PPoint = ^TPoint;
  TMaker = reference to function(n: Integer): TPoint;

const
  Origin: TPoint = (X: 0; Y: 0);
  Empty: TNamed = (Name: ''; P: (X: 0; Y: 0); Tags: nil);

var
  gp: TPoint = (X: 1; Y: 2);

function Mk(x: Integer): TPoint;
begin
  Result := Origin with (X: x);
end;

procedure Loop;
var
  p, q: TPoint;
  i, sum: Integer;
begin
  p := Origin;
  sum := 0;
  for i := 1 to 5 do
  begin
    p := p with (X: p.X + i; Y: p.Y + 1);
    sum := sum + p.X;
  end;
  WriteLn(p.X, ' ', p.Y, ' ', sum);
  q := p with (X: (Mk(5) with (Y: 7)).Y + p.X);
  WriteLn(q.X, ' ', q.Y);
  i := 0;
  repeat
    q := q with (Y: q.Y - 1);
    Inc(i);
  until q.Y <= 0;
  WriteLn(i, ' ', q.Y);
end;

procedure Names;
var
  a, b: TNamed;
  i: Integer;
begin
  a := Empty with (Name: 'x'; P: Mk(3));
  for i := 1 to 3 do
    b := a with (Name: a.Name + IntToStr(i); P: a.P with (Y: i));
  WriteLn(a.Name, ' ', b.Name, ' ', b.P.X, ' ', b.P.Y);
end;

procedure Generic;
var
  g, h: specialize TPair<Integer>;
  s: specialize TPair<string>;
begin
  g := g with (V: 5);
  h := g with (N: g.V + 1);
  WriteLn(g.V, ' ', g.N, ' ', h.V, ' ', h.N);
  s := s with (V: 'hi'; N: 2);
  WriteLn(s.V, ' ', s.N);
end;

procedure Refs;
var
  c: TCls;
  pp: PPoint;
begin
  c := TCls.Create;
  c.P := c.P with (X: 3);
  c.P := c.P with (Y: c.P.X * 2);
  WriteLn(c.P.X, ' ', c.P.Y);
  pp := @gp;
  pp^ := pp^ with (X: 9);
  WriteLn(gp.X, ' ', gp.Y);
  c.Free;
end;

procedure Closures;
var
  p: TPoint;
  f: TMaker;
begin
  p := Origin with (X: 4; Y: 5);
  f := function(n: Integer): TPoint => p with (X: n);
  p := p with (Y: 6);
  WriteLn(f(8).X, ' ', f(8).Y);
end;

begin
  Loop;
  Names;
  Generic;
  Refs;
  Closures;
end.
