// The section `threadvar`: what is refused.
// RUN: not %p3 --mode=objfpc --check %s 2>&1 | FileCheck %s
// RUN: printf 'program p(output);\nthreadvar a: integer;\nbegin\nend.\n' > %t.pas
// RUN: not %p3 --mode=iso --check %t.pas 2>&1 | FileCheck %s --check-prefix=ISO
// ISO: :2:1: error: expected 'begin'
program p;
{$modeswitch advancedrecords}
type
  TRef = record
    P: pointer;
    class operator Finalize(var R: TRef);
  end;
threadvar
  // CHECK: :[[@LINE+1]]:3: error: the 'threadvar' variable 'A' cannot be initialized: it is zero when a thread starts
  A: integer = 5;
  Ok, Ok2: ansistring;
  // CHECK: :[[@LINE+1]]:3: error: the 'threadvar' variable 'F' cannot be or contain a file
  F: array[1..2] of text;
  // CHECK: :[[@LINE+1]]:3: error: the 'threadvar' variable 'R' cannot hold records with management operators or owned fields: nothing finalizes it when a thread ends
  R: TRef;
  // CHECK: :[[@LINE+1]]:3: error: the 'threadvar' variable 'O' cannot be 'absolute'
  O: integer absolute A;
class operator TRef.Finalize(var R: TRef);
begin
end;
procedure Q;
threadvar
  // CHECK: :[[@LINE+1]]:3: error: a 'threadvar' section is only allowed in a program or unit, not in a routine
  L: integer;
begin
  L := 1;
end;
begin
  Q;
  Ok := Ok2;
end.
