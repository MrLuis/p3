{$H+}
program cabi;
{ C routines taking and returning records by value, and Booleans. }
type
  TV2 = record x, y: Single; end;
  TV3 = record x, y, z: Single; end;
  TCol = record r, g, b, a: Byte; end;
  TRect = record x, y, width, height: Single; end;
  TMat = record m: array[0..15] of Single; end;
  TTex = record id: Cardinal; w, h, mip, fmt: LongInt; end;
  TIF = record a: LongInt; b: Single; end;
  TD2 = record a, b: Double; end;
  TL2 = record a, b: Int64; end;

function v2_ret(x: TV2): TV2; cdecl; external 'c';
procedure v3_arg(x: TV3; y: LongInt); cdecl; external 'c';
function col_ret(x: TCol): TCol; cdecl; external 'c';
procedure rect_arg(x: TRect); cdecl; external 'c';
function mat_ret(x: TMat): TMat; cdecl; external 'c';
procedure tex_arg(a: TTex; b: TTex); cdecl; external 'c';
function iff_ret(x: TIF): TIF; cdecl; external 'c';
function d2_ret(x: TD2): TD2; cdecl; external 'c';
function l2_ret(x: TL2): TL2; cdecl; external 'c';
procedure spill(f: Single; x: TL2; d: Double; y: TL2; i: LongInt; z: TL2); cdecl; external 'c';
procedure many(a, b, c, d: TRect; e: TV2; f: TRect); cdecl; external 'c';
procedure byref(const r: TRect; var m: TMat); cdecl; external 'c';
function is_ok(b: Boolean): Boolean; cdecl; external 'c';

var
  v2: TV2; v3: TV3; col: TCol; rect: TRect; mat: TMat; tex: TTex; iff: TIF;
  d2: TD2; l2: TL2;
begin
  v2 := v2_ret(v2);
  v3_arg(v3, 1);
  col := col_ret(col);
  rect_arg(rect);
  mat := mat_ret(mat);
  tex_arg(tex, tex);
  iff := iff_ret(iff);
  d2 := d2_ret(d2);
  l2 := l2_ret(l2);
  spill(1.0, l2, 2.0, l2, 3, l2);
  many(rect, rect, rect, rect, v2, rect);
  byref(rect, mat);
  if is_ok(True) then
    v2.x := 1;
end.
