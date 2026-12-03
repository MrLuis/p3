{ Owned array fields (objfpc): `F: array[..] of TFoo owned` in a class owns
  every element. When the class's object is freed, after its destructor, the
  non-nil elements are freed, the last first (a two-dimensional array in
  memory order, backwards), among the class's other owned fields, the last
  declared first. Assigning to an element frees the object it had;
  `move F[i]` gives the object up and leaves nil. A child destructor that
  raises does not stop the others: its exception is raised afterwards.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/owned-array-fields.expected
  RUN: %p3 --mode=objfpc -O2 -fno-range-checks %s -o %t.fast
  RUN: %t.fast | diff - %S/owned-array-fields.expected
}
program ownedarrayfields;

type
  TChild = class
    Name: string;
    Fail: Boolean;
    constructor Create(const N: string; F: Boolean = false);
    destructor Destroy; override;
  end;

  TRow = class
    Items: array[1..3] of TChild owned;
    Grid: array[0..1, 0..1] of TChild owned;
    Single: TChild owned;
    Borrowed: array[1..2] of TChild;     // not owned
    function Take(I: Integer): TChild;
  end;

constructor TChild.Create(const N: string; F: Boolean);
begin
  Name := N;
  Fail := F;
  writeln('create ', N);
end;

destructor TChild.Destroy;
begin
  writeln('destroy ', Name);
  if Fail then
    raise Exception.Create('boom in ' + Name);
  inherited;
end;

function TRow.Take(I: Integer): TChild;
begin
  Result := move Items[I];
end;

var
  R: TRow;
  T: TChild;
  I: Integer;
begin
  writeln('-- some slots set');
  R := TRow.Create;
  R.Items[1] := TChild.Create('i1');
  R.Items[3] := TChild.Create('i3');
  R.Grid[0, 1] := TChild.Create('g01');
  R.Grid[1, 0] := TChild.Create('g10');
  R.Single := TChild.Create('s');
  R.Borrowed[1] := R.Items[1];
  R.Free;

  writeln('-- assign over an element');
  R := TRow.Create;
  R.Items[2] := TChild.Create('a');
  R.Items[2] := TChild.Create('b');
  R.Items[2] := nil;
  writeln('nil: ', R.Items[2] = nil);
  R.Free;

  writeln('-- move out of an element');
  R := TRow.Create;
  R.Items[2] := TChild.Create('m');
  I := 2;
  T := R.Take(I);
  writeln('took ', T.Name, ', slot nil: ', R.Items[2] = nil);
  R.Free;
  writeln('alive: ', T.Name);
  T.Free;

  writeln('-- a child destructor raises');
  R := TRow.Create;
  R.Items[1] := TChild.Create('x');
  R.Items[2] := TChild.Create('y', True);
  R.Items[3] := TChild.Create('z');
  try
    R.Free;
  except
    on E: Exception do
      writeln('caught: ', E.Message);
  end;
  writeln('done');
end.
