unit uinit;

interface

function Gamma: longint;

implementation

function Gamma: longint;
begin
  Result := 3;
end;

initialization
  writeln('uinit');
end.
