{ RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
  Empty parentheses in declarations: a routine, a forward heading and its
  definition (either may leave them out), methods, a constructor and a
  destructor, procedural types, a procedural parameter, a generic. }
{$modeswitch advancedrecords}
program emptyparens;
type
  TFunc = function(): longint;
  TProc = procedure();
  TMethod0 = procedure() of object;
  TCounter = class
    N: longint;
    constructor Create();
    destructor Destroy(); override;
    procedure Bump();
    procedure Twice;
    function Get(): longint; virtual; abstract;
    class function Name(): string;
    property Value: longint read Get;
  end;
  TBig = class(TCounter)
    function Get(): longint; override;
  end;
  TRec = record
    X: longint;
    function Sum(): longint;
  end;

procedure Later(); forward;
procedure Later2; forward;

function Three(): longint;
begin
  Three := 3;
end;

procedure Hello();
begin
  writeln('hello');
end;

procedure Later;
begin
  writeln('later');
end;

procedure Later2();
begin
  writeln('later2');
end;

function Apply(function F(): longint): longint;
begin
  Apply := F() + 1;
end;

constructor TCounter.Create();
begin
  N := 10;
end;

destructor TCounter.Destroy();
begin
  writeln('destroy ', N);
  inherited Destroy();
end;

procedure TCounter.Bump();
begin
  N := N + 1;
end;

procedure TCounter.Twice();
begin
  Bump();
  Bump;
end;

class function TCounter.Name(): string;
begin
  Result := 'counter';
end;

function TBig.Get(): longint;
begin
  Result := N * 100;
end;

function TRec.Sum(): longint;
begin
  Result := X + 1;
end;

generic function Size<T>(): longint;
begin
  Result := SizeOf(T);
end;

{ overloads: the empty list is one of them }
function Over(): string; overload;
begin
  Result := 'none';
end;

function Over(A: longint): string; overload;
begin
  Result := 'one';
end;

var
  C: TCounter;
  M: TMethod0;
  R: TRec;
var
  F: TFunc;
  P: TProc;
begin
  Hello();
  Hello;
  Later();
  Later2;
  F := @Three;
  P := @Hello;
  writeln(F(), ' ', Three(), ' ', Three, ' ', Apply(@Three));
  P();
  C := TBig.Create();
  M := @C.Bump;
  M();
  C.Twice();
  R.X := 4;
  writeln(C.Value, ' ', TCounter.Name(), ' ', R.Sum(), ' ', specialize Size<word>());
  writeln(Over(), ' ', Over(1));
  C.Free();
end.
{ CHECK: hello
  CHECK-NEXT: hello
  CHECK-NEXT: later
  CHECK-NEXT: later2
  CHECK-NEXT: 3 3 3 4
  CHECK-NEXT: hello
  CHECK-NEXT: 1300 counter 5 2
  CHECK-NEXT: none one
  CHECK-NEXT: destroy 13
}
