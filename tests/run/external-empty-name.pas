{ An external routine with an empty name ('') is the routine's own name:
  both compilers call labs here.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/external-empty-name.expected
}
program externalemptyname;

function labs(x: Int64): Int64; cdecl; external 'c' name '';

begin
  Writeln(labs(-5), ' ', labs(7));
end.
