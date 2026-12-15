{ [NoInline] on a generic routine, a method of a generic class and a generic
  method: each specialization is kept out of its callers. }
program noinlinegeneric;

type
  generic TBox<T> = class
    V: T;
    [NoInline]
    procedure Put(const X: T);
    procedure Plain(const X: T);
    procedure Later(const X: T);
  end;

[NoInline]
generic function Twice<T>(X: T): T;
begin
  Result := X + X;
end;

generic function Once<T>(X: T): T;
begin
  Result := X;
end;

procedure TBox.Put(const X: T);
begin
  V := X;
end;

procedure TBox.Plain(const X: T);
begin
  V := X;
end;

{ the attribute on the implementation, outside the class }
[NoInline]
procedure TBox.Later(const X: T);
begin
  V := X;
end;

var
  B: specialize TBox<Integer>;
begin
  B := specialize TBox<Integer>.Create;
  B.Put(1);
  B.Plain(2);
  B.Later(5);
  writeln(specialize Twice<Integer>(3) + specialize Once<Integer>(4) + B.V);
end.
