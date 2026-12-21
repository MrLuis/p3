program prog;

uses ugeo;

var
  k: TBase;
begin
  Plot(1, 2);
  Plot(3, 4, 5.0);
  k := TKid.Create;
  k.Run(7, 'x');
  k.Free;
end.
