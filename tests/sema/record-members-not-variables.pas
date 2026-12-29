{ A record's method, a property or a class function is a value: it cannot be
  given where a variable is needed, nor assigned to (a property that writes a
  field can). One of the compilers crashed on these and the other compiled
  some of them.
  RUN: not %p3 --mode=objfpc --check %s 2>&1 | FileCheck %s
  }
program m;
{$modeswitch advancedrecords}
type
  R = record
    x: Integer;
    function M: Integer;
    property Q: Integer read x write x;
    property G: Integer read M;
    class function S: Integer; static;
  end;
  C = class
    function M: Integer;
  end;
function R.M: Integer; begin Result := 7; end;
class function R.S: Integer; begin Result := 1; end;
function C.M: Integer; begin Result := 8; end;
procedure U(const x); begin end;
procedure V(var x); begin end;
procedure W(out x); begin end;
procedure T(var x: Integer); begin end;
var
  r1: R;
  c1: C;
  b: array[0..7] of Byte;
begin
  // CHECK-NOT: error
  T(r1.x);
  V(r1.x);
  r1.Q := 3;
  with r1 do T(x);
  // CHECK: [[@LINE+1]]:5: error: argument for untyped parameter 'x' must be a variable
  U(r1.M);
  // CHECK: [[@LINE+1]]:5: error: argument for untyped parameter 'x' must be a variable
  V(r1.M);
  // CHECK: [[@LINE+1]]:5: error: argument for untyped parameter 'x' must be a variable
  W(r1.M);
  // CHECK: [[@LINE+1]]:5: error: argument for untyped parameter 'x' must be a variable
  V(r1.G);
  // CHECK: [[@LINE+1]]:5: error: argument for untyped parameter 'x' must be a variable
  V(r1.S);
  // CHECK: [[@LINE+1]]:5: error: argument for untyped parameter 'x' must be a variable
  V(c1.M);
  // CHECK: [[@LINE+1]]:5: error: argument for 'var' parameter 'x' must be a variable
  T(r1.M);
  // CHECK: [[@LINE+1]]:7: error: 'Inc' expects an ordinal or pointer variable
  Inc(r1.M);
  // CHECK: [[@LINE+1]]:12: error: 'FillChar' expects a variable
  FillChar(r1.M, 4, 0);
  // CHECK: [[@LINE+1]]:8: error: 'Move' expects a source variable
  Move(r1.M, b, 4);
  // CHECK: [[@LINE+1]]:11: error: 'Move' expects a destination variable
  Move(b, r1.M, 4);
  // CHECK: [[@LINE+1]]:8: error: argument to 'Read' must be a variable
  Read(r1.M);
  // CHECK: [[@LINE+1]]:3: error: expression is not assignable
  r1.M := 3;
  // CHECK: error: property 'G' is read-only
  r1.G := 3;
  // CHECK-NOT: error
end.
