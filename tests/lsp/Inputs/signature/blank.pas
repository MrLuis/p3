program blank;

procedure Tick(n: longint); forward;

procedure Tick(n, step: longint);
begin
  if n > 0 then
    Tick(n - step, step);
end;

begin
  Tick(3);
end.
