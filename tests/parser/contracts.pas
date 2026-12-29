// requires and ensures go after the heading of a routine that has its body;
// the words are not reserved.
// RUN: not %p3 --mode=objfpc -c %s -o %t.o 2>&1 | FileCheck %s
// RUN: %p3 --mode=objfpc -c -dOK %s -o %t.o
unit contracts;
interface

{$IFNDEF OK}
procedure P(n: Integer);
  // CHECK: :[[#@LINE+1]]:3: error: 'requires' is only allowed where the routine has its body
  requires n > 0;
type
  TC = class
    // CHECK: :[[#@LINE+1]]:18: error: 'ensures' is only allowed where the routine has its body
    procedure M; ensures True;
  end;
{$ENDIF}

procedure Store(var requires: Integer);

implementation

{$IFNDEF OK}
procedure P(n: Integer);
  // CHECK: :[[#@LINE+1]]:16: error: 'requires' is only allowed where the routine has its body
  procedure Q; requires True; forward;
  procedure Q; begin end;
begin
end;

procedure TC.M; begin end;

// CHECK: :[[#@LINE+1]]:26: error: 'decreases' is only allowed where the routine has its body
procedure D(n: Integer); decreases n; forward;
procedure D(n: Integer); begin end;

// CHECK: :[[#@LINE+1]]:14: error: 'requires' is only allowed where the routine has its body
procedure E; requires True; external;
{$ENDIF}

{ (nor is this one a clause) }
procedure Named(decreases: Integer);
  decreases decreases;
begin
  if decreases > 0 then
    Named(decreases - 1);
end;

procedure Store(var requires: Integer);
  ensures requires = old(requires) + 1;
var
  ensures, old: Integer;
begin
  ensures := 1;
  old := ensures;
  requires := requires + old;
end;

end.
