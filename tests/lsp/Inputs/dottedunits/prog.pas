program prog;

uses math, Acme.Tools, Acme.Net.Http;

begin
  Acme.Tools.Count := 1;
  Acme.Net.Http.Fetch;
end.
