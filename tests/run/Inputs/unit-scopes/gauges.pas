unit gauges;
interface
uses System.SysUtils;
type
  TGauge = record
    At: System.SysUtils.TDateTime;
    Level: longint;
  end;
const
  Full = 100;
var
  Reads: longint;
function Show(const G: TGauge): string;
implementation
uses
  { spelled as the program likes, with a comment inside }
  SYSTEM.StrUtils;
function Show(const G: TGauge): string;
begin
  Reads := Reads + 1;
  Show := System.StrUtils.DupeString('*', 3) + SysUtils.IntToStr(G.Level);
end;
end.
