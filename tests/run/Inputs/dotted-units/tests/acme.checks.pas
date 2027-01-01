unit Acme.Checks;
interface
[Test] procedure TestName;
implementation
uses testing, Acme.Tools;
procedure TestName;
begin
  CheckEquals('tools of acme', Acme.Tools.Name);
end;
end.
