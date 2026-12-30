(* nethttp2 over netasync: a server and a client on one connection, plain and
   over TLS (ALPN h2). 100 requests at once from several threads, bodies
   larger than every window both ways, trailers, a slow reader that holds
   back only its own stream, streams cancelled by either side, a deadline, a
   handler that fails, an answer that does not wait for the request,
   Shutdown with a request under way, a connection that breaks, a client that
   outlives the scope it was made in, clients that do not speak HTTP/2, that
   say nothing, that stop answering or that do not read; and
   that all of it gives its memory back.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nethttp2-serve.expected
*)
{$H+}
{$heapstats on}
program nethttp2_serve;
uses sysutils, threading, netasync, nettls, nethttp2;

type
  TCount = specialize TAtomic<Integer>;
  TDone = specialize TCompletion<Integer>;

const
  Big = 3000000;

var
  Cancelled, Written, Handled: TCount;
  Release: TDone;
  SrvCfg: TTlsServerConfig;
  CliCfg: TTlsClientConfig;
  Stalled: string;

function H(const Name, Value: string): THttp2Header;
begin
  Result := Http2Header(Name, Value);
end;

function Pattern(N, Seed: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, N);
  for i := 1 to N do
    Result[i] := Chr(33 + ((i * 29 + Seed) mod 90));
end;

{ ---- the server ---- }

procedure Echo(S: THttp2Stream);
var
  part: string;
  total: Integer;
begin
  S.SendHeaders(200, [H('content-type', 'text/plain')]);
  total := 0;
  part := S.Read;
  while part <> '' do
  begin
    total := total + Length(part);
    S.Write(part);
    part := S.Read;
  end;
  S.SendTrailers([H('x-total', IntToStr(total)),
                  H('x-got', Http2Value(S.Trailers, 'x-sent'))]);
end;

procedure Serve(S: THttp2Stream);
var
  i: Integer;
begin
  Handled.Increment;
  case S.Header(':path') of
    '/hello': begin
        Sleep(20);
        S.SendHeaders(200, []);
        S.Write('hello ' + S.Header('x-name'), true);
      end;
    '/echo': Echo(S);
    '/empty': S.SendHeaders(204, [], true);
    '/flood':
      { more than the client reads: held back by the window }
      begin
        S.SendHeaders(200, []);
        for i := 1 to 300 do
        begin
          S.Write(Pattern(10000, i));
          Written.Add(10000);
        end;
      end;
    '/wait':
      try
        S.SendHeaders(200, []);
        S.Write('begun');
        Sleep(20000);
      except
        on E: EOperationCancelled do
        begin
          Cancelled.Increment;
          raise;
        end;
      end;
    '/endless':
      try
        S.SendHeaders(200, []);
        while true do
          S.Write(Pattern(50000, 1));
      except
        on E: EHttp2StreamError do
        begin
          Stalled := E.Message;
          Cancelled.Increment;
        end;
      end;
    '/refuse': S.Cancel(H2RefusedStream);
    '/fail': raise Exception.Create('a handler that fails');
    '/fail-late': begin
        S.SendHeaders(200, []);
        S.Write('half');
        raise Exception.Create('a handler that fails');
      end;
    '/silent': ;
    '/no-end': begin
        S.SendHeaders(200, []);
        S.Write('ended by returning');
      end;
    '/early': S.SendHeaders(413, [], true);
    '/shutdown': begin
        S.Connection.Shutdown;
        S.SendHeaders(200, []);
        S.Write('still ');
        Wait(Release.Task);
        S.Write('served', true);
      end;
  else
    S.SendHeaders(404, [], true);
  end;
end;

{ ---- the client ---- }

function Connect(Port: Integer; Tls: Boolean): async THttp2Client;
begin
  if Tls then
    Result := await Http2ConnectTls('127.0.0.1', Port, CliCfg)
  else
    Result := await Http2Connect('127.0.0.1', Port);
end;

{ waits until C is N, at most 10 seconds }
procedure Await_(C: TCount; N: Integer);
var
  i: Integer;
begin
  i := 0;
  while (C.Load < N) and (i < 1000) do
  begin
    Sleep(10);
    i := i + 1;
  end;
end;

procedure Fails(const What: string; S: THttp2Stream);
var
  status: Integer;
  body: string;
begin
  try
    status := S.Status;
    body := S.ReadAll;
    Writeln('  ', What, ': ', status, ' "', body, '"');
  except
    on E: EHttp2StreamError do
      Writeln('  ', What, ': ', Http2ErrorName(E.ErrorCode), ' by peer ', E.ByPeer);
  end;
  S.Free;
end;

function One(C: THttp2Client; I: Integer; Good: TCount): async;
var
  a: THttp2Answer;
begin
  if I mod 2 = 0 then
  begin
    a := C.Request('GET', '/hello', [H('x-name', IntToStr(I))]);
    if (a.Status = 200) and (a.Body = 'hello ' + IntToStr(I)) then
      Good.Increment;
  end
  else
  begin
    a := C.Request('POST', '/echo', [], Pattern(1000 * I, I));
    if (a.Status = 200) and (a.Body = Pattern(1000 * I, I)) and
       (Http2Value(a.Trailers, 'x-total') = IntToStr(1000 * I)) then
      Good.Increment;
  end;
end;

function Many(C: THttp2Client): async;
var
  good: TCount;
  i: Integer;
begin
  good := TCount.Create(0);
  scope
    for i := 1 to 100 do
      spawn One(C, i, good);            { (on the pool's threads) }
  end;
  Writeln('  100 at once: ', good.Load, ' right');
  good.Free;
end;

function SendBig(S: THttp2Stream; const Data: string): async;
begin
  S.Write(Data);
  S.SendTrailers([H('x-sent', 'yes')]);
end;

function BigBothWays(C: THttp2Client): async;
var
  s: THttp2Stream;
  data: string;
begin
  data := Pattern(Big, 7);
  s := C.Open('POST', '/echo', [], false);
  scope
    spawn SendBig(s, data);
    Writeln('  a big body both ways: ', s.Status, ' ', s.ReadAll = data, ', trailers ',
            Http2Value(s.Trailers, 'x-total'), ' ', Http2Value(s.Trailers, 'x-got'));
  end;
  s.Free;
end;

function SlowReader(C: THttp2Client): async;
var
  slow: THttp2Stream;
  a: THttp2Answer;
  n: Integer;
  s: string;
begin
  Written.Store(0);
  slow := C.Open('GET', '/flood', []);
  slow.Headers;
  Sleep(100);
  { nobody reads it: the server had to stop, and the others go on }
  a := C.Request('POST', '/echo', [], Pattern(200000, 1));
  n := Written.Load;
  Writeln('  a slow reader: held back ', n < 1500000, ', another meanwhile ', Length(a.Body));
  n := 0;
  repeat
    s := slow.Read(50000);
    n := n + Length(s);
  until s = '';
  Writeln('  then all of it: ', n);
  slow.Free;
end;

function Cancels(C: THttp2Client): async;
var
  s: THttp2Stream;
  k: TCancelToken;
begin
  Cancelled.Store(0);
  s := C.Open('GET', '/wait', []);
  Writeln('  before cancelling: ', s.Read);
  s.Cancel;
  Await_(Cancelled, 1);
  Writeln('  the handler was cancelled: ', Cancelled.Load);
  try
    s.Read;
  except
    on E: EHttp2StreamError do Writeln('  reading it: ', Http2ErrorName(E.ErrorCode), ' by peer ', E.ByPeer);
  end;
  s.Free;
  { freeing one that is not over cancels it too }
  s := C.Open('GET', '/wait', []);
  s.Read;
  s.Free;
  Await_(Cancelled, 2);
  Writeln('  freed: ', Cancelled.Load);
  { a deadline }
  k := TCancelToken.Create;
  s := C.Open('GET', '/wait', []);
  try
    scope k.WithTimeout(50)
      s.ReadAll;
    end;
  except
    on E: EOperationCancelled do Writeln('  a deadline: cancelled');
  end;
  s.Free;
  Await_(Cancelled, 3);
  Writeln('  its handler: ', Cancelled.Load);
  { a wait that is too long leaves the stream as it was }
  s := C.Open('POST', '/echo', [], false);
  s.TimeoutMs := 50;
  s.Headers;
  try
    s.Read;
  except
    on E: EHttp2Timeout do Writeln('  ', E.Message);
  end;
  s.Write('and goes on', true);
  Writeln('  ', s.ReadAll);
  s.Free;
  Fails('cancelled by the server', C.Open('GET', '/refuse', []));
  Fails('a handler that fails', C.Open('GET', '/fail', []));
  Fails('one that fails late', C.Open('GET', '/fail-late', []));
  Fails('one that says nothing', C.Open('GET', '/silent', []));
  Fails('one that does not end', C.Open('GET', '/no-end', []));
  Fails('headers alone', C.Open('GET', '/empty', []));
  Fails('unknown', C.Open('GET', '/what', []));
end;

function Early(C: THttp2Client): async;
var
  a: THttp2Answer;
begin
  a := C.Request('POST', '/early', [], Pattern(Big, 3));
  Writeln('  answered before the end of the request: ', a.Status);
  a := C.Request('GET', '/hello', [H('x-name', 'after')]);
  Writeln('  ', a.Body);
end;

function GoingAway(C: THttp2Client): async;
var
  s: THttp2Stream;
begin
  Release := TDone.Create;
  s := C.Open('GET', '/shutdown', []);
  Writeln('  before: ', s.Read);
  while C.Usable do
    Sleep(5);
  try
    C.Open('GET', '/hello', []).Free;
    Writeln('  opened one more');
  except
    on E: EHttp2Error do Writeln('  another: ', E.Message);
  end;
  Release.SetResult(1);
  Writeln('  after: ', s.ReadAll);
  s.Free;
  Release.Free;
end;

{ the connection breaks while requests are under way }
function Breaks(Port: Integer; Tls: Boolean): async;
var
  c: THttp2Client;
  s: THttp2Stream;
  i: Integer;
begin
  Cancelled.Store(0);
  c := await Connect(Port, Tls);
  s := c.Open('GET', '/wait', []);
  s.Read;
  NetShutdownWrite(c.Connection.Socket);
  Await_(Cancelled, 1);
  Writeln('  the connection broke: handlers cancelled ', Cancelled.Load);
  try
    s.ReadAll;
    Writeln('  read to the end');
  except
    on E: EHttp2StreamError do Writeln('  its stream: failed');
  end;
  s.Free;
  { (the server's RST_STREAM may come before the end of the connection) }
  for i := 1 to 1000 do
    if c.Usable then
      Sleep(5);
  Writeln('  usable: ', c.Usable);
  c.Free;
end;

{ made in a scope that is cancelled later }
function Outlives(Port: Integer; Tls: Boolean): async;
var
  c: THttp2Client;
  k: TCancelToken;
begin
  k := TCancelToken.Create;
  scope k
    c := await Connect(Port, Tls);
  end;
  k.Cancel;
  Sleep(20);
  Writeln('  after its scope: ', c.Request('GET', '/hello', [H('x-name', 'you')]).Body);
  c.Free;
end;

function FreedInUse(Port: Integer; Tls: Boolean): async;
var
  c: THttp2Client;
  s: THttp2Stream;
begin
  Cancelled.Store(0);
  c := await Connect(Port, Tls);
  s := c.Open('GET', '/wait', []);
  s.Read;
  c.Free;
  try
    s.Read;
  except
    on E: EHttp2StreamError do Writeln('  its client was freed: ', E.Message);
  end;
  s.Free;
  Await_(Cancelled, 1);
  Writeln('  handlers cancelled: ', Cancelled.Load);
end;

function Session(Port: Integer; Tls: Boolean): async;
var
  c: THttp2Client;
begin
  c := await Connect(Port, Tls);
  await Many(c);
  await BigBothWays(c);
  await SlowReader(c);
  await Cancels(c);
  await Early(c);
  await GoingAway(c);
  c.Free;
  await Breaks(Port, Tls);
  await Outlives(Port, Tls);
  await FreedInUse(Port, Tls);
end;

{ short sessions, for the memory they leave }
function Short_(Port: Integer; Tls: Boolean; Times: Integer): async;
var
  c: THttp2Client;
  s: THttp2Stream;
  i, k: Integer;
begin
  for i := 1 to Times do
  begin
    c := await Connect(Port, Tls);
    for k := 1 to 20 do
      c.Request('POST', '/echo', [], Pattern(3000, k));
    s := c.Open('GET', '/wait', []);
    s.Read;
    s.Free;
    c.Free;
  end;
  Sleep(300);                      { (the connections' ends) }
end;

function Strangers(Port, TlsPort: Integer): async;
var
  s: TSocket;
  b: TNetBytes;
  data, got: string;
  i: Integer;
  cfg: TTlsClientConfig;
begin
  { HTTP/1.1 to an HTTP/2 port }
  s := await NetConnect('127.0.0.1', Port);
  data := 'GET / HTTP/1.1'#13#10'Host: x'#13#10#13#10;
  SetLength(b, Length(data));
  for i := 1 to Length(data) do
    b[i - 1] := Ord(data[i]);
  await NetSendAll(s, b);
  got := '';
  repeat
    b := await NetReadSome(s, 4096);
    for i := 0 to High(b) do
      got := got + Chr(b[i]);
  until Length(b) = 0;
  Writeln('HTTP/1.1: refused ', Pos('not the HTTP/2 preface', got) > 0);
  NetClose(s);
  { TLS without ALPN }
  cfg := TTlsClientConfig.Create;
  cfg.InsecureSkipVerify := true;
  try
    await Http2ConnectTls('127.0.0.1', TlsPort, cfg);
    Writeln('no ALPN: connected');
  except
    on E: EHttp2Error do Writeln('no ALPN: ', E.Message);
  end;
  cfg.Free;
end;

{ sends what E has to say }
procedure SendOut(S: TSocket; E: THttp2Engine);
var
  t: string;
begin
  t := E.TakeOutput;
  NetSendPtrDirect(S, PAnsiChar(t), Length(t));
end;

{ reads S to its end: True if that came within 5 seconds }
function Ends(S: TSocket): Boolean;
var
  t: Int64;
  bits: Integer;
begin
  t := GetTickCount64;
  Result := false;
  try
    while GetTickCount64 - t < 5000 do
    begin
      bits := NetWaitFdUntil(S, true, false, 5000);
      if (bits and NW_TIMEOUT) <> 0 then
        exit;
      if Length(NetReadSomeDirect(S, 65536)) = 0 then
        exit(true);
    end;
  except
    on E: ENetError do Result := true;
  end;
end;

{ a server that takes a connection, gives all the room there is, reads
  nothing and goes away }
function BadServer(L: TSocket): async;
var
  s: TSocket;
  e: THttp2Engine;
  own: THttp2Settings;
begin
  s := NetAcceptDirect(L);
  own := Http2DefaultSettings;
  own.StreamWindow := MaxInt;
  own.ConnectionWindow := MaxInt;
  e := THttp2Engine.Create(true, own);
  SendOut(s, e);
  Sleep(300);
  e.Free;
  NetClose(s);
end;

function Stuck: async;
var
  l: TSocket;
  c: THttp2Client;
  s: THttp2Stream;
begin
  l := NetListen(0, 10, false);
  scope
    spawn BadServer(l);
    c := await Http2Connect('127.0.0.1', NetBoundPort(l));
    s := c.Open('POST', '/', [], false);
    Sleep(50);                       { (its SETTINGS came) }
    try
      s.Write(Pattern(20 * Big, 1), true);
      Writeln('a server that goes away: written');
    except
      on E: EHttp2StreamError do Writeln('a server that goes away: the write failed');
    end;
    s.Free;
    c.Free;
  end;
  NetClose(l);
end;

{ clients that do too little, with short limits }
function Quiet(Port: Integer): async;
var
  s: TSocket;
  e: THttp2Engine;
  c: THttp2Client;
  own: THttp2Settings;
  i: Integer;
begin
  Cancelled.Store(0);
  s := await NetConnect('127.0.0.1', Port);
  Writeln('says nothing: closed ', Ends(s));
  NetClose(s);
  { its own limit is long: the server ends it }
  c := await Http2Connect('127.0.0.1', Port);
  c.Request('GET', '/hello', []);
  i := 0;
  while c.Usable and (i < 500) do
  begin
    Sleep(10);
    i := i + 1;
  end;
  Writeln('without requests: usable ', c.Usable);
  c.Free;
  { a request, and no answer to the server's PING }
  s := await NetConnect('127.0.0.1', Port);
  e := THttp2Engine.Create(false, Http2DefaultSettings);
  e.Open([H(':method', 'GET'), H(':scheme', 'http'), H(':path', '/wait')], true);
  SendOut(s, e);
  Await_(Cancelled, 1);
  Writeln('stopped answering: handlers cancelled ', Cancelled.Load, ', closed ', Ends(s));
  e.Free;
  NetClose(s);
  { one with all the room in the world, that reads none of the answer }
  s := await NetConnect('127.0.0.1', Port);
  own := Http2DefaultSettings;
  own.StreamWindow := MaxInt;
  own.ConnectionWindow := MaxInt;
  e := THttp2Engine.Create(false, own);
  e.Open([H(':method', 'GET'), H(':scheme', 'http'), H(':path', '/endless')], true);
  SendOut(s, e);
  Await_(Cancelled, 2);
  Writeln('does not read: ', Stalled);
  e.Free;
  NetClose(s);
end;

var
  plain, secure, short: TSocket;
  certPem, keyPem: string;
  before, after: Int64;
begin
  Cancelled := TCount.Create(0);
  Written := TCount.Create(0);
  Handled := TCount.Create(0);
  TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], certPem, keyPem);
  SrvCfg := TTlsServerConfig.Create;
  SrvCfg.LoadPem(certPem, keyPem);
  SrvCfg.AlpnProtocols := ['h2'];
  CliCfg := TTlsClientConfig.Create;
  CliCfg.InsecureSkipVerify := true;
  CliCfg.AlpnProtocols := ['h2'];
  plain := NetListen(0, 128, false);
  secure := NetListen(0, 128, false);
  detached Http2ServeAsync(plain, @Serve);
  detached Http2ServeTlsAsync(secure, SrvCfg, @Serve);
  Writeln('plain');
  Wait(Session(NetBoundPort(plain), false));
  Writeln('TLS');
  Wait(Session(NetBoundPort(secure), true));
  Wait(Strangers(NetBoundPort(plain), NetBoundPort(secure)));
  Http2Settings.IdleTimeoutMs := 200;
  Http2Settings.StallTimeoutMs := 200;
  short := NetListen(0, 128, false);
  detached Http2ServeAsync(short, @Serve);
  Wait(Quiet(NetBoundPort(short)));
  Http2Settings := Http2DefaultSettings;
  Wait(Stuck);
  Wait(Short_(NetBoundPort(plain), false, 5));
  Wait(Short_(NetBoundPort(secure), true, 5));
  before := GetFPCHeapStatus.CurrHeapUsed;
  Wait(Short_(NetBoundPort(plain), false, 40));
  Wait(Short_(NetBoundPort(secure), true, 40));
  after := GetFPCHeapStatus.CurrHeapUsed;
  if after - before > 20000 then
    Writeln('80 connections left ', after - before, ' bytes')
  else
    Writeln('80 connections left nothing');
end.
