{ Compiletime functions that take and give UTF8String and RawByteString.
  RUN: rm -rf %t.gen
  RUN: %p3 --mode=objfpc --generated-dir=%t.gen %s -o %t && %t | FileCheck %s
  CHECK: abab xy
}
program utf8ct;
{$H+}

function Twice(const S: UTF8String): UTF8String; compiletime;
begin
  Twice := S + S;
end;

function Raw(const S: RawByteString; N: integer): RawByteString; compiletime;
begin
  Raw := Copy(S, 1, N);
end;

const
  Long = Twice('ab');
  Short = Raw('xyz', 2);
begin
  WriteLn(Long, ' ', Short);
end.
