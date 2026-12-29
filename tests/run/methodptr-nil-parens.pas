{ A method pointer compared with nil in parentheses: both compilers took the
  nil for a method pointer and crashed, one of them while compiling.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s
  }
program methodptrnilparens;
type
  TM = procedure of object;
  TC = class
    procedure Go;
  end;
  TR = record
    M: TM;
  end;
procedure TC.Go;
begin
end;
var
  m: TM;
  r: TR;
  c: TC;
begin
  m := nil;
  r.M := (nil);
  // CHECK: TRUE TRUE FALSE TRUE TRUE
  WriteLn((nil) = m, ' ', m = (nil), ' ', m <> ((nil)), ' ', (m) = (nil), ' ',
          r.M = (nil));
  c := TC.Create;
  m := @c.Go;
  // CHECK: FALSE TRUE FALSE TRUE
  WriteLn(m = (nil), ' ', (nil) <> m, ' ', ((nil)) = m, ' ', m <> nil);
  c.Free;
end.
