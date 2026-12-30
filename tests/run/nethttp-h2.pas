(* nethttp: HTTP/1.1 and HTTP/2 on one port, plain and over TLS, with the same
   router. The same requests over both protocols give the same answers: the
   path and its parameters, the query, headers, Host, cookies (several headers
   in HTTP/2), bodies up to the limit and over it, HEAD, redirects, 204, 404
   and 405, big answers. Then what differs: the version, handlers that wait
   do not hold up the others, an upgrade is refused, C.Close, a handler that
   fails, a target that is not valid, too many headers, a body that does not
   come, and HTTP/2 without TLS turned off.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nethttp-h2.expected
*)
{$H+}
program nethttp_h2;
uses sysutils, threading, netasync, nettls, netrouter, nethttp, nethttp2, netws;

type
  TCount = specialize TAtomic<Integer>;

var
  Answers: TCount;
  CliCfg: TTlsClientConfig;

function H(const Name, Value: string): THttp2Header;
begin
  Result := Http2Header(Name, Value);
end;

function Fill(N: Integer; C: AnsiChar): string;
begin
  SetLength(Result, N);
  if N > 0 then
    FillChar(Result[1], N, C);
end;

procedure Session(Ws: TWebSocket);
begin
  Writeln('a WebSocket session');
end;

function MakeRouter: THttpRouter;
begin
  Result := THttpRouter.Create;
  Result.Get('/hello/{name}', procedure(C: THttpContext; R: TRouteContext) =>
    C.Text(200, C.Method + ' ' + C.Path + ' ' + R.URLParam('name') + ' ' + C.QueryParam('q') +
           ' ' + C.Header('Host') + ' ' + C.Header('X-Thing') + ' ' + C.Header('cookie')));
  Result.Head('/hello/{name}', procedure(C: THttpContext; R: TRouteContext) => C.Text(200, 'head'));
  Result.Post('/size', procedure(C: THttpContext; R: TRouteContext) =>
    C.Json(201, '{"size": ' + IntToStr(Length(C.Body)) + ', "type": "' + C.Header('Content-Type') + '"}'));
  Result.Get('/headers', procedure(C: THttpContext; R: TRouteContext) =>
    begin
      C.SetHeader('X-One', 'first');
      C.SetHeader('X-One', '1');
      C.AddHeader('X-Two', ' 2 ');
      C.AddHeader('X-Two', '3');
      C.Write('a');
      C.Write('b');
    end);
  Result.Get('/big', procedure(C: THttpContext; R: TRouteContext) => C.Text(200, Fill(450000, 'b')));
  Result.Get('/moved', procedure(C: THttpContext; R: TRouteContext) => C.Redirect(302, '/hello/there'));
  Result.Get('/empty', procedure(C: THttpContext; R: TRouteContext) => C.Status := 204);
  Result.Get('/version', procedure(C: THttpContext; R: TRouteContext) =>
    C.Text(200, C.Version + ' TLS ' + (if C.IsTls then 'yes' else 'no') + ' ' + C.TlsAlpn));
  Result.Get('/slow', procedure(C: THttpContext; R: TRouteContext) =>
    begin
      Sleep(300);
      C.Text(200, 'slow');
    end);
  Result.Get('/upgrade', procedure(C: THttpContext; R: TRouteContext) => C.Upgrade(procedure(X: THttpContext) => Writeln('upgraded')));
  Result.Get('/ws', procedure(C: THttpContext; R: TRouteContext) => WsAccept(C, @Session));
  Result.Get('/fail', procedure(C: THttpContext; R: TRouteContext) => raise Exception.Create('no'));
  Result.Get('/close', procedure(C: THttpContext; R: TRouteContext) =>
    begin
      C.Text(200, 'closing');
      C.Close;
    end);
end;

{ ---- the same over both ---- }

procedure Same(const What: string; const A: THttpClientResponse; const B: THttp2Answer);
var
  names: array of string;
  i: Integer;
  bad: string;
begin
  bad := '';
  if A.Status <> B.Status then
    bad := ' status ' + IntToStr(A.Status) + ' ' + IntToStr(B.Status);
  if A.Body <> B.Body then
    bad := bad + ' body "' + Copy(A.Body, 1, 200) + '" "' + Copy(B.Body, 1, 200) + '"';
  names := ['content-type', 'content-length', 'location', 'allow', 'x-one', 'x-two'];
  for i := 0 to High(names) do
    if A.Header(names[i]) <> Http2Value(B.Headers, names[i]) then
      bad := bad + ' ' + names[i] + ' "' + A.Header(names[i]) + '" "' + Http2Value(B.Headers, names[i]) + '"';
  if bad <> '' then
    Writeln('  ', What, ': DIFFERENT', bad)
  else
  begin
    Write('  ', What, ': ', B.Status, ' ', Http2Value(B.Headers, 'content-type'));
    if Length(B.Body) < 100 then
      Writeln(' "', TrimRight(B.Body), '"')
    else
      Writeln(' ', Length(B.Body), ' bytes');
  end;
end;

function Compare(Port: Integer; Tls: Boolean): async;
var
  c: THttp2Client;
  url, auth: string;
  o: THttpClientOptions;

  procedure Both(const What, Method, Path: string; const Body: string = '');
  var
    a: THttpClientResponse;
    b: THttp2Answer;
    h2: THttp2Headers;
  begin
    if Body <> '' then
      h2 := [H('x-thing', 'thing'), H('cookie', 'a=1; b=2'), H('content-type', 'text/x')]
    else
      h2 := [H('x-thing', 'thing'), H('cookie', 'a=1'), H('cookie', 'b=2')];
    o := HttpDefaultClientOptions;
    o.FollowRedirects := false;
    o.TlsConfig := CliCfg;
    o.AddHeader('X-Thing', 'thing');
    o.AddHeader('Cookie', 'a=1; b=2');
    if Body <> '' then
      o.AddHeader('Content-Type', 'text/x');
    a := Wait(HttpRequest(Method, url + Path, Body, o));
    b := c.Request(Method, Path, h2, Body);
    { (the port is not the same each time) }
    a.Body := StringReplace(a.Body, auth, 'HOST', [rfReplaceAll]);
    b.Body := StringReplace(b.Body, auth, 'HOST', [rfReplaceAll]);
    Same(What, a, b);
  end;

begin
  auth := '127.0.0.1:' + IntToStr(Port);
  if Tls then
  begin
    url := 'https://' + auth;
    CliCfg.AlpnProtocols := ['h2'];
    c := await Http2ConnectTls('127.0.0.1', Port, CliCfg);
    CliCfg.AlpnProtocols := [];
  end
  else
  begin
    url := 'http://' + auth;
    c := await Http2Connect('127.0.0.1', Port);
  end;
  Both('path, query, headers', 'GET', '/hello/J%C3%B6rg?q=a%20b&x=1');
  Both('a body', 'POST', '/size', 'some bytes');
  Both('a big body', 'POST', '/size', Fill(400000, 'x'));
  Both('headers', 'GET', '/headers');
  Both('a big answer', 'GET', '/big');
  Both('HEAD', 'HEAD', '/hello/head');
  Both('a redirect', 'GET', '/moved');
  Both('no content', 'GET', '/empty');
  Both('not found', 'GET', '/nothing');
  Both('not allowed', 'POST', '/headers', 'x');
  Both('not a WebSocket handshake', 'GET', '/ws');
  Writeln('  over HTTP/2: ', c.Request('GET', '/version', []).Body);
  c.Free;
end;

{ ---- what is HTTP/2's own ---- }

function SlowOne(C: THttp2Client; Good: TCount): async;
begin
  if C.Request('GET', '/slow', []).Body = 'slow' then
    Good.Increment;
end;

procedure Fails(C: THttp2Client; const What, Path: string);
var
  status: Integer;
begin
  try
    status := C.Request('GET', Path, []).Status;
    Writeln('  ', What, ': ', status);
  except
    on E: EHttp2StreamError do Writeln('  ', What, ': ', Http2ErrorName(E.ErrorCode));
  end;
end;

function Own(Port: Integer): async;
var
  c: THttp2Client;
  s: THttp2Stream;
  many: THttp2Headers;
  good: TCount;
  t: Int64;
  i: Integer;
begin
  c := await Http2Connect('127.0.0.1', Port);
  good := TCount.Create(0);
  t := GetTickCount64;
  scope
    for i := 1 to 50 do
      spawn SlowOne(c, good);
  end;
  { (one after the other they would take 15 seconds) }
  Writeln('  50 slow ones: ', good.Load, ', together ', GetTickCount64 - t < 7000);
  good.Free;
  Fails(c, 'an upgrade', '/upgrade');
  Fails(c, 'a handler that fails', '/fail');
  Fails(c, 'a space in the target', '/a b');
  Fails(c, 'the server itself', '*');
  SetLength(many, 200);
  for i := 0 to 199 do
    many[i] := H('x-' + IntToStr(i), 'v');
  Writeln('  200 headers: ', c.Request('GET', '/headers', many).Status);
  Writeln('  30000 bytes of them: ', c.Request('GET', '/headers', [H('x', Fill(30000, 'h'))]).Status);
  Writeln('  a body over the limit: ', c.Request('POST', '/size', [], Fill(600000, 'x')).Status);
  s := c.Open('POST', '/size', [], false);
  s.Write('half');
  Writeln('  a body that stops: ', s.Status);
  s.Free;
  Writeln('  then: ', c.Request('GET', '/close', []).Body);
  while c.Usable do
    Sleep(5);
  Writeln('  closed: ', not c.Usable);
  c.Free;
  { off }
  HttpLimits.Http2 := false;
  c := await Http2Connect('127.0.0.1', Port);
  try
    c.Request('GET', '/version', []);
    Writeln('  turned off: answered');
  except
    on E: EHttp2Error do Writeln('  turned off: refused');
  end;
  c.Free;
end;

var
  plain, secure: TSocket;
  r: THttpRouter;
  srvCfg: TTlsServerConfig;
  certPem, keyPem: string;
  i: Integer;
begin
  HttpLimits.MaxBodyBytes := 500000;
  HttpLimits.RequestTimeoutMs := 1000;
  Answers := TCount.Create(0);
  TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], certPem, keyPem);
  srvCfg := TTlsServerConfig.Create;
  srvCfg.LoadPem(certPem, keyPem);
  srvCfg.AlpnProtocols := ['h2', 'http/1.1'];
  CliCfg := TTlsClientConfig.Create;
  CliCfg.InsecureSkipVerify := true;
  r := MakeRouter;
  plain := NetListen(0, 128, false);
  secure := NetListen(0, 128, false);
  detached HttpServeAsync(plain, RouterHandler(r), procedure(C: THttpContext) => Answers.Increment);
  detached HttpsServeAsync(secure, srvCfg, RouterHandler(r));
  Writeln('plain');
  Wait(Compare(NetBoundPort(plain), false));
  { (each is counted after it was sent) }
  for i := 1 to 500 do
    if Answers.Load < 23 then
      Sleep(10);
  Writeln('  answers counted: ', Answers.Load);
  Writeln('TLS');
  Wait(Compare(NetBoundPort(secure), true));
  Writeln('HTTP/2');
  Wait(Own(NetBoundPort(plain)));
end.
