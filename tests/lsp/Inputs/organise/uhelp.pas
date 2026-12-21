unit uhelp;
{$modeswitch typehelpers}

interface

type
  TLongHelp = type helper for longint
    function Twice: longint;
  end;

implementation

function TLongHelp.Twice: longint;
begin
  Result := Self * 2;
end;

end.
