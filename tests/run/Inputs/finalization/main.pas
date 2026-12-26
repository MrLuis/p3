program main;
uses fc, fa;
var
  P: ^integer;
begin
  writeln('main ', ParamStr(1));
  if ParamStr(1) = 'halt' then
    halt(3);
  if ParamStr(1) = 'raise' then
    raise Exception.Create('oops');
  if ParamStr(1) = 'error' then
    writeln(P^);
  if ParamStr(1) = 'both' then
  begin
    FailAtEnd := true;
    try
      halt(4);
    except
      writeln('a finalization part does not raise into the program');
    end;
  end;
end.
