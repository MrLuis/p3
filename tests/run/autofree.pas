{ autofree (objfpc): `x: TFoo autofree` frees its object as an owned variable
  does: when it is given another object (or nil), and when its routine or
  block ends, however it ends (the last declared first). Nothing else is
  checked, unlike owned: no `move`, no use-after-move, no escape analysis;
  the object can be kept in other variables (the programmer's to look
  after).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/autofree.expected
  RUN: %p3 --mode=objfpc -O2 -fno-range-checks %s -o %t.fast
  RUN: %t.fast | diff - %S/autofree.expected
}
program autofreedemo;
uses sysutils;

type
  TRes = class
    Name: string;
    constructor Create(const AName: string);
    destructor Destroy; override;
  end;

constructor TRes.Create(const AName: string);
begin
  Name := AName;
  Writeln('  open ', Name);
end;

destructor TRes.Destroy;
begin
  Writeln('  free ', Name);
  inherited;
end;

var
  Keep: TRes;

procedure Basic;
var
  a: TRes autofree;
  b: TRes autofree;
begin
  Writeln('basic');
  a := TRes.Create('a');
  b := TRes.Create('b');
  Writeln('  body');
end;

procedure Reassign;
var
  a: TRes autofree;
begin
  Writeln('reassign');
  a := TRes.Create('one');
  a := TRes.Create('two');
  Writeln('  now ', a.Name);
  a := nil;
  Writeln('  nil');
end;

procedure Aliases;
var
  a: TRes autofree;
  r: TRes;
begin
  Writeln('aliases');
  a := TRes.Create('x');
  r := a;      // not tracked: a plain reference
  Keep := a;   // kept past the routine: dangles, not checked
  Writeln('  r = ', r.Name);
end;

procedure Early(n: Integer);
var
  a: TRes autofree;
begin
  Writeln('early ', n);
  a := TRes.Create('early');
  if n > 0 then
    exit;
  Writeln('  no exit');
end;

procedure Raises;
var
  a: TRes autofree;
begin
  Writeln('raises');
  a := TRes.Create('raised');
  raise Exception.Create('boom');
end;

procedure InlineVars;
var
  i: Integer;
begin
  Writeln('inline');
  for i := 1 to 2 do
  begin
    var t: TRes autofree := TRes.Create('t' + IntToStr(i));
    Writeln('  loop ', i);
  end;
  var u: TRes autofree := TRes.Create('u');
  defer Writeln('  deferred, u alive: ', u.Name);
  Writeln('  end of body');
end;

begin
  Basic;
  Reassign;
  Aliases;
  Keep := nil;
  Early(1);
  Early(0);
  try
    Raises;
  except
    on E: Exception do Writeln('  caught ', E.Message);
  end;
  InlineVars;
end.
