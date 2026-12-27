{ Thread variables of the program itself, read and written in the main thread.
  (A program that only prints: the Windows programs of utils/windows-bundle.py
  have one with a threadvar, which an older binutils linked wrongly.)
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/threadvar-simple.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/threadvar-simple.expected
}
program threadvarsimple;
threadvar
  Count: Integer;
  Total: Int64;
  Marks: array[0..3] of Integer;

procedure Add(N: Integer);
begin
  Inc(Count);
  Total := Total + N;
  Marks[Count mod 4] := N;
end;

var
  I: Integer;
begin
  writeln(Count, ' ', Total);
  for I := 1 to 6 do Add(I * 10);
  writeln(Count, ' ', Total);
  writeln(Marks[0], ' ', Marks[1], ' ', Marks[2], ' ', Marks[3]);
end.
