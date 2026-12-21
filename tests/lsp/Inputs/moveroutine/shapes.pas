unit shapes;

interface

uses geometry;

function Half(n: longint): longint;
function Square(s: longint): longint;
function Cube(s: longint): longint;
function Third(n: longint): longint;

implementation

{ twice a number }
function Twice(n: longint): longint;
begin
  Twice := n * 2;
end;

function Square(s: longint): longint;
begin
  Square := Area(s, s) + Half(Twice(0));
end;

function Half(n: longint): longint;
begin
  Half := n div 2;
end;

function Cube(s: longint): longint;
begin
  Cube := Square(s) * s;
end;

function Third(n: longint): longint;
begin
  Third := n div 3;
end;

end.
