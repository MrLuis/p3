program sizeof_errors;
type
  TRec = record a, b: longint; end;
static assert(SizeOf(TRec) = 4, 'TRec grew');

{ an open array's size is the caller's: not a constant }
procedure P(var A: array of byte);
static assert(SizeOf(A) = 1);
begin
end;

generic procedure Small<T>;
static assert(SizeOf(T) <= 4, 'T is too big');
begin
end;

begin
  specialize Small<TRec>();
end.
