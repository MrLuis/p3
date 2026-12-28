// The string fields of Self (O12s of docs/verification-semantics.md): what
// p3 verify relies on is printed here.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
// RUN: %p3 --mode=objfpc -O2 -fcontracts %s -o %t && %t | FileCheck %s
program semanticsselfstrings;
{$H+}
type
  TLine = class
    FText: string;
    FShort: string[3];
    constructor Create;
    procedure Copies;
    procedure Cut;
    procedure Outside;
    procedure Under(const S: string; const T: ShortString);
    procedure Shared;
  end;
var
  Line, Other: TLine;

procedure Change;
begin
  Line.FText := 'changed';
end;

constructor TLine.Create;
begin
  // (before anything is stored)
  WriteLn('O12s [', FText, '] [', FShort, '] ', Length(FText), ' ', Length(FShort));
  FText := 'made';
end;

procedure TLine.Copies;
var
  T: string;
begin
  FText := 'abc';
  T := FText;
  FText[1] := 'X';
  Write(T, ' ', FText, ' ');
  T[2] := 'Y';
  WriteLn(T, ' ', FText);
end;

procedure TLine.Cut;
begin
  FText := 'abcdef';
  FShort := FText;
  WriteLn(FShort, ' ', Length(FShort), ' ', FText);
end;

procedure TLine.Outside;
begin
  FText := 'mine';
  Change;
  WriteLn(FText, ' ', Length(FText));
end;

procedure TLine.Under(const S: string; const T: ShortString);
begin
  FText := 'new';
  FShort := 'zz';
  WriteLn(S, ' ', FText, ' ', FShort);
end;

procedure TLine.Shared;
begin
  FText := 'old';
  Under(FText, 'x');
end;

begin
  // The strings of a new object are empty before its constructor runs.
  Line := TLine.Create;
  // CHECK: O12s [] [] 0 0
  // A field holds a value: a copy of it does not change with it.
  Write('O12t '); Line.Copies;
  // CHECK-NEXT: O12t abc Xbc aYc Xbc
  // One of a short string type is cut to its length.
  Write('O12u '); Line.Cut;
  // CHECK-NEXT: O12u abc 3 abcdef
  // A routine can change it through another name of the object.
  Write('O12w '); Line.Outside;
  // CHECK-NEXT: O12w changed 7
  // Another object has its own.
  Other := TLine.Create;
  // CHECK-NEXT: O12s [] [] 0 0
  WriteLn('O12x ', Other.FText, ' ', Line.FText);
  // CHECK-NEXT: O12x made changed
  // A string given to a const parameter keeps its value, also here where the
  // field that it is changes (p3 verify refuses the call when it may).
  Write('O12y '); Line.Shared;
  // CHECK-NEXT: O12y old new zz
  Line.Free; Other.Free;
end.
