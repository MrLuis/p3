{ defer (objfpc): `defer S` runs S when the statement sequence it is in ends,
  however it ends (the end, exit, break, continue, an exception), after the
  statements that follow it and before the variables declared before it are
  released; several, last first. It is a try-finally around the rest of the
  sequence. `defer` is not reserved: a variable of that name is still one.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/defer.expected
  RUN: %p3 --mode=objfpc -O2 -fno-range-checks %s -o %t.fast
  RUN: %t.fast | diff - %S/defer.expected
}
program deferdemo;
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

procedure Order;
begin
  Writeln('order');
  defer Writeln('  deferred 1');
  defer begin
    Write('  deferred 2');
    Writeln(' (a block)');
  end;
  Writeln('  body');
end;

function Early(n: Integer): Integer;
begin
  defer Writeln('  Early(', n, ') done');
  if n < 0 then
    exit(-1);
  Result := n * 2;
  Writeln('  Early computed ', Result);
end;

procedure Loops;
var
  i: Integer;
begin
  Writeln('loops');
  for i := 1 to 4 do
  begin
    defer Writeln('  end of iteration ', i);
    if i = 2 then
      continue;
    if i = 4 then
      break;
    Writeln('  iteration ', i);
  end;
end;

procedure Raises;
begin
  Writeln('raises');
  defer Writeln('  cleanup after the exception');
  Writeln('  before');
  raise Exception.Create('boom');
  Writeln('  never');
end;

procedure WithOwned;
begin
  Writeln('owned');
  var a: TRes owned := TRes.Create('a');
  defer Writeln('  deferred, a is still alive: ', a.Name);
  var b: TRes owned := TRes.Create('b');
  defer Writeln('  deferred, b is still alive: ', b.Name);
  Writeln('  body');
end;

procedure Nested;
begin
  Writeln('nested');
  defer Writeln('  outer');
  begin
    defer Writeln('  inner');
    Writeln('  in the block');
  end;
  Writeln('  after the block');
end;

procedure Repeated;
var
  n: Integer;
begin
  Writeln('repeat');
  n := 0;
  repeat
    defer Writeln('  deferred ', n);
    inc(n);
  until n >= 2;
end;

{ not the statement: a variable of that name }
var
  defer: Integer;

procedure Other;
begin
  Writeln('other');
end;

begin
  Order;
  Writeln(Early(3));
  Writeln(Early(-5));
  Loops;
  try
    Raises;
  except
    on E: Exception do Writeln('  caught ', E.Message);
  end;
  WithOwned;
  Nested;
  Repeated;
  defer := 7;
  Writeln('defer = ', defer);
  Other;
  defer Writeln('the main block ends');
  Writeln('main body');
end.
