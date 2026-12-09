{ `borrowed` and `scope` parameters (objfpc): a `scope` closure parameter is
  only called during the call, so a lambda passed for it keeps what it uses on
  the caller's stack (no heap frame); a `borrowed` one is not kept.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/scope.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/scope.expected
  RUN: %p3 --mode=objfpc -fsanitize=address %s -o %t.asan || true
}
program scope;
uses sysutils;

type
  TProc = reference to procedure;
  TIntFn = reference to function(x: Integer): Integer;
  TBody = reference to procedure(i: Integer);
  TBox = class
    N: Integer;
    constructor Create(AN: Integer);
  end;

constructor TBox.Create(AN: Integer);
begin
  N := AN;
end;

var
  Kept: TProc;

procedure Twice(const scope Action: TProc);
begin
  Action;
  Action;
end;

procedure Each(Count: Integer; const scope Body: TBody);
var
  I: Integer;
begin
  for I := 1 to Count do
    Body(I);
end;

procedure EachTwice(const scope Body: TBody);
begin
  Each(2, Body);   // passed on to another scope parameter
end;

function Apply(const scope F: TIntFn; V: Integer): Integer;
begin
  Result := F(F(V));
end;

function Describe(borrowed B: TBox): string;
begin
  Result := 'box ' + IntToStr(B.N);
end;

procedure Bump(borrowed B: TBox);
var
  Alias: TBox;
begin
  Alias := B;          // a local copy is fine
  Inc(Alias.N);
end;

procedure Run;
var
  Total, K: Integer;
  Box: TBox owned;
begin
  Total := 0;
  Twice(procedure => Inc(Total, 10));
  Each(4, procedure(i) => Inc(Total, i));
  EachTwice(procedure(i) => Inc(Total, i * 100));
  WriteLn('total=', Total);
  K := 3;
  WriteLn('apply=', Apply(function(x) => x * K, 2));
  // a closure value (a heap frame) is fine for a scope parameter too
  Kept := procedure[Total] => WriteLn('kept ', Total);
  Twice(Kept);
  Box := TBox.Create(7);
  Bump(Box);
  WriteLn(Describe(Box));
end;

begin
  Run;
  Kept;
end.
