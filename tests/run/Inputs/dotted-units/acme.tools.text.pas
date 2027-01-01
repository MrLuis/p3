unit Acme.Tools.Text;
interface
function Quote(const S: string): string;
function Back: string;
implementation
uses Acme.Tools; { which uses this unit in its implementation }
function Quote(const S: string): string;
begin
  Quote := '<' + S + '>';
end;
function Back: string;
begin
  Back := Quote(acme.tools.Name);
end;
end.
