program heading;
uses System.Classes, shapes;
type T = class(System.Classes.TStringList) end;
  U = class(Shapes.TBase, Shapes.IThing) procedure Hi; end;
procedure U.Hi; begin writeln('hi') end;
var X: T; Y: U; I: Shapes.IThing;
begin
  X := T.Create; X.Add('one'); writeln(X.Count); X.Free;
  Y := U.Create; I := Y; I.Hi;
  try raise Shapes.EMine.Create('m') except on E: Shapes.EMine do writeln(E.Message) end;
  try raise Shapes.EMine.Create('m') except on Shapes.EMine do writeln('caught') end;
end.
