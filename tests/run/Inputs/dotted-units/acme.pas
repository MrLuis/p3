unit Acme;
interface
type
  TKit = class
    procedure Go;
  end;
  TLevels = record
    Low, High: longint;
  end;
var
  Levels: TLevels;
function Name: string;
implementation
procedure TKit.Go;
begin
  writeln('method Go of Acme.TKit');
end;
function Name: string;
begin
  Name := 'acme';
end;
end.
