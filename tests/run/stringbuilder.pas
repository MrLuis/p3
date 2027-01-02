{ TStringBuilder in unit SysUtils.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/stringbuilder.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/stringbuilder.expected
}
{$H+}
program stringbuilder_test;
uses SysUtils;

var
  SB: TStringBuilder;
  I: Integer;
  Caught: Boolean;
begin
  SB := TStringBuilder.Create(4);
  try
    SB.Append('Hello').Append(' ').Append('world').Append('!');
    WriteLn('basic=', SB.ToString, ' len=', SB.Length, ' cap>=len=', SB.Capacity >= SB.Length);
    WriteLn('slice=', SB.ToString(6, 5));

    SB.Insert(5, ', brave');
    WriteLn('insert=', SB.ToString);

    SB.Remove(5, 7);
    WriteLn('remove=', SB.ToString);

    SB[0] := 'h';
    WriteLn('char=', SB[0], ' after=', SB.ToString);

    SB.Clear;
    WriteLn('cleared len=', SB.Length, ' empty=', SB.ToString = '');

    SB.Append(Integer(42)).Append(',').Append(Int64(9000000000)).Append(',')
      .Append(True).Append(',').Append(False);
    WriteLn('typed=', SB.ToString);

    SB.Clear;
    SB.AppendLine('line1').Append('line2');
    WriteLn('lines=', SB.ToString(0, 5), '|', SB.ToString(SB.Length - 5, 5));

    SB.Clear;
    for I := 1 to 200 do
      SB.Append('x');
    WriteLn('grow len=', SB.Length, ' cap>=200=', SB.Capacity >= 200);

    Caught := False;
    try
      WriteLn(SB[999]);
    except
      on E: Exception do
        Caught := True;
    end;
    WriteLn('oob=', Caught);
  finally
    SB.Free;
  end;
end.
