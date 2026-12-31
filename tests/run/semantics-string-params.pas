// O6 of docs/verification-semantics.md for an ansistring: a const parameter is not a copy.
// Its length stays, whatever happens to the variable that was passed, but a store to one
// character of that variable is read through it, as long as nothing else holds the string.
// A value parameter is a copy.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 %s -o %t.o2 && %t.o2 | FileCheck %s
program semanticsstringparams;
{$H+}
var
  g, h: string;
procedure Fresh(var s: string);
begin
  SetLength(s, 3); s[1] := 'a'; s[2] := 'b'; s[3] := 'c'
end;
procedure Elem(const s: string; var t: string);
begin t[1] := 'Z'; WriteLn('element ', s, ' ', t) end;
procedure Glob(const s: string);
begin g[1] := 'Z'; WriteLn('global ', s) end;
procedure Ch(const s: string; var c: Char);
begin c := 'Z'; WriteLn('character ', s) end;
procedure Both(const s: string; var t, u: string);
begin t[1] := 'Y'; u[1] := 'Z'; WriteLn('two ', s, ' ', t, ' ', u) end;
procedure Cut(const s: string; var t: string);
begin SetLength(t, 1); WriteLn('length ', s, ' ', t) end;
procedure Add(const s: string; var t: string);
begin t := t + 'd'; WriteLn('joined ', s, ' ', t) end;
procedure Value(s: string; var t: string);
begin t[1] := 'Z'; WriteLn('value ', s, ' ', t) end;
begin
  Fresh(g); Elem(g, g);
  // CHECK: element Zbc Zbc
  Fresh(g); Glob(g);
  // CHECK: global Zbc
  Fresh(g); Ch(g, g[1]);
  // CHECK: character Zbc
  // (another variable has the string: the store makes a copy)
  Fresh(g); h := g; Elem(g, h);
  // CHECK: element abc Zbc
  Fresh(g); h := g; Elem(g, g);
  // CHECK: element abc Zbc
  // (g and h are all that hold it: g gets a copy, and then h is the only one)
  Fresh(g); h := g; Both(g, g, h);
  // CHECK: two Zbc Ybc Zbc
  Fresh(g); Cut(g, g);
  // CHECK: length abc a
  Fresh(g); Add(g, g);
  // CHECK: joined abc abcd
  Fresh(g); Value(g, g)
  // CHECK: value abc Zbc
end.
