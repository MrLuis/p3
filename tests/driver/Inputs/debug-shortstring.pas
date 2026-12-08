program debugshortstring;
type
  TName = string[10];
var
  s: string;
  n: TName;

procedure show(const data: string; var name: TName);
var
  local: string;
begin
  local := data + name;
  writeln(local);
end;

begin
  s := 'x';
  n := 'y';
  show(s, n);
end.
