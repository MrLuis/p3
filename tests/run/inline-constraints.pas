{ Generic constraints where the type parameter is declared (objfpc), as in
  Free Pascal and Delphi: <T: class>, with `;` before the next parameter, and
  one constraint for the parameters a `,` joins. The same checks as `where`,
  which can follow. The `>` may touch the `=` after it (`>=class`).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/inline-constraints.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/inline-constraints.expected
}
program inlineconstraints;

type
  IName = interface(IUnknown)
    function Name: string;
  end;

  TNamed = class(TInterfacedObject, IName)
    function Name: string;
  end;

  TCounter = class(TObject)
    N: longint;
    constructor Create;
    destructor Destroy; override;
  end;

  TKid = class(TCounter)
  end;

  TPoint = record
    X, Y: longint;
  end;

  generic TObjectList<T:class>=class
    Items: array of T;
    destructor Destroy; override;
    procedure Add(Item: T);
    function IndexOf(Item: T): longint;
  end;

  { T is a class; U and V are records }
  generic TMix<T: class; U, V: record> = class
    Obj: T;
    A: U;
    B: V;
  end;

  { K can be anything }
  generic TMap<K; V: class> = class
    Key: K;
    Value: V;
  end;

  generic TFactory<T: TCounter, constructor> = class
    function Make: T;
    generic function Pick<R: class>(A, B: R; First: boolean): R;
  end;

  { both: where adds to it }
  generic TBoth<T: class> where T: constructor = class
    function Make: T;
  end;

  generic TArr<T>=array of T;
  TPoints=specialize TArr<TPoint>;

constructor TCounter.Create;
begin
  N := 7;
end;

destructor TCounter.Destroy;
begin
  writeln('destroy ', N);
  inherited Destroy;
end;

function TNamed.Name: string;
begin
  Result := 'named';
end;

destructor TObjectList.Destroy;
var
  I: longint;
begin
  for I := 0 to High(Items) do
    Items[I].Free;
  inherited Destroy;
end;

procedure TObjectList.Add(Item: T);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
end;

function TObjectList.IndexOf(Item: T): longint;
var
  I: longint;
begin
  Result := -1;
  for I := 0 to High(Items) do
    if Items[I] = Item then
      Exit(I);
end;

function TFactory.Make: T;
begin
  Result := T.Create;
end;

generic function TFactory.Pick<R: class>(A, B: R; First: boolean): R;
begin
  if First then
    Result := A
  else
    Result := B;
end;

function TBoth.Make: T;
begin
  Result := T.Create;
end;

generic function NameOf<T: IName>(const A: T): string;
begin
  Result := A.Name;
end;

generic function Size<T>: longint;
begin
  Result := SizeOf(T);
end;

const
  NoPoints: specialize TArr<longint>=nil;

var
  List: specialize TObjectList<TCounter>;
  Mix: specialize TMix<TKid, TPoint, TPoint>;
  Map: specialize TMap<longint, TCounter>;
  Factory: specialize TFactory<TKid>;
  Both: specialize TBoth<TCounter>;
  Points: TPoints;
  C, D: TCounter;
begin
  C := TCounter.Create;
  List := specialize TObjectList<TCounter>.Create;
  List.Add(C);
  List.Add(TKid.Create);
  List.Items[1].N := 8;
  writeln('index ', List.IndexOf(C), ' ', List.IndexOf(nil));

  Factory := specialize TFactory<TKid>.Create;
  Mix := specialize TMix<TKid, TPoint, TPoint>.Create;
  Mix.Obj := Factory.Make;
  Mix.A.X := 3;
  Mix.B.Y := 4;
  writeln('mix ', Mix.Obj.N + Mix.A.X + Mix.B.Y);

  Map := specialize TMap<longint, TCounter>.Create;
  Map.Key := 5;
  Map.Value := C;
  writeln('map ', Map.Key, ' ', Map.Value.N);

  D := Factory.specialize Pick<TCounter>(C, Mix.Obj, false);
  writeln('pick ', D = Mix.Obj);

  Both := specialize TBoth<TCounter>.Create;
  D := Both.Make;
  writeln('both ', D.N);
  D.Free;

  writeln(specialize NameOf<TNamed>(TNamed.Create));
  SetLength(Points, 2);
  writeln('points ', Length(Points), ' ', Length(NoPoints));
  { the > of the type arguments, then = }
  if specialize Size<int64>=8 then
    writeln('size');

  Mix.Obj.Free;
  Mix.Free;
  Map.Free;
  Factory.Free;
  Both.Free;
  List.Free;
end.
