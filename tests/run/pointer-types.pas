{ Free Pascal's predeclared pointer types; a program may declare its own type
  of the name.
  RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
}
program pointertypes;
type
  PDouble = ^TMine;
  TMine = record
    V: integer;
  end;
var
  Words: array[0..2] of word = (1, 2, 300);
  M: TMine;
  a: PByte; b: PInteger; c: PLongInt; d: PDWord; e: PInt64; f: PQWord;
  g: PPointer; h: PDouble; i: PSmallInt; j: PCardinal; k: PBoolean;
  l: PShortString; s: PAnsiString; n: PWord; o: PShortInt; p: PLongWord;
  q: PSingle; r: PUInt64; t: PPAnsiChar; u: PPChar; v: PSizeInt; w: PPtrInt;
  x: PPtrUInt; y: PSizeUInt; z: PNativeInt; aa: PNativeUInt; ac: PWideChar;
  ad: PUnicodeChar;
  Text: ansistring;
  Raw: pointer;
  C1: PAnsiChar;
begin
  n := @Words[0];
  Inc(n);
  writeln(n^, ' ', n[1], ' ', PWord(PByte(n) + 2)^);
  New(b);
  b^ := 7;
  c := b;
  writeln(c^);
  Dispose(b);
  M.V := 9;
  h := @M;
  writeln(h^.V);
  Text := 'text';
  s := @Text;
  writeln(s^);
  Raw := s;
  g := @Raw;
  writeln(PAnsiString(g^)^);
  C1 := PAnsiChar('chars');
  u := @C1;
  t := u;
  writeln(t^);
  writeln(SizeOf(PDWord(nil)^), SizeOf(PSizeUInt(nil)^), SizeOf(PWideChar(nil)^),
          SizeOf(PSingle(nil)^));
end.
{ CHECK: 2 300 300
  CHECK-NEXT: 7
  CHECK-NEXT: 9
  CHECK-NEXT: text
  CHECK-NEXT: text
  CHECK-NEXT: chars
  CHECK-NEXT: 4824
}
