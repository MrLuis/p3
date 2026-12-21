program edited;

procedure Show(n: longint; const t: string); forward;

procedure Main;
begin
  Show(1, 'a');
end;

procedure Show(const t: string; n: longint; w: char = '-');
begin
  writeln(t, n, w);
end;

begin
  Main;
  Show(2, 'b');
end.
