{ A procedural value in parentheses as a statement is a call of it, also
  where the value has no address: a lambda, @f.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/lambda-statement.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/lambda-statement.expected
}
program lambdastatement;

type
  TCounter = class
    N: Integer;
    procedure Bump;
  end;

var
  Count: Integer;

procedure Hello;
begin
  Writeln('hello');
end;

procedure Bye;
begin
  Writeln('bye');
end;

function Next: Integer;
begin
  Inc(Count);
  Next := Count;
end;

{ a lambda that uses what belongs to an object }
procedure TCounter.Bump;
begin
  (procedure => Inc(N, 5));
  Writeln('field ', N);
end;

{ ... to the routine around it, and to the one around that }
procedure Locals;
var
  Total: Integer;

  procedure Inner;
  var
    K: Integer;
  begin
    K := 3;
    (procedure => Inc(Total, K));
    (@Hello);
  end;

begin
  Total := 1;
  (procedure => Inc(Total, 10));
  Writeln('local ', Total);
  Inner;
  Writeln('inner ', Total);
end;

var
  C: TCounter;
begin
  (procedure => Writeln('called'));
  ((procedure => Writeln('called, two pairs')));
  (procedure => Inc(Count, 100));
  Writeln('global ', Count);
  (function: Integer => Next);     { the result is dropped }
  (@Next);
  Writeln('functions ', Count);
  (@Hello);
  (if Count > 0 then @Bye else @Hello);
  Locals;
  C := TCounter.Create;
  C.Bump;
  C.Free;
end.
