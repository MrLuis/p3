program main;
uses System.SysUtils, Winapi.Gauges, Classes;
type
  TNames = class(System.Classes.TStringList)
  end;
  TPoint = record
    SysUtils: longint;
  end;
var
  G: Winapi.Gauges.TGauge;
  B: System.SysUtils.TBytes;
  N: TNames;
procedure Hidden;
var
  System: TPoint; { the program's own name hides the scope }
begin
  System.SysUtils := 7;
  writeln('hidden: ', System.SysUtils);
end;
begin
  G.Level := Winapi.Gauges.Full div 2;
  G.At := 0;
  writeln(Show(G), ' ', gauges.Show(G), ' ', system.gauges.Show(G));
  Winapi.Gauges.Reads := Winapi.Gauges.Reads + 1;
  writeln(Reads, ' ', System.SysUtils.IntToStr(42), ' ', SysUtils.UpperCase('up'));
  SetLength(B, 2);
  B[1] := 200;
  writeln(Length(B), ' ', B[1]);
  N := TNames.Create;
  N.Add('one');
  writeln(N.Count, ' ', N[0]);
  N.Free;
  Hidden;
end.
