program f;
type
  generic TL<T: class> = class
    F: T;
    procedure P;
  end;
  generic TR<T: class; U, V: record> = record
    F: T;
  end;
  generic TM<T: class, constructor;
    { the second }
    U: specialize IFoo<T>> = class(TObject)
    G: U;
    generic function M<X: class>(A: X): X;
  end;
  generic TA<T> = array of T;
  TB = specialize TL<TObject>;
const c: specialize TA<longint> = nil;
generic function TM.M<X: class>(A: X): X;
begin
  if a < b then
    if (a < c) >= d then x := a >= b;
end;
generic function K<T: record; U: class>(A: T): U;
begin
  result := nil;
end;
var x: longint;
begin
  x := 1;
end.
