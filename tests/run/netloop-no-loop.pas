{ A connection is made by the loop that accepts it. One that a program makes has
  no loop: with contracts on, what writes to it or closes it says so (without
  them it is a nil object reference). What only reads it works.
  RUN: %p3 --mode=objfpc -fcontracts %s -o %t
  RUN: %t | FileCheck %s
  CHECK: pending 0 in 0
  CHECK-NEXT: Write EAssertionFailed
  CHECK-NEXT: WriteBuf EAssertionFailed
  CHECK-NEXT: WriteRaw EAssertionFailed
  CHECK-NEXT: WhenSent EAssertionFailed
  CHECK-NEXT: Close EAssertionFailed
  CHECK-NEXT: Abort EAssertionFailed
  CHECK-NEXT: LoopIndex EAssertionFailed
  CHECK-NEXT: done
  }
program netloop_no_loop;
{$H+}
uses sysutils, netloop;

type
  TProc = reference to procedure;

procedure Try_(const Name: string; const P: TProc);
begin
  try
    P();
    writeln(Name, ' went on');
  except
    on E: Exception do
      writeln(Name, ' ', E.ClassName);
  end;
end;

var
  C: TLoopConn;
  B: Char;
begin
  C := TLoopConn.Create;
  B := 'x';
  writeln('pending ', C.OutPending, ' in ', C.InCount);
  Try_('Write', procedure() => C.Write('x'));
  Try_('WriteBuf', procedure() => C.WriteBuf(@B, 1));
  Try_('WriteRaw', procedure() => C.WriteRaw(@B, 1));
  Try_('WhenSent', procedure() => C.WhenSent(nil));
  Try_('Close', procedure() => C.Close);
  Try_('Abort', procedure() => C.Abort);
  Try_('LoopIndex', procedure() => writeln(C.LoopIndex));
  C.Free;
  writeln('done');
end.
