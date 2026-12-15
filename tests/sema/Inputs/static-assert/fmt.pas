program fmt;
{ where `p3 fmt` puts a static assert }

type
  TRec = record
    a: longint;
    static assert(SizeOf(TRec) = 4);
  end;
  TVar = record
    case boolean of
      true: (i: longint);
      false: (c: array[0..3] of char);
    static assert(SizeOf(TVar) = 4);
  end;
  TCls = class
    x: longint;
    static assert(true);
    class procedure P; static;
    static assert(true);
  private
    static assert(true)
  end;

class procedure TCls.P;
static assert(true);
begin
end;

procedure First;
static assert(true);
begin
  static assert(true);
  if true then
    static assert(true);
end;

generic function G<T>: longint;
static assert(SizeOf(T) > 0);
begin
  Result := 0;
end;

begin
end.
