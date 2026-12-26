{ PAnsiChar (PChar) of a string constant is a C string: the characters and a
  NUL, as in Free Pascal (its output is the same). An AnsiString's was
  already one.
  RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2 && %t.O2 | FileCheck %s
}
program pansicharcast;
type
  PMine = ^char;
  TShape = class
  const
    Name = 'shape';
  end;
const
  Text = 'constant';
  Letter = 'x';
  Joined = Text + ' ' + Letter;
var
  P: PAnsiChar;
  S: ansistring;
function strlen(Q: PAnsiChar): ptrint; cdecl; external 'c';
function CLen(Q: PAnsiChar): integer;
begin
  Result := 0;
  while Q[Result] <> #0 do
    Inc(Result);
end;
begin
  P := PAnsiChar('abc');
  writeln(P, ' ', CLen(P), ' ', P[1]);
  writeln(CLen(PAnsiChar('')), ' ', CLen(PAnsiChar('a')), ' ', PChar('a')^);
  writeln(PAnsiChar(Text), ' ', PAnsiChar(Letter), ' ', PAnsiChar(Joined));
  writeln(CLen(PAnsiChar('ab' + 'cd')), ' ', CLen(PAnsiChar('ab'#0'cd')),
          ' ', Ord(PAnsiChar('ab'#0'cd')[3]));
  writeln(PMine('mine')[2], ' ', PMine(Text)^, ' ', PAnsiChar(TShape.Name));
  writeln(strlen('ab' + 'cd'), ' ', strlen(TShape.Name), ' ', strlen(PAnsiChar(Text)));
  S := 'variable';
  S := S + '!';
  writeln(PAnsiChar(S), ' ', PAnsiChar(S + '?'), ' ', CLen(PAnsiChar(S)));
end.
{ CHECK: abc 3 b
  CHECK-NEXT: 0 1 a
  CHECK-NEXT: constant x constant x
  CHECK-NEXT: 4 2 99
  CHECK-NEXT: n c shape
  CHECK-NEXT: 4 5 8
  CHECK-NEXT: variable! variable!? 9
}
