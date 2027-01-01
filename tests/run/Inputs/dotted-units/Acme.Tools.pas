unit Acme.Tools;
interface
uses SysUtils;
const
  Lo = 2;
  Hi = 4;
type
  TShade = (Dark, Light);
  EOops = class(Exception) end;
  TBase = class
    function Who: string; virtual;
  end;
  generic TBox<T> = class
    Value: T;
    function Show: string;
  end;
var
  Count: longint;
function Name: string;
generic function Twice<T>(const A: T): T;
implementation
uses
  Acme.Tools.Text, Acme;
function TBase.Who: string;
begin
  Who := 'base';
end;
function TBox.Show: string;
begin
  { the unit's own name, and another's, in a generic }
  Acme.Tools.Count := Acme.Tools.Count + 1;
  Show := Acme.Tools.Text.Quote(IntToStr(Acme.Tools.Count)) + Acme.Name;
end;
function Name: string;
begin
  Result := 'tools of ' + Acme.Name;
end;
generic function Twice<T>(const A: T): T;
begin
  Result := A + A;
  Acme.Tools.Count := Acme.Tools.Count + 10;
end;
initialization
  Count := 5;
finalization
  writeln('done ', Acme.Tools.Count);
end.
