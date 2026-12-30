(* nethttp2 on netloop: requests as callbacks, plain and over TLS, with
   nethttp2's own client. Many requests at once, bodies echoed in pieces as
   they come, trailers both ways, a long answer written piece by piece as the
   client reads it (what waits stays small, and others are answered
   meanwhile), requests cancelled by either end, answered before their end,
   answered from a timer, a lost connection, and a shutdown. In the end every
   request was opened, closed and freed once.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nethttp2-loop.expected
*)
{$H+}
program nethttp2_loop;
uses sysutils, threading, netasync, netloop, nettls, nethttp2;

const
  Pieces = 200;
  PieceSize = 20000;

type
  TCount = specialize TAtomic<Integer>;

  TRequest = class
    Path: string;
    Sent: Integer;                  { /long: the pieces written }
    destructor Destroy; override;
  end;

var
  Opened, Closed, Freed, ByPeer, MostQueued: TCount;
  Later: THttp2LoopStream;          { to be answered by the timer (one loop) }
  CliCfg: TTlsClientConfig;

destructor TRequest.Destroy;
begin
  Freed.Increment;
  inherited Destroy;
end;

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

{ ---- the server ---- }

procedure OnHeaders(S: THttp2LoopStream);
var
  r: TRequest;
begin
  Opened.Increment;
  r := TRequest.Create;
  r.Path := S.Header(':path');
  S.Obj := r;
  case r.Path of
    '/echo': S.SendHeaders(200, [H('x-method', S.Header(':method'))]);
    '/refuse': S.Cancel(H2RefusedStream);
    '/early':
      begin
        S.SendHeaders(413, []);
        S.Write('too much', true);
      end;
  end;
end;

procedure OnData(S: THttp2LoopStream; const Data: string);
begin
  if TRequest(S.Obj).Path = '/echo' then
    S.Write(Data);
end;

procedure OnEnd(S: THttp2LoopStream);
begin
  case TRequest(S.Obj).Path of
    '/echo':
      if Length(S.Trailers) > 0 then
        S.SendTrailers([H('x-back', Http2Value(S.Trailers, 'x-sum'))])
      else
        S.Write('', true);
    '/long':
      begin
        S.SendHeaders(200, []);
        S.Write('');                { (OnSent goes on) }
      end;
    '/none': S.SendHeaders(204, [], true);
    '/later': Later := S;
    '/hang': ;
  else
    S.SendHeaders(404, []);
    S.Write('no ' + TRequest(S.Obj).Path, true);
  end;
end;

procedure OnSent(S: THttp2LoopStream);
var
  r: TRequest;
begin
  r := TRequest(S.Obj);
  if (r.Path <> '/long') or (r.Sent = Pieces) then
    exit;
  r.Sent := r.Sent + 1;
  S.Write(Fill(PieceSize, Chr(Ord('a') + r.Sent mod 26)), r.Sent = Pieces);
  if S.Queued > MostQueued.Load then
    MostQueued.Store(S.Queued);
end;

procedure OnClose(S: THttp2LoopStream);
begin
  Closed.Increment;
  if S.Failed and S.ByPeer then
    ByPeer.Increment;
  if S = Later then
    Later := nil;
  S.Obj.Free;
end;

procedure Tick(L: TNetLoop);
var
  s: THttp2LoopStream;
begin
  s := Later;
  if s = nil then
    exit;
  Later := nil;
  s.SendHeaders(200, []);
  s.Write('from a timer', true);
end;

{ ---- the client ---- }

function Connect(Port: Integer; Tls: Boolean): async THttp2Client;
begin
  if Tls then
    Result := await Http2ConnectTls('127.0.0.1', Port, CliCfg)
  else
    Result := await Http2Connect('127.0.0.1', Port);
end;

procedure Await_(C: TCount; N: Integer);
var
  i: Integer;
begin
  for i := 1 to 2000 do
    if C.Load < N then
      Sleep(5);
end;

function One(C: THttp2Client; I: Integer; Good: TCount): async;
var
  body: string;
  a: THttp2Answer;
begin
  body := Fill(I * 1500, Chr(Ord('a') + I mod 26));
  a := C.Request('POST', '/echo', [], body);
  if (a.Status = 200) and (a.Body = body) and (Http2Value(a.Headers, 'x-method') = 'POST') then
    Good.Increment;
end;

function Session(Port: Integer; Tls: Boolean): async;
var
  c: THttp2Client;
  s, t: THttp2Stream;
  good: TCount;
  part: string;
  i, n: Integer;
begin
  c := await Connect(Port, Tls);
  good := TCount.Create(0);
  scope
    for i := 0 to 99 do
      spawn One(c, i, good);
  end;
  Writeln('  100 at once: ', good.Load, ' right');
  good.Free;

  s := c.Open('POST', '/echo', [], false);
  s.Write('one ');
  Write('  in pieces: ', s.Read);
  s.Write('two ');
  Write(s.Read);
  s.SendTrailers([H('x-sum', '7')]);
  Writeln('end "', s.Read, '", trailers ', Http2Value(s.Trailers, 'x-back'));
  s.Free;

  { the client does not read: what the server has written is what fits in the
    windows, one piece at a time }
  MostQueued.Store(0);
  s := c.Open('GET', '/long', [], true);
  Writeln('  a long answer: ', s.Status);
  Writeln('  another meanwhile: ', c.Request('GET', '/none', []).Status);
  n := 0;
  part := s.Read;
  while part <> '' do
  begin
    n := n + Length(part);
    part := s.Read;
  end;
  Writeln('  all of it: ', n, ', at most a piece waited: ', MostQueued.Load <= PieceSize);
  s.Free;

  Writeln('  unknown: ', c.Request('GET', '/x', []).Body);
  Writeln('  later: ', c.Request('GET', '/later', []).Body);

  ByPeer.Store(0);
  s := c.Open('GET', '/hang', [], true);
  t := c.Open('GET', '/long', [], true);
  t.Status;
  s.Cancel;
  t.Cancel;
  s.Free;
  t.Free;
  Await_(ByPeer, 2);
  Writeln('  cancelled: ', ByPeer.Load);

  s := c.Open('POST', '/refuse', [], false);
  try
    n := s.Status;
    Writeln('  refused: ', n);
  except
    on E: EHttp2StreamError do Writeln('  refused: ', Http2ErrorName(E.ErrorCode));
  end;
  s.Free;

  { the answer, and then the request's end is not waited for }
  s := c.Open('POST', '/early', [], false);
  Writeln('  before the end of the request: ', s.Status, ' ', s.ReadAll);
  s.Free;

  { a connection that breaks with requests under way }
  s := c.Open('GET', '/hang', [], true);
  Await_(Opened, Closed.Load + 1);
  c.Request('GET', '/none', []);
  NetShutdownWrite(c.Connection.Socket);
  try
    n := s.Status;
    Writeln('  the connection broke: ', n);
  except
    on E: EHttp2StreamError do Writeln('  the connection broke');
  end;
  s.Free;
  c.Free;
  Await_(Closed, Opened.Load);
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
  ev: THttp2LoopEvents;
  plain, secure: TNetLoopServer;
  srvCfg: TTlsServerConfig;
  certPem, keyPem: string;
begin
  Opened := TCount.Create(0);
  Closed := TCount.Create(0);
  Freed := TCount.Create(0);
  ByPeer := TCount.Create(0);
  MostQueued := TCount.Create(0);
  TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], certPem, keyPem);
  srvCfg := TTlsServerConfig.Create;
  srvCfg.LoadPem(certPem, keyPem);
  srvCfg.AlpnProtocols := ['h2'];
  CliCfg := TTlsClientConfig.Create;
  CliCfg.InsecureSkipVerify := true;
  CliCfg.AlpnProtocols := ['h2'];

  ev.OnHeaders := @OnHeaders;
  ev.OnData := @OnData;
  ev.OnEnd := @OnEnd;
  ev.OnSent := @OnSent;
  ev.OnClose := @OnClose;
  Writeln('plain');
  plain := TNetLoopServer.Create(1);
  Http2ServeLoop(plain, ev);
  Serve(plain, false);
  Writeln('TLS');
  secure := TNetLoopServer.Create(1);
  Http2ServeTlsLoop(secure, srvCfg, ev);
  Serve(secure, true);
  Writeln('requests: ', Opened.Load, ', not closed ', Opened.Load - Closed.Load,
          ', not freed ', Opened.Load - Freed.Load);
end.
