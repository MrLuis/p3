{$H+}
program cdeclrecords;
{ Records by value through cdecl procedural values, which may hold a C routine or a Pascal one. }
type
  TV2 = record x, y: Single; end;
  TCol = record r, g, b, a: Byte; end;
  TD3 = record a, b, c: Double; end;
  TL2 = record a, b: Int64; end;
  TTight = packed record c: Byte; d: Double; end;
  TNamed = record id: Integer; name: string; end;
  TSmall = procedure(v: TV2; c: TCol; d: TD3); cdecl;
  TSpill = procedure(f: Single; x: TL2; d: Double; y: TL2; i: Integer; z: TL2); cdecl;
  TByRef = procedure(const r: TV2; var m: TD3; constref l: TL2); cdecl;
  TOwn = procedure(t: TTight; n: TNamed; i: SmallInt); cdecl;
  TPascal = procedure(v: TV2; c: TCol);

procedure small(v: TV2; c: TCol; d: TD3); cdecl;
begin
  writeln(v.x:0:1, c.r, d.a:0:1);
end;

procedure spill(f: Single; x: TL2; d: Double; y: TL2; i: Integer; z: TL2); cdecl;
begin
  writeln(f:0:1, x.a, d:0:1, y.a, i, z.a);
end;

procedure byref(const r: TV2; var m: TD3; constref l: TL2); cdecl;
begin
  m.a := r.x + l.a;
end;

procedure own(t: TTight; n: TNamed; i: SmallInt); cdecl;
begin
  writeln(t.c, n.name, i);
end;

{ no procedural type has such a result: a call is all that is checked (p3-self
  crashed on the routine's C entry) }
function make(v: TV2): TD3; cdecl;
begin
  Result.a := v.x;
end;

procedure plain(v: TV2; c: TCol);
begin
  writeln(v.x:0:1, c.r);
end;

var
  v: TV2; c: TCol; d: TD3; l: TL2; t: TTight; n: TNamed;
  asmall: TSmall; aspill: TSpill; abyref: TByRef; aown: TOwn; aplain: TPascal;
begin
  asmall := @small;
  aspill := @spill;
  abyref := @byref;
  aown := @own;
  aplain := @plain;
  asmall(v, c, d);
  aspill(1, l, 2, l, 3, l);
  abyref(v, d, l);
  aown(t, n, 4);
  aplain(v, c);
  d := make(v);
end.
