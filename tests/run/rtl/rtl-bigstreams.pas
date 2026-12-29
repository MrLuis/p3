{ Memory streams with more room than a longint counts (2 GB for a size above
  1 GB, as the room doubles). Length of the buffer is a longint, and the room
  was taken from it: a write near the start then cut the buffer to what that
  write needed, the rest of the contents was lost, and a read went past its
  end. DataString cut the length of the string but copied the whole stream.
  The pages are hardly touched, so this takes the address space and not the
  memory; the two halves are two processes, because macOS clears a big block
  that is used again.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | FileCheck %s
  RUN: %t text | FileCheck %s --check-prefix=TEXT
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | FileCheck %s
  RUN: %t.fast text | FileCheck %s --check-prefix=TEXT
}
program rtlbigstreams;
uses sysutils, classes;

procedure Memory;
var
  m: TMemoryStream;
  b: byte;
  buf: array[0..4095] of byte;
  i, n, sum: longint;
begin
  m := TMemoryStream.Create;
  m.Size := 1073741825;
  b := 7; m.Position := 1000000; m.Write(b, 1);
  b := 9; m.Position := 100; m.Write(b, 1);
  writeln('size ', m.Size, ', memory ', m.Memory <> nil);
  // CHECK: size 1073741825, memory TRUE
  b := 0; m.Position := 1000000; n := m.Read(b, 1);
  writeln('middle ', n, ' ', b);
  // CHECK: middle 1 7
  b := 1; m.Position := 1073741824; n := m.Read(b, 1);
  writeln('last ', n, ' ', b);
  // CHECK: last 1 0
  m.Position := 50; n := m.Read(buf, 4096); sum := 0;
  for i := 0 to 4095 do
    sum := sum + buf[i];
  writeln('block ', n, ' ', sum, ' ', buf[50]);
  // CHECK: block 4096 9 9
  m.Clear;
  writeln('cleared ', m.Size, ', memory ', m.Memory <> nil);
  // CHECK: cleared 0, memory FALSE
  m.Position := 0; b := 5; m.Write(b, 1); m.Size := 300; m.Size := 1; m.Size := 400;
  m.Position := 0; n := m.Read(buf, 4096); sum := 0;
  for i := 0 to n - 1 do
    sum := sum + buf[i];
  writeln('again ', n, ' ', sum);
  // CHECK: again 400 5
  { what a smaller size leaves behind is zeros when it grows again }
  b := 6; m.Position := 350; m.Write(b, 1); m.Size := 10; m.Size := 1000;
  m.Position := 0; n := m.Read(buf, 4096); sum := 0;
  for i := 0 to n - 1 do
    sum := sum + buf[i];
  writeln('regrown ', n, ' ', sum);
  // CHECK: regrown 1000 5
  m.Free;
end;

procedure Text;
var
  s: TStringStream;
  all: string;
begin
  s := TStringStream.Create('abc');
  writeln('text ', s.DataString);
  // TEXT: text abc
  s.Free;
  s := TStringStream.Create('');
  s.Size := 2147483648;
  try
    all := s.DataString;
    writeln('length ', Length(all));
  except
    on E: EStreamError do
      writeln(E.ClassName, ': ', E.Message);
  end;
  // TEXT-NEXT: {{^}}EStreamError: A stream of 2147483648 bytes does not fit in a string{{$}}
  s.Position := 2147483646;
  writeln('part ', Length(s.ReadString(10)));
  // TEXT-NEXT: part 2
  s.Free;
end;

begin
  if ParamCount = 0 then
    Memory
  else
    Text;
end.
