// H8: an owned class field named like a back pointer (Parent, Owner, Prev...)
// makes a cycle when it is set: freeing either object frees the other twice.
// It is a warning (silenced by --Wno-owned-backref); other names, plain
// references and the fields of records are not reported.
// RUN: %p3 --mode=objfpc -fsyntax-only %s 2>&1 | FileCheck %s
// RUN: %p3 --mode=objfpc --Wno-owned-backref -fsyntax-only %s 2>&1 | not grep 'looks like'
program ownedbackref;
type
  TNode = class
    Next: TNode owned;
    Parent: TNode owned; // CHECK: owned-backref.pas:[[#@LINE]]:5: warning: owned field 'Parent' looks like a pointer back to its owner{{.*}}[-Wowned-backref]
    Up: TNode;
    Items: array of TNode owned;
    Owner: TNode owned; // CHECK: owned-backref.pas:[[#@LINE]]:5: warning: owned field 'Owner' looks like
    Back: TNode;
  end;
  TRec = record
    Parent: TNode owned;
  end;
begin
end.
