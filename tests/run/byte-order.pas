{ BEtoN, NtoBE, LEtoN, NtoLE and SwapEndian, as in Free Pascal's System unit
  (its output is the same): in the type of the argument, a byte's a word's,
  and an untyped constant's the smallest type that holds it.
  RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2 && %t.O2 | FileCheck %s
}
program byteorder;
const
  Magic = $1234;
  Port: word = 80;
var
  w: word; s: smallint; c: cardinal; i: longint; q: qword; l: int64; b: byte;
  h: shortint;
  Header: array[0..3] of byte = (0, 0, 1, 44);
procedure K(x: word); overload; begin writeln('word ', x) end;
procedure K(x: smallint); overload; begin writeln('smallint ', x) end;
procedure K(x: cardinal); overload; begin writeln('cardinal ', x) end;
procedure K(x: longint); overload; begin writeln('longint ', x) end;
procedure K(x: qword); overload; begin writeln('qword ', x) end;
procedure K(x: int64); overload; begin writeln('int64 ', x) end;
begin
  w := $1234; s := -2; c := $12345678; i := -2; q := $0102030405060708; l := -2;
  b := 5; h := -2;
  K(BEtoN(w)); K(NtoBE(s)); K(SwapEndian(c)); K(BEtoN(i)); K(NtoBE(q)); K(BEtoN(l));
  K(LEtoN(w)); K(NtoLE(l)); K(LEtoN(q)); K(BEtoN(b)); K(NtoBE(h)); K(NtoBE(Port));
  K(BEtoN(Magic)); K(BEtoN(1)); K(BEtoN($12345678)); K(NtoBE(-2));
  K(NtoBE(70000)); K(NtoBE(40000)); K(NtoBE($FFFFFFFE)); K(NtoBE(longint(5)));
  writeln(BEtoN(NtoBE(q)) = q, ' ', SwapEndian(SwapEndian(l)));
  writeln(BEtoN(PCardinal(@Header[0])^), ' ', BEtoN(PWord(@Header[2])^));
end.
{ CHECK: word 13330
  CHECK-NEXT: smallint -257
  CHECK-NEXT: cardinal 2018915346
  CHECK-NEXT: longint -16777217
  CHECK-NEXT: qword 578437695752307201
  CHECK-NEXT: int64 -72057594037927937
  CHECK-NEXT: word 4660
  CHECK-NEXT: int64 -2
  CHECK-NEXT: qword 72623859790382856
  CHECK-NEXT: word 1280
  CHECK-NEXT: smallint -257
  CHECK-NEXT: word 20480
  CHECK-NEXT: smallint 13330
  CHECK-NEXT: smallint 256
  CHECK-NEXT: longint 2018915346
  CHECK-NEXT: smallint -257
  CHECK-NEXT: longint 1880162560
  CHECK-NEXT: word 16540
  CHECK-NEXT: cardinal 4278190079
  CHECK-NEXT: longint 83886080
  CHECK-NEXT: TRUE -2
  CHECK-NEXT: 300 300
}
