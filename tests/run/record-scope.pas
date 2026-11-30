{ A variable declared by a statement, of a type with management operators,
  is finalized when its block ends (a `for var x in`'s with the loop), and
  however the block is left: its end, continue, break, exit, an exception,
  an abandoned iterator. Nothing is finalized for a block not entered, nor
  before a variable's first value. A variable a closure may use keeps the
  lifetime it had.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN:  %t > %t.out
  RUN: diff %S/record-scope.expected %t.out
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN:  %t.O2 > %t.O2.out
  RUN: diff %S/record-scope.expected %t.O2.out
  RUN: %p3 --mode=objfpc -g %s -o %t.g
  RUN:  %t.g > %t.g.out
  RUN: diff %S/record-scope.expected %t.g.out
}
program recordscope;
{$modeswitch advancedrecords}
type
  TRec = record
    id: integer;
    class operator Finalize(var r: TRec);
  end;
  TCounted = record
    id: integer;
    class operator AddRef(var r: TCounted);
    class operator Finalize(var r: TCounted);
  end;
  TProc = reference to procedure;
class operator TRec.Finalize(var r: TRec); begin writeln('  fin ', r.id) end;
class operator TCounted.AddRef(var r: TCounted); begin writeln('  addref ', r.id) end;
class operator TCounted.Finalize(var r: TCounted); begin writeln('  counted fin ', r.id) end;
function Make(i: integer): TRec; begin Result.id := i end;
procedure Boom; begin raise Exception.Create('boom') end;
procedure Blocks;
begin
  writeln(' nested');
  var a := Make(1);
  begin
    var b := Make(2);
    writeln(' inner');
  end;
  writeln(' outer');
  if a.id = 1 then
  begin
    var c := Make(3);
  end;
  var d, e: TRec;
  d.id := 4; e.id := 5;
  writeln(' end');
end;
procedure Jumps;
var i: integer;
begin
  for i := 1 to 4 do
  begin
    var v := Make(10 + i);
    if i = 1 then continue;
    if i = 3 then break;
    writeln(' body ', v.id);
  end;
  i := 0;
  repeat
    var r := Make(20 + i);
    inc(i);
    writeln(' repeat ', r.id);
  until i = 2;
  writeln(' while');
  i := 0;
  while i < 2 do
  begin
    var u: TRec;
    inc(i);
    u.id := 30 + i;
  end;
  writeln(' exit');
  begin
    var x := Make(40);
    exit;
  end;
end;
procedure Changed;
begin
  try
    var w := Make(50);
    w := Make(51);
    w.id := 52;
    Boom;
  except writeln(' caught') end;
  try
    var o := Make(60);
    try
      var p := Make(61);
      Boom;
    finally writeln(' finally') end;
  except writeln(' caught') end;
  writeln(' end');
end;
procedure Handlers;
begin
  try Boom except
    var h := Make(65);
    writeln(' in handler');
  end;
  case 1 of
    1: begin var c := Make(66) end;
  else
    var z := Make(67);
  end;
  writeln(' end');
end;
procedure Loops;
var arr: array[0..1] of TRec;
begin
  arr[0].id := 70; arr[1].id := 71;
  for var x in arr do writeln(' item ', x.id);
  writeln(' after for-in');
  var (p, q) := (Make(72), 5);
  writeln(' end');
end;
procedure Counted;
var keep: TCounted;
begin
  keep.id := 80;
  for var i := 1 to 2 do
  begin
    var c := keep;
    writeln(' pass');
  end;
  begin
    var e: TCounted;
    e := keep;
    var arr: array[0..0] of TCounted;
    arr[0] := keep;
    var dyn := [keep];
  end;
  writeln(' end');
end;
function Gen: iterator integer;
begin
  var g := Make(90);
  yield 1;
  yield 2;
end;
procedure Abandon;
begin
  for var n in Gen() do break;
  writeln(' after');
end;
{ a closure keeps the variable alive past its block }
function Capture: TProc;
begin
  Result := nil;
  begin
    var k := Make(95);
    Result := procedure () => writeln(' closure sees ', k.id);
  end;
  writeln(' block ended');
end;
procedure Closures;
var f: TProc;
begin
  f := Capture(); f(); writeln(' drop'); f := nil;
end;
var later: TProc;
begin
  writeln('Blocks'); Blocks;
  writeln('Jumps'); Jumps;
  writeln('Changed'); Changed;
  writeln('Handlers'); Handlers;
  writeln('Loops'); Loops;
  writeln('Counted'); Counted;
  writeln('Abandon'); Abandon;
  writeln('Closures'); Closures;
  writeln('Main');
  begin
    var m := Make(96);
    later := procedure () => writeln(' later sees ', m.id);
  end;
  begin
    var n := Make(97);
  end;
  later();
  try var t := Make(98); Boom except writeln(' caught') end;
  var last := Make(99);
  writeln('done');
end.
