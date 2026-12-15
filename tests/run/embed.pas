{ Embed(File[, N]) as a constant's value (objfpc): the file's bytes, kept in
  the program as one block. Without a type, a read-only array of byte; a typed
  constant is an array of byte or char, or a string.
  RUN: %p3 --mode=objfpc -I %S/Inputs/embed -I %S/Inputs/embed/lib -c %S/Inputs/embed/embedu.pas -o %t.u.o
  RUN: %p3 --mode=objfpc -I %S/Inputs/embed -I %S/Inputs/embed/lib %s -o %t
  RUN: %t | diff - %S/embed.expected
  RUN: %p3 --mode=objfpc -O2 -I %S/Inputs/embed -I %S/Inputs/embed/lib %s -o %t.O2
  RUN: %t.O2 | diff - %S/embed.expected
}
program embed_files;
uses embedu;
{ found next to the file that says it: an include file's own directory }
{$I inc/near.inc}
const
  Text: array[0..2] of char = Embed('Inputs/embed/logo.bin', 3);
  Short: string = Embed('Inputs/embed/schema.sql');
  One: AnsiString = Embed('logo.bin', 1);      { found with -I }
  None: AnsiString = Embed('empty.bin');
  Count = 2;
  Two = Embed('ldata.bin', Count);
static assert(SizeOf(Two) = 2);
static assert(High(Near) = 2);

var
  i, n: longint;
  p: ^Byte;

procedure Sum(const A: array of Byte);
var k, s: longint;
begin
  s := 0;
  for k := 0 to High(A) do s := s + A[k];
  writeln(Length(A), ' ', s);
end;

procedure Local;
const L = Embed('Inputs/embed/logo.bin', 2);
      H: array[1..3] of Byte = Embed('Inputs/embed/logo.bin', 3);
begin
  H[1] := H[1] + 1; { a typed constant keeps what is written to it }
  writeln(L[0], ' ', L[1], ' ', SizeOf(L), ' ', H[1]);
end;

begin
  writeln(Logo[0], ' ', Logo[6], ' ', High(Logo), ' ', Head[3]);
  write(Schema);
  writeln(Length(Schema), ' ', Length(Short));
  writeln(Text[0], Text[1], Text[2], ' ', One, ' ', Length(One), ' [', None, ']');
  writeln(Near[0], ' ', Near[2], ' ', Two[0], ' ', Two[1]);
  Sum(Logo);
  Sum(Near);
  p := @Logo[0];
  writeln(p^);
  Head[0] := 9;
  writeln(Head[0], ' ', Logo[0]);
  var Copied := Logo;
  Copied[0] := 1;
  writeln(Copied[0], ' ', Logo[0]);
  Local;
  Local;
  n := 0;
  for i := 0 to High(Logo) do n := n + Logo[i];
  writeln(n);
end.
