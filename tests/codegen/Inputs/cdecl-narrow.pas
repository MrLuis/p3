program cdeclnarrow;
type
  TSmall = function(a: smallint; b: byte; c: boolean; d: longint; var e: smallint): smallint; cdecl;
  TLetter = function(x: longint): char; cdecl;
  TWide = function(x: longint): longint; cdecl;
  TOwn = function(a: smallint): smallint;
function Small(a: smallint; b: byte; c: boolean; d: longint; var e: smallint): smallint; cdecl;
begin
  Small := a;
end;
function Letter(x: longint): char; cdecl;
begin
  Letter := 'a';
end;
function Wide(x: longint): longint; cdecl;
begin
  Wide := x;
end;
function Own(a: smallint): smallint;
begin
  Own := a;
end;
var
  s: TSmall;
  l: TLetter;
  w: TWide;
  o: TOwn;
  v: smallint;
begin
  s := @Small;
  l := @Letter;
  w := @Wide;
  o := @Own;
  v := 0;
  writeln(s(1, 2, true, 3, v), l(1), w(2), o(4));
end.
