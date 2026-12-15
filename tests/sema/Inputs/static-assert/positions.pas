program positions;
{ a true static assert, in every place one can stand }
{$modeswitch advancedrecords}
type
  TPlain = record
    a, b: longint;
    static assert(SizeOf(TPlain) = 8, 'plain');
  end;
  TNoSemi = record
    a: longint
    ; static assert(SizeOf(TNoSemi) = 4)
  end;
  TVar = record
    case boolean of
      true: (i: longint);
      false: (c: array[0..3] of char);
    static assert(SizeOf(TVar) = 4);
  end;
  TAdv = record
    d: array[1..3] of byte;
    static assert(SizeOf(TAdv) = 3);
    procedure Go;
    static assert(SizeOf(TAdv) = 3, 'after a method');
  public
    static assert(true);
  end;
  TCls = class
  const
    K = 5;
    static assert(K = 5);
    x: longint;
    static assert(SizeOf(TCls) = SizeOf(pointer), 'a reference');
    class procedure P; static;
    static assert(K > 4);
    procedure Q;
    static assert(K > 3);
    property X2: longint read x;
    static assert(K > 2)
  end;
  generic TBox<T> = class
    v: T;
    static assert(SizeOf(T) <= 4, 'box of a big T');
  end;
  generic TPair<T> = record
    a, b: T;
    static assert(SizeOf(T) <= 4, 'pair of a big T');
  end;

procedure TAdv.Go;
begin
  static assert(SizeOf(TAdv) = 3)
end;
class procedure TCls.P;
begin
end;
procedure TCls.Q;
begin
  static assert(K = 5);
end;

generic procedure G<T>;
begin
  static assert(SizeOf(T) <= 4, 'G of a big T');
end;

procedure First;
static assert(true);
begin
end;

procedure Local;
type
  TL = record a: byte; static assert(SizeOf(TL) = 1); end;
var
  v: record z: word; static assert(true); end;
  i: longint;
begin
  const Inner = 4;
  writeln(Inner);
  for i := 1 to 2 do
    static assert(SizeOf(i) = 4);
  if i > 0 then static assert(true) else static assert(true, 'x');
  case i of
    1: static assert(true);
  end;
  repeat static assert(true) until true;
  v.z := 1;
  writeln(v.z);
end;

var
  b: specialize TBox<longint>;
  q: specialize TPair<byte>;
begin
  static assert(1 = 1);
  specialize G<byte>();
  Local;
  b := nil;
  q.a := 1;
  writeln(q.a, b = nil)
end.
