program smeerrors;
type
  TF = vector[*] of Single;
  TD = vector[*] of Double;
  TM = vector[*4] of Boolean;
  TMD = vector[*2] of Boolean;
  PSingle = ^Single;

var
  g: Longint;

[NewZA]
procedure NotStreaming(p: PSingle);
var pg: TM; v: TF;
begin
  pg := VectorWhile(TF, 0, 4);
  v := VectorLoad(TF, p, pg);
  TileMopa(0, pg, pg, v, v);
end;

[Streaming]
procedure NoZA(p: PSingle);
var pg: TM; v: TF;
begin
  pg := VectorWhile(TF, 0, 4);
  v := VectorLoad(TF, p, pg);
  TileMopa(0, pg, pg, v, v);
  TileZero;
end;

[Streaming, NewZA]
procedure Bad(p: PSingle; k: Longint);
var pg: TM; pd: TMD; v: TF; w: TD;
begin
  pg := VectorWhile(TF, 0, 4);
  v := VectorLoad(TF, p, pg);
  TileMopa(4, pg, pg, v, v);
  TileMopa(k, pg, pg, v, v);
  TileMopa(0, pg, pg, v, w);
  TileMopa(0, pd, pg, v, v);
  TileMopa(0, pg, pg, v);
  TileLoadRow(0, 1.5, pg, p);
  TileStoreRow(0, 1, pg, g);
  TileZero(1);
end;

[Streaming(1)]
procedure WithArg;
begin
end;

begin
end.
