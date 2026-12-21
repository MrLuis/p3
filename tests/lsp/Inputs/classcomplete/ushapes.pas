unit ushapes;

interface

type
  generic TBox<T> = class
    V: T;
    procedure Put(X: T);
    function Get: T;
  end;

implementation

function TBox.Get: T;
begin
  Result := V;
end;

end.
