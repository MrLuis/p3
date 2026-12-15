program positions_errors;
type
  TPlain = record
    a: longint;
    static assert(SizeOf(TPlain) = 8, 'plain');
  end;
  TCls = class
    static assert(1 = 2, 'class');
  end;
  generic TBox<T> = class
    v: T;
    static assert(SizeOf(T) <= 4, 'box of a big T');
  end;
  TBad = record
    static assert(Later = 1);
  end;
const Later = 1;
generic procedure G<T>;
begin
  static assert(SizeOf(T) <= 4, 'G of a big T');
end;
var
  b: specialize TBox<int64>;
begin
  static assert(false, 'main');
  static assert(b <> nil);
  specialize G<int64>();
end.
