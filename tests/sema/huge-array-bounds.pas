{ Bounds that no memory holds are reported, not a crash of the compiler (the
  number of elements does not fit an int64).
  RUN: not %p3 --mode=tp %s -c -o %t.o 2>&1 | FileCheck %s
  CHECK: must list 9223372036854775816 elements
}
program hugearraybounds;
const
  Snippets: array[9223372036854775808..7] of integer = (1, 2);
begin
end.
