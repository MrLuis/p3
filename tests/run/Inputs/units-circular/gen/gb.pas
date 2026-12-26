unit gb;
interface
uses ga;
type
  TIntBox = specialize TBox<integer>;
function UseBox: integer;
implementation
function UseBox: integer;
var
  B: TIntBox;
  C: specialize TBox<char>;
begin
  B := TIntBox.Create;
  B.V := 100;
  Result := B.Get + specialize Twice<integer>(200);
  B.Free;
  C := specialize TBox<char>.Create;
  C.V := 'c';
  writeln(C.Get);
  C.Free;
end;
end.
