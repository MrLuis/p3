// A time in an ini file with one or two digits after the point raised EIntOverflow,
// and one with none after it took two thousand million steps to do so.
// RUN: %p3 --mode=objfpc %s -o %t && %t | FileCheck %s
program rtlinifilestime;
{$H+}
uses sysutils, inifiles;

var
  Ini: TMemIniFile;

procedure Show(const Value: string);
begin
  Ini.WriteString('s', 'k', Value);
  WriteLn(Value, ' = ', FormatDateTime('hh:nn:ss.zzz', Ini.ReadTime('s', 'k', 0)));
end;

begin
  Ini := TMemIniFile.Create('');
  Show('12:30:15.250');
  // CHECK: 12:30:15.250 = 12:30:15.250
  Show('12:30:15.25');
  // CHECK-NEXT: 12:30:15.25 = 12:30:15.250
  Show('12:30:15.5');
  // CHECK-NEXT: 12:30:15.5 = 12:30:15.500
  Show('12:30:15.05');
  // CHECK-NEXT: 12:30:15.05 = 12:30:15.050
  Show('12:30');
  // CHECK-NEXT: 12:30 = 12:30:00.000
  { not times: the default }
  Show('12:30:15.');
  // CHECK-NEXT: 12:30:15. = 00:00:00.000
  Show('12:30:15.1234');
  // CHECK-NEXT: 12:30:15.1234 = 00:00:00.000
  Show('12:60');
  // CHECK-NEXT: 12:60 = 00:00:00.000
  Ini.WriteString('s', 'k', '2024-02-29 01:02:03.5');
  WriteLn(FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz', Ini.ReadDateTime('s', 'k', 0)));
  // CHECK-NEXT: 2024-02-29 01:02:03.500
  Ini.Free;
end.
