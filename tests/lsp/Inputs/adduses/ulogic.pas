unit ulogic;

interface

uses sysutils;

function Twice(X: double): double;

implementation

function Twice(X: double): double;
begin
  Result := Square(X) / X * 2;
end;

end.
