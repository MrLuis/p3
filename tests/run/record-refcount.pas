{ A reference-counted record (class operator AddRef and Finalize, and with
  -dHASCOPY also Copy), copied in every way the compiler copies a value:
  each copy must be counted once and finalized once. Compiled with and
  without optimization, which once lost the release of a temporary that an
  exception passed in the routine that made it.
  RUN: %p3 --mode=objfpc -I %S/Inputs/record-refcount %s -o %t
  RUN:  %t > %t.out
  RUN: diff %S/record-refcount.expected %t.out
  RUN: %p3 --mode=objfpc -O2 -I %S/Inputs/record-refcount %s -o %t.O2
  RUN:  %t.O2 > %t.O2.out
  RUN: diff %S/record-refcount.expected %t.O2.out
  RUN:  %t.O2 halt > %t.halt.out
  RUN: diff %S/record-refcount.expected %t.halt.out
  RUN: %p3 --mode=objfpc -g -I %S/Inputs/record-refcount %s -o %t.g
  RUN:  %t.g > %t.g.out
  RUN: diff %S/record-refcount.expected %t.g.out
  RUN: %p3 --mode=objfpc -dHASCOPY -I %S/Inputs/record-refcount %s -o %t.copy
  RUN:  %t.copy > %t.copy.out
  RUN: diff %S/record-refcount.expected %t.copy.out
  RUN: %p3 --mode=objfpc -O2 -dHASCOPY -I %S/Inputs/record-refcount %s -o %t.copy2
  RUN:  %t.copy2 > %t.copy2.out
  RUN: diff %S/record-refcount.expected %t.copy2.out
}
program recordrefcount;
{$modeswitch advancedrecords}
uses refs;
type
  TList0 = array of TRef;
  TWrap = record n: integer; a: TRef end;
  TArr = array[0..2] of TRef;
  TKid = record r: TRef end;
  TNode = record r: TRef; kids: array of TKid end;
  PRef = ^TRef;
  TBox = class
    f: TRef;
    items: array of TRef;
    procedure SetP(v: TRef);
    property P: TRef read f write SetP;
    property Q: TRef read f write f;
  end;
procedure TBox.SetP(v: TRef); begin f := v end;
procedure ByVal(x: TRef); begin Check('byval', x) end;
procedure ByValChange(x: TRef); begin x := Open; Check('changed', x) end;
procedure ByConst(const x: TRef); begin Check('byconst', x) end;
procedure ByValWrap(w: TWrap); begin Check('wrap', w.a) end;
procedure ByValArr(a: TArr); begin a[0] := a[1] end;
procedure ByValOpen(a: array of TRef); begin if Length(a) > 1 then a[0] := a[1] end;
procedure ByValDyn(a: array of TRef; b: TArr); begin end;
procedure OutIt(out x: TRef); begin x := Open end;
procedure VarIt(var x: TRef); begin x := Open end;
function FromLocal: TRef; begin var l := Open; Result := l end;
function ViaExit: TRef; begin var l := Open; exit(l) end;
function Same(const x: TRef): TRef; begin Result := x end;
function SameVal(x: TRef): TRef; begin Result := x end;
function MakeArr: TArr; begin Result[0] := Open; Result[1] := Open end;
function MakeWrap: TWrap; begin Result.a := Open; Result.n := 1 end;
function MakeDyn: TList0; begin SetLength(Result, 2); Result[0] := Open end;

procedure Basics;
var a, b: TRef; w, w2: TWrap; sa, sb: TArr;
begin
  a := Open; b := Open;
  a := b;  Check('a:=b', a);
  a := a;  Check('a:=a', a);
  if Count(a.h) <> 2 then writeln('BUG: count ', Count(a.h));
  ByVal(a); ByValChange(a); ByConst(a); ByVal(Open); ByConst(Open);
  a := Open; a := FromLocal; a := ViaExit; a := Same(b); a := SameVal(b);
  Check('b', b);
  Open;
  if Open.h = 0 then writeln('no');
  w.a := a; w2 := w; w := MakeWrap; w2 := w2; ByValWrap(w); ByValWrap(MakeWrap);
  sa := MakeArr; sb := sa; sa := sa; ByValArr(sa); ByValArr(MakeArr); MakeArr;
  ByValOpen(sa); ByValOpen([a, b]); ByValOpen([Open]);
  OutIt(a); VarIt(a);
  var c := a; var d := Open; var e: TRef; e := d;
  a := if b.h > 0 then Open else b;
  a := if b.h < 0 then Open else b;
  ByConst(if b.h > 0 then a else Open);
  Check('end', a); Check('end b', b);
end;

procedure Containers;
var d, e: array of TRef; a: TRef; p: PRef; o: TBox; sa: TArr; n, m: TNode;
begin
  a := Open;
  SetLength(d, 3); d[0] := Open; d[1] := a; d[2] := d[0];
  SetLength(d, 10); SetLength(d, 2);
  e := d; SetLength(e, 3); e[0] := Open;
  Check('d0', d[0]);
  e := Copy(d, 0, 2); e := [a, Open, d[0], FromLocal];
  e := MakeDyn; MakeDyn; d := nil; e := e;
  New(p); p^ := a; p^ := Open; Dispose(p);
  o := TBox.Create; o.f := Open; o.P := a; o.P := Open; o.Q := a; o.Q := FromLocal;
  a := o.P; a := o.Q; o.items := [a, a]; o.Free;
  sa[0] := a; for var x in sa do Check('forin', x);
  e := [a, Open]; for var y in e do Check('forin dyn', y);
  n.r := Open; SetLength(n.kids, 1); n.kids[0].r := Open;
  m := n; n.r := n.kids[0].r; Check('node', n.r);
end;

procedure Loops;
var i: integer; a: TRef;
begin
  for i := 1 to 3 do
  begin
    var v := Open;
    var u: TRef;
    u := v;
    a := v;
    if Open.h > 0 then ByVal(Open);
    if i = 2 then continue;
  end;
  i := 0;
  while (i < 3) and (Open.h > 0) do inc(i);
end;

procedure Raiser; var a: TRef; begin a := Open; ByVal(a); raise Exception.Create('x') end;
procedure RaiseInArg(x: TRef); begin raise Exception.Create('y') end;
function RaiseResult: TRef; begin Result := Open; raise Exception.Create('z') end;
procedure Exceptions;
var a: TRef;
begin
  try Raiser except end;
  try RaiseInArg(Open) except end;
  try a := RaiseResult except end;
  try
    a := Open;
    try raise Exception.Create('q') finally ByVal(a) end;
  except end;
end;

type TProc = reference to procedure;
function Capture: TProc;
var r: TRef;
begin
  r := Open;
  Result := procedure () => begin Check('closure', r) end;
end;
procedure Closures;
var f, g: TProc;
begin
  f := Capture(); g := f; f(); f := nil; g();
end;

type generic TCell<T> = record value: T end;
generic function Id<T>(x: T): T; begin Result := x end;
type
  generic TList<T> = class
    items: array of T;
    n: integer;
    procedure Add(x: T);
    function Get(i: integer): T;
  end;
procedure TList.Add(x: T);
begin
  if n = Length(items) then SetLength(items, 2 * n + 1);
  items[n] := x; inc(n);
end;
function TList.Get(i: integer): T; begin Result := items[i] end;
procedure Generics;
var l: specialize TList<TRef>; a: TRef; c: specialize TCell<TRef>;
begin
  l := specialize TList<TRef>.Create;
  for var i := 1 to 9 do l.Add(Open);
  a := l.Get(3); l.Add(a); a := specialize Id<TRef>(a);
  c.value := a;
  Check('generic', a);
  l.Free;
end;

procedure Tuples;
var a, b: TRef;
begin
  a := Open; b := Open;
  (a, b) := (b, a);
  var (c, d) := (Open, a);
  Check('tuple', a); Check('tuple', b); Check('tuple', c); Check('tuple', d);
end;

function Gen: iterator TRef;
begin
  yield Open;
  var k := Open;
  yield k;
  yield k;
end;
function Get(x: TRef): async TRef;
begin Check('async arg', x); Result := x end;
function Fresh: async TRef; begin Result := Open end;
function UseAsync: async integer;
var a, b: TRef;
begin
  a := Open;
  b := await Get(a);
  b := await Fresh();
  await Fresh();
  var t := Get(a);
  b := await t;
  b := await t;
  Check('await', b);
  Result := 0;
end;
procedure Iterators;
var a: TRef;
begin
  for var x in Gen() do begin Check('iter', x); a := x end;
  Check('after iter', a);
  for var y in Gen() do break;
  Wait(UseAsync());
end;

var
  Global, Global2: TRef;
  GlobalList: array of TRef;
begin
  Basics; Containers; Loops; Exceptions; Closures; Generics; Tuples; Iterators;
  Global := Open; Global2 := Global; GlobalList := [Global, Open];
  begin
    var inl := Global;
  end;
  writeln('done');
  if ParamCount > 0 then Halt(0);
end.
