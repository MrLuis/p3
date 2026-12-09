program errors;
type
  IShape = interface(IUnknown)
    function Area: double;
  end;
  TBase = class
  end;
  TSquare = class(TInterfacedObject, IShape)
    function Area: double;
  end;
  TKid = class(TBase)
  end;
  TOther = class
  end;
  TNoDefault = class
    constructor Create(N: longint);
  end;
  TRec = record
    X: longint;
  end;

  generic TBox<T> where T: class = class
    Item: T;
  end;
  generic TRecBox<T> where T: record = record
    Item: T;
  end;
  generic TMaker<T> where T: class, constructor = class
    function Make: T;
  end;
  generic TDerived<T> where T: TBase = class
    Item: T;
  end;

function TSquare.Area: double;
begin
  Result := 1.0;
end;

constructor TNoDefault.Create(N: longint);
begin
end;

function TMaker.Make: T;
begin
  Result := T.Create;
end;

generic function Pick<T>(const A: T): T; where T: IShape;
begin
  Result := A;
end;

generic function Fresh<T>: T; where T: class; where T: constructor;
begin
  Result := T.Create;
end;

var
  B1: specialize TBox<TOther>;
  B2: specialize TBox<longint>;
  R1: specialize TRecBox<TRec>;
  R2: specialize TRecBox<TOther>;
  D1: specialize TDerived<TKid>;
  D2: specialize TDerived<TOther>;
  M1: specialize TMaker<TOther>;
  M2: specialize TMaker<TNoDefault>;
  M3: specialize TMaker<longint>;
  S: IShape;
  O: TOther;
begin
  S := specialize Pick<IShape>(TSquare.Create);
  S := specialize Pick<TOther>(TOther.Create);
  O := specialize Fresh<TOther>;
  O := specialize Fresh<longint>;
  S := Pick(TOther.Create);
end.
