unit shapes;

interface

uses geometry;

function Square(s: longint): longint;

implementation

function Square(s: longint): longint;
begin
  Square := geometry.Area(s, s);
end;

end.
