unit umove;

interface

uses ubeta, ualpha;

function Both: TAlpha;

implementation

function Both: TAlpha;
begin
  Result := Alpha + Beta;
end;

end.
