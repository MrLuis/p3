unit signaturesunit;
interface
function UnitPick(W: longint; V: shortint): int64; cdecl; external name 'sig_pick';
function ViaUnit(V: shortint): int64;
implementation
function ViaUnit(V: shortint): int64;
begin
  ViaUnit := UnitPick(3, V);
end;
end.
