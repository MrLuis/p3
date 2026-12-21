unit shapes;

interface

type
  TCounter = class
  private
    FTotal: longint;
  public
    count: longint;
    name: string;
    procedure Bump;
    function Twice: longint;
  end;

implementation

procedure TCounter.Bump;
begin
  count := count + 1;
  FTotal := FTotal + count;
end;

function TCounter.Twice: longint;
begin
  Twice := count * 2;
end;

end.
