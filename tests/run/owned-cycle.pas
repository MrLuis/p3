{ H8: owned fields that form a cycle (A owns B, B owns A) or a self-owning
  object would free an object twice (the C library aborted with "double
  free"). Freeing the owner is now a runtime error that says so; a list or
  tree (a class that owns its own type, here 100 deep so the set grows) still frees normally, and so does an
  object whose first owner let go with `move`. One object with two owners
  that free it one after the other is not caught.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: not %t cycle 2>&1 | FileCheck %s --check-prefix=ERR
  RUN: not %t self 2>&1 | FileCheck %s --check-prefix=ERR
  RUN: %t list | FileCheck %s --check-prefix=OK
  RUN: %t shared | FileCheck %s --check-prefix=SHARED
  RUN: %p3 --mode=objfpc -O2 -fno-range-checks %s -o %t.fast
  RUN: not %t.fast cycle 2>&1 | FileCheck %s --check-prefix=ERR
  RUN: %t.fast list | FileCheck %s --check-prefix=OK
  ERR: Runtime error: owned fields form a cycle: an object would be freed twice
  OK: freed 101
  SHARED: freed 2
}
program ownedcycle;

type
  TNode = class
    Other: TNode owned;
    destructor Destroy; override;
  end;

var
  Freed: longint;

destructor TNode.Destroy;
begin
  Inc(Freed);
  inherited Destroy;
end;

var
  A, B, C: TNode;
  I: longint;
  What: string;
begin
  What := ParamStr(1);
  if What = 'cycle' then
  begin
    A := TNode.Create; B := TNode.Create;
    A.Other := B; B.Other := A;
    A.Free;
  end
  else if What = 'self' then
  begin
    A := TNode.Create;
    A.Other := A;
    A.Free;
  end
  else if What = 'list' then
  begin
    A := TNode.Create; C := A;
    for I := 1 to 100 do
    begin
      C.Other := TNode.Create;
      C := C.Other;
    end;
    A.Free;
    writeln('freed ', Freed);
  end
  else
  begin
    { two owners, the first let go before the object is freed }
    A := TNode.Create; B := TNode.Create;
    A.Other := B;
    B := move A.Other;
    A.Free;
    B.Free;
    writeln('freed ', Freed);
  end;
end.
