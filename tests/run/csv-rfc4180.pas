{ Unit csv: RFC 4180 CSV reader and writer.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/csv-rfc4180.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/csv-rfc4180.expected
}
{$H+}
program csv_test;
uses SysUtils, csv;

var
  T, T2: TCsvTable;
  W: TCsvWriter;
  Src, OutText: string;
begin
  Src := 'name,note,age' + #13#10 +
         'Alice,"hello, ""world""",30' + #13#10 +
         'Bob,"line1' + #10 + 'line2",';
  T := CsvParse(Src);
  WriteLn('rows=', Length(T));
  WriteLn('r0=', T[0][0], '|', T[0][1], '|', T[0][2]);
  WriteLn('r1=', T[1][0], '|', T[1][1], '|', T[1][2]);
  WriteLn('r2=', T[2][0], '|haslf=', Pos(#10, T[2][1]) > 0, '|empty=', T[2][2] = '');

  OutText := CsvFormat(T);
  T2 := CsvParse(OutText);
  WriteLn('roundtrip=', (Length(T2) = 3) and (T2[1][1] = 'hello, "world"'));

  W := TCsvWriter.Create(';');
  try
    W.WriteRow(['a;b', 'c"d', 'plain']);
    WriteLn('semi=', W.ToString = '"a;b";"c""d";plain' + #10);
  finally
    W.Free;
  end;
end.
