program syntax;

uses SysUtils;

type
  A = class(TOuter.) end;
  B = class(TOuter.TInner.) end;
  C = class(SysUtils.) end;
  E = class(TOuter.TInner, TOuter.) end;
  F = interface(TOuter.) end;
  G = class of TOuter.TInner;
  H = ^TOuter.TInner;
  I = class of SysUtils.;
  D = class(TOuter.TInner;) end;

begin
end.
