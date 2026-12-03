{ Owned fields (objfpc): `F: TFoo owned` in a class. The object is freed
  when the class's object is freed, after its destructor has run, the last
  declared field first, a derived class's fields before its parent's. A
  field is nil until assigned, so a constructor that raises frees what it
  had made. Assigning to the field frees the object it had; `move F` gives
  the object up and leaves nil. A child destructor that raises does not
  stop the others: its exception is raised once the object is freed.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/owned-fields.expected
  RUN: %p3 --mode=objfpc -O2 -fno-range-checks %s -o %t.fast
  RUN: %t.fast | diff - %S/owned-fields.expected
}
program ownedfields;

type
  TChild = class
    Name: string;
    Fail: Boolean;
    constructor Create(const N: string; F: Boolean = false);
    destructor Destroy; override;
  end;

  TParent = class
    A: TChild owned;
    B: TChild owned;
    Plain: TChild;            // not owned
    constructor Create;
    destructor Destroy; override;
    procedure Replace;
    function TakeA: TChild;
  end;

  TDerived = class(TParent)
    C: TChild owned;
    constructor Create;
    destructor Destroy; override;
  end;

  TNoDestructor = class
    A: TChild owned;
    constructor Create;
  end;

  TBoom = class
    A: TChild owned;
    B: TChild owned;
    C: TChild owned;
    constructor Create(Fail: Boolean);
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

constructor TParent.Create;
begin
  A := TChild.Create('A');
  B := TChild.Create('B');
  Plain := A;
end;

destructor TParent.Destroy;
begin
  writeln('parent destroy');
  inherited;
end;

procedure TParent.Replace;
begin
  A := TChild.Create('A2');   // the object A had is freed
  Plain := A;
end;

function TParent.TakeA: TChild;
begin
  Result := move A;
end;

constructor TDerived.Create;
begin
  inherited Create;
  C := TChild.Create('C');
end;

destructor TDerived.Destroy;
begin
  writeln('derived destroy');
  inherited;
end;

constructor TNoDestructor.Create;
begin
  A := TChild.Create('N');
end;

constructor TBoom.Create(Fail: Boolean);
begin
  A := TChild.Create('A');
  if Fail then
    raise Exception.Create('constructor failed');
  B := TChild.Create('B', True);
  C := TChild.Create('C');
end;

var
  P: TParent;
  D: TDerived;
  N: TNoDestructor;
  T: TChild;
  Boom: TBoom;
begin
  writeln('-- assign over a field, free');
  P := TParent.Create;
  P.Replace;
  P.Free;

  writeln('-- derived, fields of both classes');
  D := TDerived.Create;
  D.Free;

  writeln('-- no destructor written');
  N := TNoDestructor.Create;
  N.Free;

  writeln('-- move out of a field');
  P := TParent.Create;
  T := P.TakeA;
  writeln('took ', T.Name, ', A is nil: ', P.A = nil);
  P.Free;
  writeln('T alive: ', T.Name);
  T.Free;

  writeln('-- the constructor raises');
  try
    Boom := TBoom.Create(True);
  except
    on E: Exception do
      writeln('caught: ', E.Message);
  end;

  writeln('-- a child destructor raises');
  Boom := TBoom.Create(False);
  try
    Boom.Free;
  except
    on E: Exception do
      writeln('caught: ', E.Message);
  end;

  writeln('-- assign nil, then free');
  Boom := TBoom.Create(False);
  Boom.A := nil;
  Boom.A := nil;
  writeln('A is nil: ', Boom.A = nil);
  Boom.B.Fail := False;
  Boom.Free;
  writeln('done');
end.
