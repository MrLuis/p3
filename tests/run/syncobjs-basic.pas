{ Unit syncobjs: TCriticalSection, TEvent, TReadWriteLock, TCountdownEvent.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/syncobjs-basic.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/syncobjs-basic.expected
}
{$H+}
program syncobjs_test;
uses SysUtils, syncobjs;

var
  CS: TCriticalSection;
  Ev: TEvent;
  AutoEv: TEvent;
  RW: TReadWriteLock;
  CD: TCountdownEvent;
begin
  CS := TCriticalSection.Create;
  try
    CS.Enter;
    CS.Leave;
    CS.Acquire;
    CS.Release;
    WriteLn('cs=OK');
  finally
    CS.Free;
  end;

  Ev := TSimpleEvent.Create;
  try
    WriteLn('ev0=', Ev.WaitFor(0) = wrTimeout);
    Ev.SetEvent;
    WriteLn('ev1=', Ev.WaitFor(0) = wrSignaled);
    WriteLn('ev2=', Ev.WaitFor(0) = wrSignaled); { manual reset stays signaled }
    Ev.ResetEvent;
    WriteLn('ev3=', Ev.WaitFor(0) = wrTimeout);
  finally
    Ev.Free;
  end;

  AutoEv := TEvent.Create(False, True);
  try
    WriteLn('auto1=', AutoEv.WaitFor(0) = wrSignaled);
    WriteLn('auto2=', AutoEv.WaitFor(0) = wrTimeout);
  finally
    AutoEv.Free;
  end;

  RW := TReadWriteLock.Create;
  try
    RW.BeginRead;
    RW.BeginRead;
    RW.EndRead;
    RW.EndRead;
    RW.BeginWrite;
    RW.EndWrite;
    WriteLn('rw=OK');
  finally
    RW.Free;
  end;

  CD := TCountdownEvent.Create(2);
  try
    WriteLn('cd0=', CD.CurrentCount, ' wait=', CD.Wait(0) = wrTimeout);
    CD.Signal;
    WriteLn('cd1=', CD.CurrentCount);
    CD.Signal;
    WriteLn('cd2=', CD.CurrentCount, ' wait=', CD.Wait(0) = wrSignaled);
  finally
    CD.Free;
  end;
end.
