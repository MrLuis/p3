program p;
{$modeswitch advancedrecords}
type
  TC = class
    function Get(I: longint): longint;
    property V[]: longint read Get;
  end;
  TR = record
    X: longint;
    class operator +(): TR;
  end;
procedure F(X: longint); forward;
procedure F();
begin
end;
function TC.Get(I: longint): longint;
begin
  Result := I;
end;
class operator TR.+(): TR;
begin
  Result.X := 1;
end;
begin
end.
