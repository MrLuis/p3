unit picks;

interface

uses basics;

function One: longint;

implementation

{ the larger one }
generic function Larger<T>(A, B: T): T;
begin
  if A > B then Larger := A else Larger := B;
end;

function One: longint;
begin
  One := 1;
end;

end.
