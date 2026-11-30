{ Which operators a copy calls. With AddRef and no Copy, an assignment
  counts the new value and finalizes the one it overwrites. With Copy it
  calls Copy alone (as Free Pascal does). A record without them copies
  field by field, each by its own rule. Last: temporaries an exception
  passes in the routine that made them are still released (also -O2).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN:  %t > %t.out
  RUN: diff %S/record-copy.expected %t.out
  RUN: %p3 --mode=objfpc -O2 %s -o %t.O2
  RUN:  %t.O2 > %t.O2.out
  RUN: diff %S/record-copy.expected %t.O2.out
}
program recordcopy;
{$modeswitch advancedrecords}
{$interfaces com}
type
  TCounted = record
    id: integer;
    class operator AddRef(var r: TCounted);
    class operator Finalize(var r: TCounted);
  end;
  TCopied = record
    id: integer;
    class operator AddRef(var r: TCopied);
    class operator Copy(constref src: TCopied; var dst: TCopied);
    class operator Finalize(var r: TCopied);
  end;
  { Copy alone, its source a const parameter }
  TOnlyCopy = record
    id: integer;
    class operator Copy(const src: TOnlyCopy; var dst: TOnlyCopy);
  end;
  TPlain = record
    id: integer;
    class operator Finalize(var r: TPlain);
  end;
  TMixed = record
    name: string;
    counted: TCounted;
    copied: TCopied;
    plain: TPlain;
  end;
  IThing = interface
    procedure Nop;
  end;
  TThing = class(TInterfacedObject, IThing)
    destructor Destroy; override;
    procedure Nop;
  end;

class operator TCounted.AddRef(var r: TCounted);
begin
  writeln('  counted addref ', r.id);
end;

class operator TCounted.Finalize(var r: TCounted);
begin
  writeln('  counted fin ', r.id);
end;

class operator TCopied.AddRef(var r: TCopied);
begin
  writeln('  copied addref ', r.id);
end;

class operator TCopied.Copy(constref src: TCopied; var dst: TCopied);
begin
  writeln('  copied copy ', src.id, ' over ', dst.id);
  dst.id := src.id;
end;

class operator TCopied.Finalize(var r: TCopied);
begin
  writeln('  copied fin ', r.id);
end;

class operator TOnlyCopy.Copy(const src: TOnlyCopy; var dst: TOnlyCopy);
begin
  writeln('  onlycopy ', src.id, ' over ', dst.id);
  dst.id := src.id;
end;

class operator TPlain.Finalize(var r: TPlain);
begin
  writeln('  plain fin ', r.id);
end;

destructor TThing.Destroy;
begin
  writeln('  thing destroyed');
  inherited Destroy;
end;

procedure TThing.Nop;
begin
end;

function Counted(i: integer): TCounted;
begin
  Result.id := i;
end;

function Copied(i: integer): TCopied;
begin
  Result.id := i;
end;

procedure TakeCounted(x: TCounted);
begin
  writeln(' in ', x.id);
end;

procedure AddRefOnly;
var a, b: TCounted;
begin
  a.id := 1;
  b.id := 2;
  writeln(' a := b');
  a := b;
  writeln(' a := a');
  a := a;
  writeln(' a := Counted(3)');
  a := Counted(3);
  writeln(' by value');
  TakeCounted(a);
  writeln(' in a loop');
  for var i := 1 to 2 do
  begin
    var v := Counted(10 + i);
  end;
  writeln(' end');
end;

procedure WithCopy;
var a, b: TCopied; s, t: array[0..1] of TCopied; c, d: TOnlyCopy;
begin
  a.id := 1;
  b.id := 2;
  writeln(' a := b');
  a := b;
  writeln(' a := a');
  a := a;
  writeln(' a := Copied(3)');
  a := Copied(3);
  writeln(' arrays');
  s[0].id := 4;
  s[1].id := 5;
  t[0].id := 6;
  t[1].id := 7;
  t := s;
  writeln(' copy alone');
  c.id := 8;
  d.id := 9;
  d := c;
  writeln(' end');
end;

procedure FieldByField;
var m, n: TMixed;
begin
  m.name := 'm'; m.counted.id := 20; m.copied.id := 21; m.plain.id := 22;
  n.name := 'n'; n.counted.id := 30; n.copied.id := 31; n.plain.id := 32;
  writeln(' n := m');
  n := m;
  writeln(' ', n.name, ' ', n.counted.id, ' ', n.copied.id, ' ', n.plain.id);
  writeln(' n := n');
  n := n;
  writeln(' end');
end;

procedure RaiseCounted(const x: TCounted);
begin
  raise Exception.Create('x');
end;

procedure RaiseThing(const x: IThing);
begin
  raise Exception.Create('y');
end;

function NewThing: IThing;
begin
  Result := TThing.Create;
end;

procedure Passed;
begin
  try
    RaiseCounted(Counted(40));
  except
    writeln(' caught');
  end;
  try
    RaiseThing(NewThing);
  except
    writeln(' caught');
  end;
  writeln(' end');
end;

begin
  writeln('AddRef');
  AddRefOnly;
  writeln('Copy');
  WithCopy;
  writeln('Fields');
  FieldByField;
  writeln('Exceptions');
  Passed;
end.
