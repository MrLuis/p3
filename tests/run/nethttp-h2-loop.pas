(* nethttp's loop engine (HttpServeLoop, HttpsServeLoop) over HTTP/2, with the
   same router and on the same port as HTTP/1.1: the same requests give the
   same answers. Then deferred answers, completed in another order than the
   requests came, and one whose request was cancelled first; a body over the
   limit, refused before its end; what is not valid; an upgrade that is not
   one; C.Close; and the HTTP/2 preface after a request of HTTP/1.1, which
   is only another bad request.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nethttp-h2-loop.expected
*)
{$H+}
program nethttp_h2_loop;
uses sysutils, threading, netasync, netloop, nettls, netrouter, nethttp, nethttp2, netws;

type
  TCount = specialize TAtomic<Integer>;

  { a context's own data: counted, to see that each context is freed }
  TMark = class
    constructor Create;
    destructor Destroy; override;
  end;

var
  Marks, Answers, Waiting: TCount;
  Held: array of THttpContext;       { deferred (one loop) }
  CliCfg: TTlsClientConfig;
  NoEvents: TWsEvents;

constructor TMark.Create;
begin
  Marks.Increment;
end;

destructor TMark.Destroy;
begin
  Marks.Decrement;
  inherited Destroy;
end;

function H(const Name, Value: string): THttp2Header;
begin
  Result := Http2Header(Name, Value);
end;

function BytesToText(const B: TBytes): string;
var
  i: Integer;
begin
  SetLength(Result, Length(B));
  for i := 1 to Length(Result) do
    Result[i] := Chr(B[i - 1]);
end;

function Fill(N: Integer; C: AnsiChar): string;
begin
  SetLength(Result, N);
  if N > 0 then
    FillChar(Result[1], N, C);
end;

{ answers what was deferred, the last first, once there are three }
procedure Tick(L: TNetLoop);
var
  i: Integer;
  now: array of THttpContext;
begin
  if Length(Held) < 3 then
    exit;
  now := Held;
  Held := nil;
  for i := High(now) downto 0 do
    now[i].Complete;
  Waiting.Store(0);
end;

function MakeRouter: THttpRouter;
begin
  Result := THttpRouter.Create;
  Result.Get('/hello/{name}', procedure(C: THttpContext; R: TRouteContext) =>
    C.Text(200, C.Method + ' ' + R.URLParam('name') + ' ' + C.QueryParam('q') + ' ' +
           C.Header('X-Thing')));
  Result.Head('/hello/{name}', procedure(C: THttpContext; R: TRouteContext) => C.Text(200, 'head'));
  Result.Post('/size', procedure(C: THttpContext; R: TRouteContext) =>
    C.Json(201, '{"size": ' + IntToStr(Length(C.Body)) + '}'));
  Result.Get('/big', procedure(C: THttpContext; R: TRouteContext) => C.Text(200, Fill(450000, 'b')));
  Result.Get('/empty', procedure(C: THttpContext; R: TRouteContext) => C.Status := 204);
  Result.Get('/version', procedure(C: THttpContext; R: TRouteContext) =>
    C.Text(200, C.Version + ' TLS ' + (if C.IsTls then 'yes' else 'no') + ' ' + C.TlsAlpn));
  Result.Get('/defer/{n}', procedure(C: THttpContext; R: TRouteContext) =>
    begin
      C.Data := TMark.Create;
      C.Text(200, 'deferred ' + R.URLParam('n'));
      C.Defer;
      SetLength(Held, Length(Held) + 1);
      Held[High(Held)] := C;
      Waiting.Increment;
    end);
  Result.Get('/at-once', procedure(C: THttpContext; R: TRouteContext) =>
    begin
      C.Data := TMark.Create;
      C.Defer;
      C.Text(200, 'completed at once');
      C.Complete;
    end);
  Result.Get('/ws', procedure(C: THttpContext; R: TRouteContext) =>
    WsAcceptLoop(C, NoEvents));
  Result.Get('/close', procedure(C: THttpContext; R: TRouteContext) =>
    begin
      C.Text(200, 'closing');
      C.Close;
    end);
end;

{ ---- the clients ---- }

procedure Until_(C: TCount; N: Integer);
var
  i: Integer;
begin
  for i := 1 to 1000 do
    if C.Load <> N then
      Sleep(5);
end;

function Deferred(C: THttp2Client; N: Integer; Good: TCount): async;
begin
  if C.Request('GET', '/defer/' + IntToStr(N), []).Body = 'deferred ' + IntToStr(N) then
    Good.Increment;
end;

{ the answers to First and then Second on one connection, to its end }
function OnOne(Port: Integer; const First, Second: string): async string;
var
  s: TSocket;
  part: TBytes;
begin
  s := await NetConnect('127.0.0.1', Port);
  NetSendPtrDirect(s, PAnsiChar(First), Length(First));
  Result := '';
  part := NetReadSomeDirect(s, 65536);
  NetSendPtrDirect(s, PAnsiChar(Second), Length(Second));
  while Length(part) > 0 do
  begin
    Result := Result + BytesToText(part);
    part := NetReadSomeDirect(s, 65536);
  end;
  NetClose(s);
end;

function Session(Port: Integer; Tls: Boolean): async;
var
  c: THttp2Client;
  s: THttp2Stream;
  url, raw: string;
  o: THttpClientOptions;
  good: TCount;
  i: Integer;

  procedure Both(const What, Method, Path: string; const Body: string = '');
  var
    a: THttpClientResponse;
    b: THttp2Answer;
  begin
    o := HttpDefaultClientOptions;
    o.TlsConfig := CliCfg;
    o.AddHeader('X-Thing', 'thing');
    a := Wait(HttpRequest(Method, url + Path, Body, o));
    b := c.Request(Method, Path, [H('x-thing', 'thing')], Body);
    if (a.Status <> b.Status) or (a.Body <> b.Body) or
       (a.Header('content-type') <> Http2Value(b.Headers, 'content-type')) or
       (a.Header('content-length') <> Http2Value(b.Headers, 'content-length')) then
      Writeln('  ', What, ': DIFFERENT ', a.Status, ' "', Copy(a.Body, 1, 100), '" ', b.Status,
              ' "', Copy(b.Body, 1, 100), '"')
    else if Length(b.Body) < 100 then
      Writeln('  ', What, ': ', b.Status, ' "', TrimRight(b.Body), '"')
    else
      Writeln('  ', What, ': ', b.Status, ' ', Length(b.Body), ' bytes');
  end;

begin
  CliCfg.AlpnProtocols := ['h2'];
  if Tls then
    c := await Http2ConnectTls('127.0.0.1', Port, CliCfg)
  else
    c := await Http2Connect('127.0.0.1', Port);
  CliCfg.AlpnProtocols := [];
  if Tls then
    url := 'https://127.0.0.1:' + IntToStr(Port)
  else
    url := 'http://127.0.0.1:' + IntToStr(Port);
  Both('a path and a query', 'GET', '/hello/there?q=a%20b');
  Both('a body', 'POST', '/size', Fill(400000, 'x'));
  Both('a big answer', 'GET', '/big');
  Both('HEAD', 'HEAD', '/hello/x');
  Both('no content', 'GET', '/empty');
  Both('not found', 'GET', '/nothing');
  Both('not allowed', 'POST', '/big', 'x');
  Both('not a WebSocket handshake', 'GET', '/ws');
  Both('deferred and completed at once', 'GET', '/at-once');
  Writeln('  over HTTP/2: ', c.Request('GET', '/version', []).Body);

  good := TCount.Create(0);
  scope
    for i := 1 to 3 do
      spawn Deferred(c, i, good);
  end;
  Writeln('  deferred: ', good.Load, ' right');
  Until_(Waiting, 0);
  { one is cancelled before it is completed }
  s := c.Open('GET', '/defer/9', []);
  Until_(Waiting, 1);
  s.Cancel;
  s.Free;
  c.Request('GET', '/empty', []);
  good.Store(0);
  scope
    for i := 1 to 2 do
      spawn Deferred(c, i, good);
  end;
  Until_(Marks, 0);
  Writeln('  beside one that was cancelled: ', good.Load, ', contexts left ', Marks.Load);
  good.Free;

  Writeln('  a space in the target: ', c.Request('GET', '/a b', []).Status);
  s := c.Open('POST', '/size', [], false);
  try
    s.Write(Fill(600000, 'x'));       { (its end is not sent) }
  except
    on E: EHttp2StreamError do ;      { (it was answered before) }
  end;
  s.Free;
  Writeln('  a body over the limit: ', c.Request('POST', '/size', [], Fill(600000, 'x')).Status);
  Writeln('  then: ', c.Request('GET', '/close', []).Body);
  for i := 1 to 1000 do
    if c.Usable then
      Sleep(5);
  Writeln('  usable: ', c.Usable);
  c.Free;
  if Tls then
    exit;
  raw := await OnOne(Port, 'GET /version HTTP/1.1'#13#10'Host: x'#13#10#13#10, Http2Preface);
  Writeln('  the preface later: ', Copy(raw, 1, 15), ', then ',
          Copy(raw, Pos('HTTP/1.1 TLS no', raw) + 16, 12));
end;

function Clients(Srv: TNetLoopServer; Tls: Boolean): async;
begin
  try
    await Session(Srv.BoundPort, Tls);
  finally
    Srv.Stop;
  end;
end;

{ (the loop is this thread's: in a task it would hold up the pool's others) }
procedure Serve(Srv: TNetLoopServer; Tls: Boolean);
var
  c: async;
begin
  Srv.Listen('127.0.0.1', 0);
  Srv.OnLoopStart := procedure(L: TNetLoop) => L.Every(20, @Tick);
  c := Pool.Run(Clients(Srv, Tls));
  Srv.Run;
  Wait(c);
  Srv.Free;
end;

var
  srv: TNetLoopServer;
  r: THttpRouter;
  srvCfg: TTlsServerConfig;
  certPem, keyPem: string;
begin
  HttpLimits.MaxBodyBytes := 500000;
  Marks := TCount.Create(0);
  Answers := TCount.Create(0);
  Waiting := TCount.Create(0);
  TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], certPem, keyPem);
  srvCfg := TTlsServerConfig.Create;
  srvCfg.LoadPem(certPem, keyPem);
  srvCfg.AlpnProtocols := ['h2', 'http/1.1'];
  CliCfg := TTlsClientConfig.Create;
  CliCfg.InsecureSkipVerify := true;
  r := MakeRouter;
  Writeln('plain');
  srv := TNetLoopServer.Create(1);
  HttpServeLoop(srv, RouterHandler(r), procedure(C: THttpContext) => Answers.Increment);
  Serve(srv, false);
  Writeln('  answers counted: ', Answers.Load);
  Writeln('TLS');
  srv := TNetLoopServer.Create(1);
  HttpsServeLoop(srv, srvCfg, RouterHandler(r));
  Serve(srv, true);
end.
