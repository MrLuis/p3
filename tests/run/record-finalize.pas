{ class operator Finalize: it runs when a record's lifetime ends (locals,
  value parameters, temporaries, elements, fields, dispose, out arguments,
  globals, also on an exception or Halt), not when an assignment overwrites
  one. A function's result moves into the variable it is assigned to.
  RUN: rm -rf %t.dir && mkdir -p %t.dir
  RUN: cp %S/Inputs/record-finalize/finres.pas %t.dir
  RUN: %p3 --mode=objfpc -I %t.dir %s -o %t
  RUN:  %t > %t.out
  RUN: diff %S/record-finalize.expected %t.out
  RUN:  %t halt > %t.halt.out
  RUN: diff %S/record-finalize.expected %t.halt.out
  RUN: %p3 --mode=objfpc -O2 -I %t.dir %s -o %t.O2
  RUN:  %t.O2 > %t.O2.out
  RUN: diff %S/record-finalize.expected %t.O2.out
  RUN: %p3 --mode=objfpc -g -I %t.dir %s -o %t.g
  RUN:  %t.g > %t.g.out
  RUN: diff %S/record-finalize.expected %t.g.out
  RUN: %p3 --mode=objfpc -c %t.dir/finres.pas -o %t.dir/finres.o
  RUN: %p3 --mode=objfpc -fseparate-units -I %t.dir %s -o %t.sep
  RUN:  %t.sep > %t.sep.out
  RUN: diff %S/record-finalize.expected %t.sep.out
}
program recordfinalize;
{$modeswitch advancedrecords}
uses finres;
type
  PRes = ^TRes;
  TWrap = record a: TRes; n: integer end;
  TPlain = record s: string end;
  THolder = class f: TRes; items: array of TRes; end;
  TPair = array[0..1] of TRes;
  TStats = record
    class var Last: TRes;
  end;

function MakePair: TPair;
begin Result[0].id := 70; Result[1].id := 71 end;

function ViaExit: TRes;
var l: TRes;
begin l.id := 6; exit(l) end;

procedure ByVal(x: TRes); begin writeln(' in byval ', x.id) end;
procedure OutIt(out x: TRes); begin writeln(' in out ', x.id); x.id := 2 end;

procedure Assigns;
var a, b: TRes; w, w2: TWrap;
begin
  a.id := 1; a.name := 'a'; b.id := 2; b.name := 'b';
  writeln(' a:=b'); a := b;
  writeln(' a:=a'); a := a;
  writeln(' a:=Make'); a := Make(3);
  writeln(' discard'); Make(4);
  writeln(' member'); writeln(' ', Make(5).id);
  writeln(' viaexit'); b := ViaExit;
  writeln(' byval'); ByVal(a);
  writeln(' out'); OutIt(a);
  writeln(' wrap'); w.a.id := 7; w2.a.id := 8; w2 := w;
  writeln(' end');
end;

procedure Containers;
var d, e: array of TRes; sa: TPair; p: PRes; h: THolder;
begin
  writeln(' pair'); sa := MakePair;
  writeln(' discard pair'); MakePair;
  writeln(' dyn'); SetLength(d, 3); d[0].id := 30; d[1].id := 31; d[2].id := 32;
  writeln(' grow'); SetLength(d, 5); SetLength(d, 3);
  writeln(' share'); e := d; d := nil;
  writeln(' ctor list'); d := [Make(33), Make(34)];
  writeln(' new'); New(p); p^.id := 21; writeln(' dispose'); Dispose(p);
  writeln(' class'); h := THolder.Create; h.f.id := 22; SetLength(h.items, 1); h.items[0].id := 23; h.Free;
  writeln(' end');
end;

procedure Raiser;
var a: TRes;
begin a.id := 40; raise Exception.Create('x') end;

procedure RaiseWithTemp;
begin
  if Make(41).id > 0 then raise Exception.Create('y');
end;

procedure Loops;
var i: integer;
begin
  for i := 1 to 3 do
  begin
    if (i = 2) and (Make(100 + i).id > 0) then writeln(' two');
  end;
  writeln(' temps done');
  for i := 1 to 2 do
  begin
    var v: TRes;
    v.id := 200 + i;
  end;
  writeln(' end');
end;

function Pick(c: boolean): TRes;
begin Result := if c then Make(50) else Make(51) end;

procedure Conds;
var a: TRes;
begin
  a := Pick(true);
  writeln(' got ', a.id);
end;

type TProc = reference to procedure;
function Capture: TProc;
var r: TRes;
begin
  r.id := 60;
  Result := procedure () => begin writeln(' closure sees ', r.id) end;
end;

procedure Closures;
var f: TProc;
begin
  f := Capture();
  writeln(' call'); f();
  writeln(' drop'); f := nil;
  writeln(' end');
end;

procedure Generics;
var g: specialize TGuard<integer>; s: specialize TGuard<string>;
begin g.value := 5; s.value := 'str' end;


function Get: async TRes;
begin Result := Make(1) end;
function UseAsync: async integer;
begin
  Result := 0;
  var r := await Get();
  writeln(' awaited ', r.id);
end;
function Gen: iterator TRes;
begin yield Make(2); yield Make(3) end;
procedure Iter;
begin
  for var x in Gen() do writeln(' item ', x.id);
  writeln(' end');
end;
procedure ForIn;
var a: array[0..1] of TRes;
begin
  a[0].id := 4; a[1].id := 5;
  for var x in a do writeln(' elem ', x.id);
end;
procedure DynOps;
var d, e: array of TRes;
begin
  d := [Make(6), Make(7), Make(8)];
  writeln(' copy'); e := Copy(d, 0, 2);
  writeln(' end');
end;
procedure Outs(out a: array of TRes);
begin
  a[0].id := 9;
end;

procedure OpenOut;
var a: array[0..1] of TRes;
begin
  a[0].id := 7;
  a[1].id := 8;
  Outs(a);
  writeln(' end');
end;

procedure ByConst(const x: TRes);
begin
  writeln(' const ', x.id);
end;

procedure Constructed;
var one: TRes;
begin
  writeln(' const arg');
  ByConst(TRes.Create(80));
  writeln(' assign');
  one := TRes.Create(81);
  writeln(' conditional');
  one := if one.id > 0 then Make(82) else one;
  writeln(' in a loop');
  for var i := 1 to 2 do
  begin
    var v := TRes.Create(82 + i);
    writeln(' v ', v.id);
  end;
  writeln(' end');
end;

var Global: TRes; Globals: array of TRes;
begin
  writeln('Assigns'); Assigns;
  writeln('Containers'); Containers;
  writeln('Raise'); try Raiser except writeln(' caught') end;
  try RaiseWithTemp except writeln(' caught') end;
  writeln('Loops'); Loops;
  writeln('Conds'); Conds;
  writeln('Closures'); Closures;
  writeln('Generics'); Generics;
  writeln('Async'); Wait(UseAsync());
  writeln('Iter'); Iter;
  writeln('ForIn'); ForIn;
  writeln('DynOps'); DynOps;
  writeln('OpenOut'); OpenOut;
  writeln('Constructed'); Constructed;
  Global.id := 90; SetLength(Globals, 1); Globals[0].id := 91;
  TStats.Last.id := 92;
  begin
    var inl := Make(93);
  end;
  writeln('done');
  if ParamCount > 0 then Halt(0);
end.
