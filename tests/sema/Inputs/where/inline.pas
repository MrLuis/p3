program inline_errors;
type
  TBase = class
  end;
  TKid = class(TBase)
  end;
  TOther = class
  end;
  TRec = record
    X: longint;
  end;

  generic TBox<T: class> = class
    Item: T;
  end;
  generic TPair<A, B: record> = record
    First: A;
    Second: B;
  end;
  generic TMap<K; V: TBase> = class
    Key: K;
    Value: V;
  end;
  generic TBoth<T: class> where T: constructor = class
    Item: T;
  end;

generic function Pick<T: TBase>(const A: T): T;
begin
  Result := A;
end;

var
  B1: specialize TBox<TOther>;
  B2: specialize TBox<longint>;
  P1: specialize TPair<TRec, TRec>;
  P2: specialize TPair<TOther, TRec>;
  P3: specialize TPair<TRec, longint>;
  M1: specialize TMap<longint, TKid>;
  M2: specialize TMap<longint, TOther>;
  C1: specialize TBoth<longint>;
  O: TOther;
begin
  O := specialize Pick<TOther>(TOther.Create);
end.
