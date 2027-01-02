{ Unit dateutils: timestamps, calendar arithmetic, ISO-8601 formatting/parsing.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/dateutils-basic.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/dateutils-basic.expected
}
{$H+}
program dateutils_test;
uses SysUtils, dateutils;

var
  DT, DT2: TDateTime;
  U: Int64;
begin
  WriteLn('leap2000=', IsLeapYear(2000), ' leap1900=', IsLeapYear(1900),
          ' feb2024=', DaysInAMonth(2024, 2));

  DT := EncodeDateTime(2024, 1, 31, 14, 30, 45, 0);
  WriteLn('iso=', DateToISO8601(DT));
  WriteLn('dow=', DayOfTheWeek(DT)); { 2024-01-31 is Wednesday = 3 }

  DT2 := IncMonth(DT, 1);
  WriteLn('incmonth=', DateToISO8601(DT2)); { clamped to Feb 29, 2024 }

  U := DateTimeToUnix(UnixToDateTime(1700000000));
  WriteLn('unix=', U, ' epoch=', DateToISO8601(UnixToDateTime(0)));

  WriteLn('parseZ=', DateToISO8601(ISO8601ToDate('2025-06-15T10:20:30Z')));
  WriteLn('parseTZ=', DateToISO8601(ISO8601ToDate('2025-06-15T12:20:30+02:00')));
  WriteLn('bad=', TryISO8601ToDate('2025-13-01', DT2));
  WriteLn('days=', DaysBetween(EncodeDateTime(2025, 1, 10, 0, 0, 0, 0),
                               EncodeDateTime(2025, 1, 1, 0, 0, 0, 0)));
end.
