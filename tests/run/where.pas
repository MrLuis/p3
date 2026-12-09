{ Generic constraints (objfpc): `where T: ...` says what a type argument must
  be, and is checked where the generic is specialized (even when the type
  argument is inferred from a call): class, record, constructor, a class it
  descends from, an interface it implements.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/where.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/where.expected
}
program where;
uses sysutils;

type
  IComparable = interface(IUnknown)
    function CompareTo(const Other: IComparable): longint;
    function Name: string;
  end;

  TNum = class(TInterfacedObject, IComparable)
    Value: longint;
    constructor Create(AValue: longint);
    function CompareTo(const Other: IComparable): longint;
    function Name: string;
  end;

  TCounter = class
    N: longint;
    constructor Create;
  end;

  TPoint = record
    X, Y: longint;
  end;

  generic TBag<T> where T: class = class
    Items: array of T;
    procedure Add(Item: T);
    function Count: longint;
  end;

  generic TPair<T> where T: record = record
    First, Second: T;
  end;

  generic TFactory<T> where T: class, constructor = class
    function Make: T;
  end;

constructor TNum.Create(AValue: longint);
begin
  Value := AValue;
end;

function TNum.CompareTo(const Other: IComparable): longint;
begin
  Result := Value - (Other as TNum).Value;
end;

function TNum.Name: string;
begin
  Result := 'num' + IntToStr(Value);
end;

constructor TCounter.Create;
begin
  N := 7;
end;

procedure TBag.Add(Item: T);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
end;

function TBag.Count: longint;
begin
  Result := Length(Items);
end;

function TFactory.Make: T;
begin
  Result := T.Create;
end;

generic function MinVal<T>(const A, B: T): T; where T: IComparable;
begin
  if A.CompareTo(B) <= 0 then
    Result := A
  else
    Result := B;
end;

generic function Fresh<T>: T; where T: class; where T: constructor;
begin
  Result := T.Create;
end;

var
  Bag: specialize TBag<TNum>;
  P: specialize TPair<TPoint>;
  F: specialize TFactory<TCounter>;
  A, B, M: IComparable;
  C: TCounter;
begin
  Bag := specialize TBag<TNum>.Create;
  Bag.Add(TNum.Create(1));
  Bag.Add(TNum.Create(2));
  writeln('bag ', Bag.Count);
  P.First.X := 3;
  P.Second.Y := 4;
  writeln('pair ', P.First.X + P.Second.Y);
  F := specialize TFactory<TCounter>.Create;
  writeln('factory ', F.Make.N);
  A := TNum.Create(5);
  B := TNum.Create(3);
  M := specialize MinVal<IComparable>(A, B);
  writeln('min ', M.Name);
  M := MinVal(B, A);
  writeln('min ', M.Name);
  C := specialize Fresh<TCounter>;
  writeln('fresh ', C.N);
end.
