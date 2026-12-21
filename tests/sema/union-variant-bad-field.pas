{ A variant of a generic union whose field has an undeclared type: the
  specialization does not build, and naming the variant is not a crash.
  RUN: not %p3 --mode=objfpc %s -c -o %t.o 2>&1 | FileCheck %s
  CHECK: error: unknown type name 'Missing'
}
program unionvariantbadfield;
type
  generic TResult<T, Point> = union
    Err(Error: Missing);
  end;
  TParse = specialize TResult<integer, string>;

function Parse: TParse;
begin
  Result := Err(1);
end;

begin
end.
