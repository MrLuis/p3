{$mode delphi}
program obj;
type
  TC = class
  end;
  TH = record helper for TC
    procedure P;
  end;
procedure TH.P;
begin
end;
begin
end.
