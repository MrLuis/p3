unit ga;
{ GB specializes these generics before this implementation is checked. }
interface
type
  generic TBox<T> = class
    V: T;
    function Get: T;
  end;
function Base: integer;
generic function Twice<T>(const V: T): T;
implementation
uses gb;
var
  Hidden: integer = 5;
function Bump(N: integer): integer;
begin
  Result := N + Hidden;
end;
function TBox.Get: T;
begin
  Hidden := Bump(1);
  Result := V;
end;
generic function Twice<T>(const V: T): T;
begin
  Hidden := Bump(10);
  Result := V + V;
end;
function Base: integer;
begin
  Result := UseBox + Hidden;
end;
end.
