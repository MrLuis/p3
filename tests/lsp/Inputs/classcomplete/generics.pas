program generics;
{$modeswitch advancedrecords}
type
  IShown = interface
    function Shown: string;
  end;
  TDuo = class
    generic function Two<V>(A: V; N: integer = 2): V;
    generic procedure Both<V: IShown; W: record>(const A: V; var B: W);
    generic class function Make<V>(A: V): V;
  end;
  TRec = record
    X: integer;
    procedure Clear;
  end;

procedure TRec.Clear;
begin
  X := 0;
end;

generic function TRec.Pick<T: class>(A, B: T): T;
begin
  if X = 0 then Result := A else Result := B;
end;

begin
end.
