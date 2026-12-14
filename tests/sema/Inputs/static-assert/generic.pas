program generic_asserts;
{ a static assert in a generic routine is checked for each specialization }
generic procedure Small<T>;
static assert(Ord(High(T)) < 256, 'T is too big');
begin
end;

generic procedure Never<T>;
static assert(1 = 2, 'does not depend on T');
begin
end;

{ nothing specializes it: not checked }
generic procedure Unused<T>;
static assert(false, 'unused');
begin
end;

begin
  specialize Small<byte>();
  specialize Small<word>();
  specialize Never<byte>();
end.
