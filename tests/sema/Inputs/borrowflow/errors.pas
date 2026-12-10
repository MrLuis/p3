{$H+}
program errors;
type
  TBox = class
    Name: string;
    Next: TBox;
  end;
  TBody = reference to procedure;
  ITake = interface
    procedure Take(borrowed B: TBox);
  end;
  TBase = class(TInterfacedObject)
    procedure V(borrowed B: TBox); virtual;
  end;
  TDer = class(TBase, ITake)
    procedure V(B: TBox); override;
    procedure Take(B: TBox);
    procedure M(borrowed B: TBox);
  end;
  generic TList<T> = class
    procedure Put(borrowed Item: T);
  end;
var
  G: TBox;
  H: TBody;

procedure TBase.V(borrowed B: TBox);
begin
end;

procedure TDer.V(B: TBox);
begin
end;

procedure TDer.Take(B: TBox);
begin
end;

procedure TDer.M(B: TBox);
begin
end;

procedure TList.Put(Item: T);
begin
end;

procedure Fwd(borrowed B: TBox); forward;
procedure Fwd(B: TBox);
begin
end;

generic procedure Gen<T>(borrowed B: T); forward;
generic procedure Gen<T>(B: T);
begin
end;

procedure Chain(borrowed B: TBox);
var
  X, Y: TBox;
  I: Integer;
begin
  for I := 1 to 2 do
  begin
    G := Y;
    Y := X;
    X := B;
  end;
end;

function Returned(borrowed B: TBox): TBox;
var
  X: TBox;
begin
  X := TBox(B);
  if X <> nil then
    exit(X);
  Result := X;
end;

procedure Expressions(borrowed B, C: TBox);
begin
  var X := B;
  var Y: TBox := if X <> nil then X else nil;
  var Z := case 1 of 1: C else nil end;
  G := Y;
  G := Z;
  G := B as TBox;
  G := B ?? C;
end;

procedure Captured(borrowed B: TBox);
var
  X: TBox;
begin
  X := B;
  H := procedure => writeln(X.Name);
  H := procedure[X] => writeln(X.Name);
end;

procedure Nested(borrowed B: TBox);
var
  X: TBox;

  procedure Inner;
  begin
    G := X;
  end;

begin
  X := B;
  Inner;
end;

procedure Keep(B: TBox);
begin
  G := B;
end;

procedure PassedOn(borrowed B: TBox);
var
  X: TBox;
begin
  Keep(B);
  X := B;
  Keep(X);
  unsafe
    Keep(B);
  end;
end;

procedure Look(borrowed B: TBox);
begin
  writeln(B.Name);
end;

procedure Fine(borrowed B: TBox);
var
  X, N: TBox;
begin
  X := B;
  N := X.Next;
  G := N;
  Look(B);
  Look(X);
  writeln(X.Name);
end;

var
  L: specialize TList<TBox>;

begin
  specialize Gen<TBox>(G);
end.
