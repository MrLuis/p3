{$mode delphi}{$H-}{$modeswitch typehelpers}{$mode delphi}{$modeswitch advancedrecords-}
program off;
type
  TH = type helper for longint
    procedure P;
  end;
  TR = record
    x: longint;
    procedure P;
  end;
begin
end.
