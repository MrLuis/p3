program autofree_errors;
type
  TFoo = class
    X: Integer;
  end;
var
  G: TFoo autofree;
  Other: TFoo;

procedure Take(var p: TFoo);
begin
end;

procedure Test;
var
  a: TFoo autofree;
  n: Integer autofree;
  o: TFoo owned;
begin
  a := TFoo.Create;
  Other := a;       // fine: nothing is tracked
  Take(a);          // fine
  a.Free;
  a.Destroy;
  o := move a;
  o := a;           // fine: autofree does not follow it
end;

begin
end.
