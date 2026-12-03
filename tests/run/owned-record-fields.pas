{ Owned fields in records (objfpc): `F: TFoo owned` in a record frees its
  object when the record's life ends: a local record at the end of its
  routine, a global one at exit, a record in a class or an array when that is
  freed. The last declared field is freed first, and a destructor that raises
  does not stop the others. A record with owned fields is not copied (not
  assigned, passed by value or returned): it is used where it lives, or
  passed as var or const.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/owned-record-fields.expected
  RUN: %p3 --mode=objfpc -O2 -fno-range-checks %s -o %t.fast
  RUN: %t.fast | diff - %S/owned-record-fields.expected
}
program ownedrecordfields;

type
  TChild = class
    Name: string;
    Fail: Boolean;
    constructor Create(const N: string; F: Boolean = false);
    destructor Destroy; override;
  end;

  TPair = record
    Name: string;
    A: TChild owned;
    B: TChild owned;
  end;

  TGroup = record
    Id: Integer;
    P: TPair;
    Kids: array[1..2] of TChild owned;
    More: array of TChild owned;
  end;

  THolder = class
    R: TPair;
    G: TGroup;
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

var
  GlobalPair: TPair;

procedure Show(const P: TPair);
begin
  writeln('show ', P.Name, ' ', P.A.Name, ' ', P.B.Name);
end;

procedure Fill(var P: TPair; const N: string);
begin
  P.Name := N;
  P.A := TChild.Create(N + '.a');
  P.B := TChild.Create(N + '.b');
end;

procedure Local;
var
  P: TPair;
begin
  Fill(P, 'local');
  Show(P);
  writeln('end of Local');
end;

procedure Replace;
var
  P: TPair;
  T: TChild owned;
begin
  Fill(P, 'r');
  P.A := TChild.Create('r.a2'); { frees r.a }
  T := move P.B;
  writeln('moved ', T.Name, ', field nil: ', P.B = nil);
  writeln('end of Replace');
end;

procedure Early(Flag: Boolean);
var
  P: TPair;
begin
  Fill(P, 'early');
  if Flag then
    exit;
  writeln('not early');
end;

procedure Nested;
var
  G: TGroup;
begin
  G.Id := 1;
  Fill(G.P, 'g');
  G.Kids[1] := TChild.Create('k1');
  G.Kids[2] := TChild.Create('k2');
  SetLength(G.More, 2);
  G.More[0] := TChild.Create('m0');
  G.More[1] := TChild.Create('m1');
  writeln('end of Nested');
end;

procedure Raising;
var
  P: TPair;
begin
  Fill(P, 'x');
  P.B.Fail := True;
  writeln('end of Raising');
end;

var
  H: THolder;
begin
  writeln('-- local');
  Local;
  writeln('-- replace and move');
  Replace;
  writeln('-- exit early, and not');
  Early(True);
  Early(False);
  writeln('-- nested record, arrays');
  Nested;
  writeln('-- in a class');
  H := THolder.Create;
  Fill(H.R, 'h');
  Fill(H.G.P, 'hg');
  H.G.Kids[2] := TChild.Create('hk');
  H.Free;
  writeln('-- a destructor raises');
  try
    Raising;
  except
    on E: Exception do
      writeln('caught: ', E.Message);
  end;
  writeln('-- global');
  Fill(GlobalPair, 'glob');
  writeln('done');
end.
