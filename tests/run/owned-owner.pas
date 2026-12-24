{ H8-D: an object that an owned slot holds has an owner; giving it to a second
  owned slot is a runtime error at the assignment (before, the two owners freed
  it one after the other: a double free). `move` hands the object over, and an
  object whose owner let go (nil, move, Free of the owner) can be owned again.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: not %t two 2>&1 | FileCheck %s --check-prefix=ERR
  RUN: not %t element 2>&1 | FileCheck %s --check-prefix=ERR
  RUN: %t moved | FileCheck %s --check-prefix=OK
  RUN: %t again | FileCheck %s --check-prefix=OK
  RUN: %t same | FileCheck %s --check-prefix=OK
  RUN: %p3 --mode=objfpc -O2 -fno-range-checks %s -o %t.fast
  RUN: not %t.fast two 2>&1 | FileCheck %s --check-prefix=ERR
  RUN: %t.fast moved | FileCheck %s --check-prefix=OK
  ERR: Runtime error: an object that has an owner cannot be given to a second one
  OK: freed 2
}
program ownedowner;

type
  TNode = class
    Other: TNode owned;
    Items: array[1..2] of TNode owned;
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
  What: string;
begin
  What := ParamStr(1);
  A := TNode.Create; B := TNode.Create; C := TNode.Create;
  if What = 'two' then
  begin
    A.Other := C;
    B.Other := C; { a second owner }
  end
  else if What = 'element' then
  begin
    A.Items[1] := C;
    B.Items[2] := C;
  end
  else if What = 'moved' then
  begin
    A.Other := C;
    B.Other := move A.Other; { handed over }
    A.Free;
    B.Free; { frees C }
    writeln('freed ', Freed - 1);
  end
  else if What = 'again' then
  begin
    A.Other := C;
    A.Other := nil; { frees C }
    C := TNode.Create;
    B.Other := C;
    A.Free;
    B.Free;
    writeln('freed ', Freed - 2);
  end
  else
  begin
    A.Other := C;
    A.Other := C; { the same owner again }
    A.Free;
    B.Free;
    writeln('freed ', Freed - 1);
  end;
end.
