{ Unit logging: structured text/JSON logger with level filtering and context.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/logging-structured.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/logging-structured.expected
}
{$H+}
program logging_test;
uses SysUtils, logging;

var
  L, Child: TLogger;
begin
  L := TLogger.Create(llInfo, lfText);
  try
    L.IncludeTimestamp := False;
    L.AddField('svc', 'api');
    L.Debug('hidden');
    L.Info('started', [LF('port', 8080), LF('tls', True)]);
    L.Warn('slow query');

    L.Format := lfJson;
    L.Error('boom "bad"', [LF('code', 500)]);

    Child := L.WithField('req', 'abc');
    try
      Child.Info('handled');
    finally
      Child.Free;
    end;

    L.SetSink(procedure(Level: TLogLevel; const Line: string) => begin
      WriteLn('SINK:', LogLevelName(Level), ':', Line);
    end);
    L.Info('routed');
  finally
    L.Free;
  end;
end.
