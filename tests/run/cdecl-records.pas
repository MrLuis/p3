{ Records by value through cdecl procedural values: the value may hold a C routine or a Pascal one, and C
  calls the Pascal one too; each takes the record as the target's C ABI says. The C side is
  Inputs/cdeclrecords.c.
  REQUIRES: cc
  UNSUPPORTED: system-windows
  RUN: mkdir -p %t.d && %cc -O2 -c %S/Inputs/cdeclrecords.c -o %t.d/cdeclrecords.o && ar rcs %t.d/libcdeclrecords.a %t.d/cdeclrecords.o
  RUN: %p3 --mode=objfpc %s -L%t.d -o %t
  RUN: %t | diff - %S/cdecl-records.expected
  RUN: %p3 --mode=objfpc -O2 %s -L%t.d -o %t.fast
  RUN: %t.fast | diff - %S/cdecl-records.expected
}
program cdeclrecords;
type
  TV2 = record x, y: single; end;
  TCol = record r, g, b, a: byte; end;
  TL2 = record a, b: int64; end;
  TD3 = record a, b, c: double; end;
  TIF = record a: longint; b: single; end;
  TPII = record p: pointer; a, b: longint; end;
  TB3 = record a, b, c: byte; end;
  TFunV2 = function(v: TV2; k: longint): double; cdecl;
  TFunCol = function(v: TCol; k: longint): double; cdecl;
  TFunL2 = function(v: TL2; k: longint): double; cdecl;
  TFunD3 = function(v: TD3; k: longint): double; cdecl;
  TFunIF = function(v: TIF; k: longint): double; cdecl;
  TFunB3 = function(v: TB3; k: longint): double; cdecl;
  TFunMany = function(f: single; a: TL2; d: double; b: TL2; i: longint; c: TL2; p: TPII; v: TV2; q: TPII): double; cdecl;
  TCallbacks = record
    FV2: TFunV2;
    FCol: TFunCol;
    FL2: TFunL2;
    FD3: TFunD3;
    FIF: TFunIF;
    FB3: TFunB3;
    FMany: TFunMany;
  end;

function CV2(v: TV2; k: longint): double; cdecl; external 'cdeclrecords' name 'cr_v2';
function CCol(v: TCol; k: longint): double; cdecl; external 'cdeclrecords' name 'cr_col';
function CL2(v: TL2; k: longint): double; cdecl; external 'cdeclrecords' name 'cr_l2';
function CD3(v: TD3; k: longint): double; cdecl; external 'cdeclrecords' name 'cr_d3';
function CIF(v: TIF; k: longint): double; cdecl; external 'cdeclrecords' name 'cr_if';
function CB3(v: TB3; k: longint): double; cdecl; external 'cdeclrecords' name 'cr_b3';
function CMany(f: single; a: TL2; d: double; b: TL2; i: longint; c: TL2; p: TPII; v: TV2; q: TPII): double; cdecl;
  external 'cdeclrecords' name 'cr_many';
function Back(var F: TCallbacks): double; cdecl; external 'cdeclrecords' name 'cr_back';

function PV2(v: TV2; k: longint): double; cdecl;
begin
  PV2 := v.x + 10 * v.y + 1000 * k;
  v.x := -1; { (the caller's record stays as it is) }
end;

function PCol(v: TCol; k: longint): double; cdecl;
begin
  PCol := v.r + 10 * v.g + 100 * v.b + 1000 * v.a + 10000 * k;
end;

function PL2(v: TL2; k: longint): double; cdecl;
begin
  PL2 := v.a + 10 * v.b + 1000 * k;
end;

function PD3(v: TD3; k: longint): double; cdecl;
begin
  PD3 := v.a + 10 * v.b + 100 * v.c + 1000 * k;
end;

function PIF(v: TIF; k: longint): double; cdecl;
begin
  PIF := v.a + 10 * v.b + 1000 * k;
end;

function PB3(v: TB3; k: longint): double; cdecl;
begin
  PB3 := v.a + 10 * v.b + 100 * v.c + 1000 * k;
end;

function PMany(f: single; a: TL2; d: double; b: TL2; i: longint; c: TL2; p: TPII; v: TV2; q: TPII): double; cdecl;
begin
  PMany := f + 2 * a.a + 3 * a.b + 4 * d + 5 * b.a + 6 * b.b + 7 * i + 8 * c.a + 9 * c.b +
           10 * p.a + 11 * p.b + 12 * v.x + 13 * v.y + 14 * q.a + 15 * q.b + ord(p.p = q.p);
end;

{ a record the call made, not a variable }
function MakeV2(a: longint): TV2;
begin
  Result.x := a;
  Result.y := a + 1;
end;

procedure Show(const what: string; const F: TCallbacks);
var
  v: TV2; c: TCol; l: TL2; d: TD3; i: TIF; b: TB3; p, q: TPII;
begin
  v.x := 1; v.y := 2;
  c.r := 1; c.g := 2; c.b := 3; c.a := 4;
  l.a := 3; l.b := 4;
  d.a := 5; d.b := 6; d.c := 7;
  i.a := 8; i.b := 9;
  b.a := 1; b.b := 2; b.c := 3;
  p.p := nil; p.a := 5; p.b := 6;
  q.p := nil; q.a := 9; q.b := 10;
  writeln(what, ' v2 ', F.FV2(v, 1):0:1, ' made ', F.FV2(MakeV2(3), 1):0:1, ' again ', F.FV2(v, 1):0:1);
  writeln(what, ' col ', F.FCol(c, 2):0:1, ' l2 ', F.FL2(l, 3):0:1, ' d3 ', F.FD3(d, 4):0:1,
          ' if ', F.FIF(i, 5):0:1, ' b3 ', F.FB3(b, 6):0:1);
  writeln(what, ' many ', F.FMany(1, l, 2, l, 3, l, p, v, q):0:1);
end;

var
  InC, InPascal: TCallbacks;
begin
  InC.FV2 := @CV2;
  InC.FCol := @CCol;
  InC.FL2 := @CL2;
  InC.FD3 := @CD3;
  InC.FIF := @CIF;
  InC.FB3 := @CB3;
  InC.FMany := @CMany;
  InPascal.FV2 := @PV2;
  InPascal.FCol := @PCol;
  InPascal.FL2 := @PL2;
  InPascal.FD3 := @PD3;
  InPascal.FIF := @PIF;
  InPascal.FB3 := @PB3;
  InPascal.FMany := @PMany;
  Show('C', InC);
  Show('Pascal', InPascal);
  writeln('C calls C ', Back(InC):0:1);
  writeln('C calls Pascal ', Back(InPascal):0:1);
end.
