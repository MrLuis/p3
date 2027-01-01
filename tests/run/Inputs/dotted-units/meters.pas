unit Meters;
interface
type
  TGauge = record
    Level: longint;
    Net: record
      Load: longint;
    end;
  end;
var
  Gauge: TGauge;
implementation
end.
