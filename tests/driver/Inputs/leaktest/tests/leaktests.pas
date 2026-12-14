unit leaktests;
interface
uses sysutils, testing;
procedure CleanTest;
procedure LeaksBlock;
procedure LeaksObjects;
procedure KeepsOnPurpose;
procedure LeaksAndFails;
procedure FreesWhatItMakes;
implementation
type TNode = class(TObject) x: longint; end;
var keep: pointer; held: TNode;
[Test]
procedure CleanTest;
var p: pointer; n: TNode;
begin
  unsafe GetMem(p, 100); FreeMem(p); end;
  n := TNode.Create;
  n.Free;
  Check(true);
end;
[Test]
procedure LeaksBlock;
var p: pointer;
begin
  unsafe GetMem(p, 100); end;
  Check(true);
end;
[Test]
procedure LeaksObjects;
begin
  held := TNode.Create;
  TNode.Create;
  Check(true);
end;
[Test]
procedure KeepsOnPurpose;
begin
  unsafe GetMem(keep, 64); end;
  RegisterExpectedMemoryLeak(keep);
  Check(true);
end;
[Test]
procedure LeaksAndFails;
var p: pointer;
begin
  unsafe GetMem(p, 8); end;
  Fail('its own reason');
end;
[Test]
procedure FreesWhatItMakes;
begin
  { frees what an earlier test left: fewer blocks than before is fine }
  if held <> nil then begin held.Free; held := nil; end;
  Check(true);
end;
end.
