{ Owned dynamic array fields (objfpc): `F: array of TFoo owned` in a class
  owns every element. SetLength(F, n) frees the elements that go (the last
  first) and makes the new ones nil; when the class's object is freed, after
  its destructor, all its elements are freed, the last first, and then the
  array. Assigning to an element frees the object it had; `move F[i]` gives
  it up. The array is not assigned or copied as a whole (SetLength(F, 0)
  empties it). A child destructor that raises does not stop the others: its
  exception is raised afterwards.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/owned-dynarray-fields.expected
  RUN: %p3 --mode=objfpc -O2 -fno-range-checks %s -o %t.fast
  RUN: %t.fast | diff - %S/owned-dynarray-fields.expected
}
program owneddynarrayfields;

type
  TChild = class
    Name: string;
    Fail: Boolean;
    constructor Create(const N: string; F: Boolean = false);
    destructor Destroy; override;
  end;

  TList = class
    Items: array of TChild owned;
    Tail: TChild owned;
    procedure Add(const N: string);
    function Take(I: Integer): TChild;
    function Count: Integer;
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

procedure TList.Add(const N: string);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := TChild.Create(N);
end;

function TList.Take(I: Integer): TChild;
begin
  Result := move Items[I];
end;

function TList.Count: Integer;
begin
  Result := Length(Items);
end;

var
  L: TList;
  T: TChild;
begin
  writeln('-- grow, then free');
  L := TList.Create;
  L.Add('a');
  L.Add('b');
  L.Add('c');
  L.Tail := TChild.Create('tail');
  writeln('count ', L.Count);
  L.Free;

  writeln('-- shrink');
  L := TList.Create;
  L.Add('a');
  L.Add('b');
  L.Add('c');
  L.Add('d');
  SetLength(L.Items, 2);
  writeln('count ', L.Count);
  SetLength(L.Items, 0);
  writeln('count ', L.Count);
  L.Free;

  writeln('-- assign over an element, move out');
  L := TList.Create;
  L.Add('a');
  L.Add('b');
  L.Items[0] := TChild.Create('a2');
  L.Items[1] := nil;
  writeln('nil: ', L.Items[1] = nil);
  L.Items[1] := TChild.Create('b2');
  T := L.Take(1);
  writeln('took ', T.Name, ', slot nil: ', L.Items[1] = nil);
  L.Free;
  writeln('alive: ', T.Name);
  T.Free;

  writeln('-- shrink to one');
  L := TList.Create;
  L.Add('a');
  L.Add('b');
  SetLength(L.Items, 1);
  writeln('left: ', L.Items[0].Name);
  L.Free;

  writeln('-- a child destructor raises');
  L := TList.Create;
  L.Add('x');
  L.Add('y');
  L.Items[1].Fail := True;
  L.Add('z');
  try
    L.Free;
  except
    on E: Exception do
      writeln('caught: ', E.Message);
  end;

  writeln('-- a child destructor raises in SetLength');
  L := TList.Create;
  L.Add('p');
  L.Add('q');
  L.Items[1].Fail := True;
  try
    SetLength(L.Items, 0);
  except
    on E: Exception do
      writeln('caught: ', E.Message, ', count ', L.Count);
  end;
  L.Free;
  writeln('done');
end.
