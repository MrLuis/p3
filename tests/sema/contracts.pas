// The types of requires and ensures clauses, and what they may use: the
// parameters and globals, in ensures also Result and old(); not the locals;
// and no call that may write to its arguments.
// RUN: not %p3 --mode=objfpc %s 2>&1 | FileCheck %s
program contractsema;
var
  G: Integer;

function Bump(var x: Integer): Boolean;
begin
  Inc(x);
  Result := True;
end;

function F(n: Integer): Integer;
  // CHECK: :[[#@LINE+1]]:12: error: 'requires' expects a Boolean, not 'integer'
  requires n;
  // CHECK: :[[#@LINE+1]]:12: error: use of undeclared identifier 'Result'
  requires Result > 0;
  // CHECK: :[[#@LINE+1]]:17: error: a contract cannot pass a variable to a 'var' parameter
  requires Bump(G);
  // CHECK: :[[#@LINE+1]]:12: error: use of undeclared identifier 'local'
  requires local > 0;
  // CHECK: :[[#@LINE+1]]:12: error: use of undeclared identifier 'old'
  requires old(n) > 0;
  // CHECK: :[[#@LINE+1]]:11: error: 'ensures' expects a Boolean, not 'integer'
  ensures old(n) + 1;
var
  local: Integer;
begin
  local := n;
  Result := local;
end;

begin
  WriteLn(F(1));
end.
