unit lib;
{$mode objfpc}{$H+}
interface
var
  Log: string;
function Quiet(const a, b: string): longint;
function Noisy(const a: string): longint;
type
  TBox = class
    function Size(const a: string): longint;
  end;
implementation
function Quiet(const a, b: string): longint;
begin
  Result := length(a) - length(b);
end;
function Noisy(const a: string): longint;
begin
  Log := a + '!';
  Result := length(a);
end;
function TBox.Size(const a: string): longint;
begin
  Result := length(a);
end;
end.
