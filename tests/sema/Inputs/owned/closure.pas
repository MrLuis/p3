{$H+}
program closure;
type
  TFoo = class
    V: Integer;
  end;
  TProc = reference to procedure;
  TBody = reference to procedure(i: Integer);

var
  Keep: TProc;

procedure Each(Count: Integer; const scope Body: TBody);
var I: Integer;
begin
  for I := 1 to Count do Body(I);
end;

procedure Escapes;
var
  F: TFoo owned;
begin
  F := TFoo.Create;
  Keep := procedure => WriteLn(F.V);
end;

procedure EscapesAuto;
var
  G: TFoo autofree;
begin
  G := TFoo.Create;
  Keep := procedure => WriteLn(G.V);
end;

procedure InlineOwned;
begin
  var H: TFoo owned := nil;
  H := TFoo.Create;
  Keep := procedure => WriteLn(H.V);
end;

procedure Fine;
var
  F: TFoo owned;
  Total: Integer;

  procedure Show;
  begin
    WriteLn(F.V);
  end;

begin
  F := TFoo.Create;
  Show;
  Each(3, procedure(i) => Inc(F.V, i));
  Total := F.V;
  Keep := procedure => WriteLn(Total);
end;

begin
  Escapes;
  EscapesAuto;
  InlineOwned;
  Fine;
end.
