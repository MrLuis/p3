unit geometry;

interface

function Area(w, h: longint): longint;

implementation

function Area(w, h: longint): longint;
begin
  Area := w * h;
end;

end.
