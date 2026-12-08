{ sysutils: FormatDateTime, DateTimeToStr, DateToStr and TimeToStr.
  RUN: %p3 --mode=objfpc %s -o %t && %t > %t.out && diff %S/rtl-datetime.expected %t.out
  RUN: %p3 --mode=tp -O2 %s -o %t.tp && %t.tp > %t.tp.out && diff %S/rtl-datetime.expected %t.tp.out
}
program rtldatetime;
uses sysutils;
var
  morning, evening, midnight, noon: TDateTime;

procedure show(const fmt: string; d: TDateTime);
begin
  writeln(fmt, ' [', FormatDateTime(fmt, d), ']');
end;

begin
  morning := EncodeDate(2026, 3, 5) + EncodeTime(7, 8, 9, 45);
  evening := EncodeDate(1999, 12, 31) + EncodeTime(23, 59, 58, 7);
  midnight := EncodeDate(2000, 1, 1);
  noon := EncodeDate(2000, 1, 1) + EncodeTime(12, 0, 0, 0);

  show('yyyy-mm-dd hh:nn:ss.zzz', morning);
  show('yy/m/d h:n:s.z', morning);
  show('DD MMM YYYY', morning);
  show('dddd, mmmm d', morning);
  show('ddd', evening);
  show('ddddd | dddddd', morning);
  show('t | tt', evening);
  show('hh:mm', morning);
  show('h "h" mm', morning);
  show('mm hh mm dd mm', morning);
  show('hh.mm-mm', morning);
  show('hh:xx:mm', morning);
  show('hh:ss:mm', morning);
  show('h am/pm mm', morning);
  show('h:nn am/pm', morning);
  show('h:nn AM/PM', evening);
  show('h a/p', evening);
  show('h ampm', midnight);
  show('h ampm', noon);
  show('''day'' d "of" mmmm', morning);
  show('"am/pm" h', evening);
  show('c', morning);
  show('c', midnight);
  show('', evening);
  show('[x] #', morning);
  show('"open', morning);
  writeln(DateTimeToStr(morning));
  writeln(DateTimeToStr(midnight));
  writeln(DateToStr(evening));
  writeln(TimeToStr(evening));
end.
