program own;
type
  { the program's own generic of that name goes first }
  generic TArray<T> = record
    First, Second: T;
  end;
var
  A: specialize TArray<integer>;
  B: TArray<char>;
begin
  A.First := 4;
  B.Second := 'q';
  writeln(A.First, B.Second);
end.
