(* HTTPS (HttpGet, HttpPost, HttpRequest, HttpsServeAsync, HttpsServeLoop)
   and WebSocket over TLS 1.3 (wss:// via WsConnect, WsAccept, WsAcceptLoop):
   routing, headers, 80 KB multi-record POST/response bodies, 302 redirects,
   chunked Transfer-Encoding responses, untrusted-CA rejection, wss:// text
   and 100 KB binary messages + subprotocols + clean 1000 close, and 20
   concurrent HTTPS + WSS clients on both engines.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nethttps-serve.expected
*)
{$H+}
program nethttps_serve;
uses sysutils, threading, netasync, netloop, nettls, netrouter, nethttp, netws;

type
  TCount = specialize TAtomic<Integer>;

var
  WsClosedOk: TCount;

function Pattern(N: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, N);
  for i := 1 to N do
    Result[i] := Chr(33 + ((i * 29) mod 90));
end;

procedure WsAsyncSession(Ws: TWebSocket);
var
  m: TWsMessage;
begin
  while Ws.Receive(m) do
    Ws.Send(m);
  if Ws.CloseCode = WsNormal then
    WsClosedOk.Increment;
end;

function ChunkedHttpsServer(Listener: TSocket; SrvCfg: TTlsServerConfig): async;
var
  s: TSocket;
  tls: TTlsStream;
  req, resp: string;
begin
  s := await NetAccept(Listener);
  NetClose(Listener);
  tls := await TlsAccept(s, SrvCfg, true);
  try
    req := '';
    while Pos(#13#10#13#10, req) = 0 do
    begin
      resp := tls.ReadSome;
      if resp = '' then break;
      req := req + resp;
    end;
    resp := 'HTTP/1.1 200 OK'#13#10 +
            'Content-Type: text/plain'#13#10 +
            'Transfer-Encoding: chunked'#13#10 +
            'Connection: close'#13#10#13#10 +
            '5;ext=1'#13#10'Hello'#13#10 +
            '7'#13#10', TLS13'#13#10 +
            '14'#13#10' chunked client body'#13#10 +
            '0'#13#10'X-Trailer: done'#13#10#13#10;
    tls.WriteAll(resp);
    tls.CloseNotify;
  finally
    tls.Free;
  end;
end;

const
  BIG = 3 * 1024 * 1024 + 777;       { several of the blocks nettls encrypts at a time }

function MakeRouter(ForLoop: Boolean; const LoopEvents: TWsEvents): THttpRouter;
var
  r: THttpRouter;
  ev: TWsEvents;
begin
  ev := LoopEvents;
  r := THttpRouter.Create;
  r.Get('/hello/{name}', procedure(C: THttpContext; R: TRouteContext) => begin
    C.SetHeader('X-Tls', BoolToStr(C.IsTls, true));
    C.Json(200, '{"hello":"' + R.URLParam('name') + '","tls":' +
                LowerCase(BoolToStr(C.IsTls, true)) + '}');
  end);
  r.Post('/echo', procedure(C: THttpContext; R: TRouteContext) => begin
    C.SetHeader('X-Echo-Type', C.Header('Content-Type'));
    C.Text(200, C.Body);
  end);
  r.Get('/big', procedure(C: THttpContext; R: TRouteContext) =>
    C.Text(200, Pattern(BIG)));
  r.Get('/old', procedure(C: THttpContext; R: TRouteContext) =>
    C.Redirect(302, '/hello/redirected'));
  if ForLoop then
    r.Get('/ws', procedure(C: THttpContext; R: TRouteContext) =>
      WsAcceptLoop(C, ev, 'superchat'))
  else
    r.Get('/ws', procedure(C: THttpContext; R: TRouteContext) =>
      WsAccept(C, @WsAsyncSession, 'superchat'));
  Result := r;
end;

function CrowdWorker(Port, Id: Integer; CliCfg: TTlsClientConfig): async Boolean;
var
  base, tag: string;
  res: THttpClientResponse;
  ws: TWebSocket;
  m: TWsMessage;
  ok1, ok2: Boolean;
begin
  tag := 'worker-' + IntToStr(Id);
  base := IntToStr(Port);
  res := await HttpPost('https://127.0.0.1:' + base + '/echo', 'text/plain', tag, CliCfg);
  ok1 := (res.Status = 200) and res.IsTls and (res.Body = tag);

  ws := await WsConnect('wss://127.0.0.1:' + base + '/ws', 'chat, superchat', CliCfg);
  try
    ws.SendText('ws-' + tag);
    ok2 := ws.Receive(m) and (not m.Binary) and (m.Data = ('ws-' + tag));
    ws.Close(WsNormal, 'done');
    while ws.Receive(m) do ;
  finally
    ws.Free;
  end;
  Result := ok1 and ok2;
end;

procedure ExerciseEngine(Port: Integer; const LabelName: string;
                         CliCfg, UntrustedCfg: TTlsClientConfig);
var
  baseUrl, wsUrl, bigBody: string;
  res: THttpClientResponse;
  ws: TWebSocket;
  m: TWsMessage;
  rejected, allCrowd: Boolean;
  tasks: array[0..19] of async Boolean;
  i: Integer;
begin
  baseUrl := 'https://127.0.0.1:' + IntToStr(Port);
  wsUrl := 'wss://127.0.0.1:' + IntToStr(Port) + '/ws';

  { 1. HTTPS GET }
  res := Wait(HttpGet(baseUrl + '/hello/world', CliCfg));
  Writeln(LabelName, ' get: ', res.Status, ' tls=', res.IsTls,
          ' hdr=', res.Header('X-Tls'), ' body=', res.Body);

  { 2. HTTPS POST 80 KB multi-record body }
  bigBody := Pattern(80000);
  res := Wait(HttpPost(baseUrl + '/echo', 'application/octet-stream', bigBody, CliCfg));
  Writeln(LabelName, ' post 80k: ', res.Status,
          ' type=', res.Header('X-Echo-Type'),
          ' match=', res.Body = bigBody);

  res := Wait(HttpGet(baseUrl + '/big', CliCfg));
  Writeln(LabelName, ' get 3 MB: ', res.Status, ' match=', res.Body = Pattern(BIG));

  { 3. HTTPS 302 redirect }
  res := Wait(HttpGet(baseUrl + '/old', CliCfg));
  Writeln(LabelName, ' redirect: ', res.Status, ' body=', res.Body);

  { 4. Untrusted CA rejected }
  rejected := false;
  try
    res := Wait(HttpGet(baseUrl + '/hello/untrusted', UntrustedCfg));
  except
    on ETlsError do
      rejected := true;
  end;
  Writeln(LabelName, ' untrusted rejected: ', rejected);

  { 5. WSS WebSocket (text + 100 KB binary + subprotocol + clean 1000 close) }
  ws := Wait(WsConnect(wsUrl, 'chat, superchat', CliCfg));
  try
    Writeln(LabelName, ' wss subproto: ', ws.Subprotocol);
    ws.SendText('secure-hello');
    Writeln(LabelName, ' wss text: ',
            ws.Receive(m) and (not m.Binary) and (m.Data = 'secure-hello'));
    bigBody := Pattern(100000);
    ws.SendBinary(bigBody);
    Writeln(LabelName, ' wss bin 100k: ',
            ws.Receive(m) and m.Binary and (m.Data = bigBody));
    ws.Ping('p');
    ws.Close(WsNormal, 'bye');
    while ws.Receive(m) do ;
    Writeln(LabelName, ' wss close: ', ws.CloseCode);
  finally
    ws.Free;
  end;

  { 6. 20 concurrent HTTPS + WSS clients }
  for i := 0 to High(tasks) do
    tasks[i] := Pool.Run(CrowdWorker(Port, i, CliCfg));
  allCrowd := true;
  for i := 0 to High(tasks) do
    if not Wait(tasks[i]) then
      allCrowd := false;
  Writeln(LabelName, ' crowd 20 ok: ', allCrowd);
end;

function RunLoopClients(Srv: TNetLoopServer; CliCfg, UntrustedCfg: TTlsClientConfig): async;
begin
  try
    ExerciseEngine(Srv.BoundPort, 'loop', CliCfg, UntrustedCfg);
  finally
    Srv.Stop;
  end;
end;

var
  rootCert, rootKey, srvCert, srvKey: string;
  trustStore, emptyStore: TTlsRootStore;
  srvCfg: TTlsServerConfig;
  cliCfg, untrustedCfg: TTlsClientConfig;
  opt: TNetListenOpts;
  lst, chunkLst: TSocket;
  chunkTask, loopTask: async;
  chunkRes: THttpClientResponse;
  rAsync, rLoop: THttpRouter;
  ev: TWsEvents;
  loopSrv: TNetLoopServer;
begin
  WsClosedOk := TCount.Create(0);

  TlsMakeSelfSignedCert('Test HTTPS Root CA', [], [], rootCert, rootKey, tkEd25519, 3650);
  TlsMakeSignedCert('127.0.0.1', ['localhost'], ['127.0.0.1'], false, -1,
                    rootCert, rootKey, srvCert, srvKey, tkEcP256);

  trustStore := TTlsRootStore.Create;
  trustStore.LoadPem(rootCert);
  emptyStore := TTlsRootStore.Create;

  srvCfg := TTlsServerConfig.Create;
  srvCfg.LoadPem(srvCert, srvKey);
  srvCfg.AlpnProtocols := ['http/1.1'];

  cliCfg := TTlsClientConfig.Create;
  cliCfg.RootStore := trustStore;
  cliCfg.AlpnProtocols := ['http/1.1'];

  untrustedCfg := TTlsClientConfig.Create;
  untrustedCfg.RootStore := emptyStore;

  opt.ReuseAddr := true;
  opt.ReusePort := false;

  { Chunked Transfer-Encoding HTTPS client check }
  chunkLst := NetListenTo('127.0.0.1', 0, 16, opt);
  chunkTask := Pool.Run(ChunkedHttpsServer(chunkLst, srvCfg));
  chunkRes := Wait(HttpGet('https://127.0.0.1:' + IntToStr(NetBoundPort(chunkLst)) + '/chunked', cliCfg));
  Wait(chunkTask);
  Writeln('chunked https: ', chunkRes.Status, ' "', chunkRes.Body, '"');

  { 1. Async engine: HttpsServeAsync + WsAccept }
  rAsync := MakeRouter(false, ev);
  lst := NetListenTo('127.0.0.1', 0, 128, opt);
  detached HttpsServeAsync(lst, srvCfg, RouterHandler(rAsync));
  ExerciseEngine(NetBoundPort(lst), 'async', cliCfg, untrustedCfg);

  { 2. Loop engine: HttpsServeLoop + WsAcceptLoop }
  ev.OnOpen := nil;
  ev.OnMessage := procedure(Ws: TWebSocket; const M: TWsMessage) => Ws.Send(M);
  ev.OnClose := procedure(Ws: TWebSocket; Code: Integer; const Reason: string) => begin
    if Code = WsNormal then
      WsClosedOk.Increment;
  end;
  rLoop := MakeRouter(true, ev);
  loopSrv := TNetLoopServer.Create(2);
  loopSrv.Listen('127.0.0.1', 0);
  HttpsServeLoop(loopSrv, srvCfg, RouterHandler(rLoop));
  loopTask := Pool.Run(RunLoopClients(loopSrv, cliCfg, untrustedCfg));
  loopSrv.Run;
  Wait(loopTask);
  loopSrv.Free;

  Writeln('wss clean 1000 closes: ', WsClosedOk.Load);
end.
