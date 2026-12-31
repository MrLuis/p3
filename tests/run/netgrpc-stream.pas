(* netgrpc: streaming. A client that streams, a server that does, both at
   once (one task sends while another receives), plain and over TLS; a sender
   held back by a reader that does not read; metadata both ways, leading and
   trailing, with -bin values of any bytes, padded or not, joined or not;
   errors in the middle; a server that answers before it has everything;
   cancelling from either end; the hooks; 40 streams at once on one channel;
   and that all of it gives its memory back.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/netgrpc-stream.expected
*)
{$H+}
{$heapstats on}
program netgrpc_stream;
uses sysutils, threading, netasync, nettls, nethttp2, protobuf, netgrpc,
  google_protobuf_wrappers_pb;

type
  TCount = specialize TAtomic<Integer>;
  TDone = specialize TCompletion<Integer>;

var
  Server: TGrpcServer;
  Sent, Ended, Good: TCount;
  Started: TDone;
  CliCfg: TTlsClientConfig;

function Pattern(N, Seed: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, N);
  for i := 1 to N do
    Result[i] := Chr((i * 29 + Seed) and 255);
end;

function Bytes(const S: string): string;
var
  i: Integer;
begin
  Result := '';
  for i := 1 to Length(S) do
    Result := Result + IntToStr(Ord(S[i])) + ' ';
end;

{ ---- the server ---- }

{ many in, one out }
procedure Sum(Call: TGrpcServerCall);
var
  q, a: TInt32Value owned;
  n: Integer;
begin
  q := TInt32Value.Create;
  a := TInt32Value.Create;
  n := 0;
  while Call.Receive(q) do
  begin
    a.Value := a.Value + q.Value;
    n := n + 1;
  end;
  Call.SetTrailer('x-count', IntToStr(n));
  Call.Send(a);
end;

{ one in, many out }
procedure Count(Call: TGrpcServerCall);
var
  q, a: TInt32Value owned;
  i: Integer;
begin
  q := TInt32Value.Create;
  a := TInt32Value.Create;
  Call.ReceiveOnly(q);
  for i := 1 to q.Value do
  begin
    a.Value := i;
    Call.Send(a);
  end;
end;

{ each as it comes }
procedure Echo(Call: TGrpcServerCall);
var
  s: string;
begin
  while Call.Receive(s) do
    Call.Send(s);
end;

{ says the metadata, and sends its own }
procedure Meta(Call: TGrpcServerCall);
var
  m: TGrpcMetadata;
  i: Integer;
  s: string;
begin
  Call.SetHeader('x-first', 'one');
  Call.SetHeader('x-first', 'two');
  Call.SetHeader('raw-bin', #0#1#255);
  Call.SetTrailer('x-last', 'end');
  Call.SetTrailer('raw-bin', Call.Metadata('raw-bin'));
  Call.SendHeaders;
  try
    Call.SetHeader('x-late', '1');
  except
    on E: EGrpcError do Call.Send(E.Message);
  end;
  s := '';
  m := Call.AllMetadata;
  for i := 0 to High(m) do
    if m[i].Name <> 'user-agent' then
      s := s + m[i].Name + '=' + m[i].Value + ';';
  Call.Send(s);
  Call.Send(Call.Metadata('none') + '|' + Call.Metadata('x-a') + '|' + Bytes(Call.Metadata('raw-bin')));
  if Call.Metadata('fail') <> '' then
    raise EGrpcError.Create(gsDataLoss, 'as asked');
end;

{ gives up after three }
procedure Three(Call: TGrpcServerCall);
var
  s: string;
  i: Integer;
begin
  for i := 1 to 3 do
    if Call.Receive(s) then
      Call.Send(s);
  if s = 'fail' then
    raise EGrpcError.Create(gsOutOfRange, 'three are enough');
end;

{ sends until it is stopped }
procedure Endless(Call: TGrpcServerCall);
begin
  try
    try
      while true do
      begin
        Call.Send(Pattern(10000, 1));
        Sent.Increment;
      end;
    except
      on E: EGrpcError do
      begin
        Good.Store(Ord(E.Code));
        raise;
      end;
    end;
  finally
    Ended.Increment;
  end;
end;

{ waits for what does not come }
procedure Wait_(Call: TGrpcServerCall);
var
  s: string;
begin
  Started.TrySetResult(1);
  try
    if Call.Receive(s) then
      Sleep(60000);
  finally
    if Call.Cancelled then
      Ended.Increment;
  end;
end;

{ the handler's own scope is cancelled: the call ends as cancelled }
procedure Own(Call: TGrpcServerCall);
begin
  scope Call.Stream.Token.WithTimeout(20)
    Sleep(60000);
  end;
end;

{ ---- the clients ---- }

function AfterAll(C: TGrpcClientCall): string;
var
  s: string;
begin
  Result := '';
  try
    while C.Receive(s) do
      if Length(s) > 100 then
        Result := Result + '(' + IntToStr(Length(s)) + ') '
      else
        Result := Result + '[' + s + '] ';
    Result := Result + 'end';
  except
    on E: EGrpcError do Result := Result + GrpcStatusName(E.Code) + ' "' + E.Message + '"';
  end;
end;

procedure Streams(C: TGrpcChannel);
var
  k: TGrpcClientCall owned;
  q, a: TInt32Value owned;
  i, total: Integer;
  s: string;
begin
  q := TInt32Value.Create;
  a := TInt32Value.Create;
  k := C.Open('/s.S/Sum');
  for i := 1 to 1000 do
  begin
    q.Value := i;
    k.Send(q);
  end;
  k.CloseSend;
  k.CloseSend;                     { (nothing more) }
  k.ReceiveOnly(a);
  Writeln('sum: ', a.Value, ' of ', k.Trailer('x-count'));
  k := C.Open('/s.S/Sum');
  k.CloseSend;
  k.ReceiveOnly(a);
  Writeln('of none: ', a.Value, ' of ', k.Trailer('x-count'));
  k := C.Open('/s.S/Count');
  q.Value := 1000;
  k.Send(q);
  k.CloseSend;
  total := 0;
  i := 0;
  while k.Receive(a) do
  begin
    i := i + 1;
    if a.Value <> i then
      Writeln('wrong: ', a.Value, ' for ', i);
    total := total + a.Value;
  end;
  Writeln('counted: ', total, ', again ', k.Receive(a));
  k := C.Open('/s.S/Count');
  k.Send(q);
  k.CloseSend;
  try
    k.Send(q);
    Writeln('sent after the end');
  except
    on E: EGrpcError do Writeln(E.Message);
  end;
  { one by one }
  k := C.Open('/s.S/Echo');
  for i := 1 to 3 do
  begin
    k.Send(IntToStr(i));
    k.Receive(s);
    Writeln('echo ', s);
  end;
  k.CloseSend;
  Writeln(AfterAll(k));
end;

function SendAll(K: TGrpcClientCall; N, Size: Integer): async;
var
  i: Integer;
begin
  for i := 1 to N do
    K.Send(Pattern(Size, i));
  K.CloseSend;
end;

{ both ways at once: more than the windows hold, each way }
function Both(C: TGrpcChannel; N, Size: Integer): async;
var
  k: TGrpcClientCall owned;
  s: string;
  i: Integer;
begin
  k := C.Open('/s.S/Echo');
  scope
    spawn SendAll(k, N, Size);
    i := 0;
    while k.Receive(s) do
    begin
      i := i + 1;
      if s <> Pattern(Size, i) then
        Writeln('wrong at ', i);
    end;
  end;
  if i = N then
    Good.Increment;
end;

function Many(C: TGrpcChannel; N: Integer): async;
var
  i: Integer;
begin
  Good.Store(0);
  scope
    for i := 1 to 40 do
      spawn Both(C, N, 1000);
  end;
  Writeln('40 streams: ', Good.Load);
end;

procedure Metadatas(C: TGrpcChannel);
var
  k: TGrpcClientCall owned;
  o: TGrpcOptions;
  m: TGrpcMetadata;
  i: Integer;

  procedure Bad(const Name, Value: string);
  var
    p: TGrpcOptions;
  begin
    p := GrpcOptions(-1);
    p.Add(Name, Value);
    try
      C.Open('/s.S/Meta', p).Free;
      Writeln('"', Name, '" was taken');
    except
      on E: EGrpcError do Writeln(E.Message);
    end;
  end;

begin
  o := GrpcOptions(-1);
  o.Add('x-a', ' spaces inside ');
  o.Add('x-a', 'second');
  o.Add('raw-bin', '');
  o.Add('raw-bin', 'a'#0'b'#200);
  k := C.Open('/s.S/Meta', o);
  Writeln('first ', k.Header('x-first'), ', none "', k.Header('x-none'), '", raw ', Bytes(k.Header('raw-bin')));
  Writeln('not yet: "', k.Trailer('x-last'), '"');
  k.CloseSend;
  Writeln(AfterAll(k));
  Writeln('last ', k.Trailer('x-last'), ', raw ', Bytes(k.Trailer('raw-bin')));
  m := k.AllHeaders;
  for i := 0 to High(m) do
    Writeln('  ', m[i].Name, ' ', Length(m[i].Value));
  o.Add('fail', '1');
  k := C.Open('/s.S/Meta', o);
  Writeln(AfterAll(k));
  Writeln('last ', k.Trailer('x-last'));
  { an answer without messages: it has trailers only }
  k := C.Open('/s.S/None', o);
  Writeln('headers ', Length(k.AllHeaders), ' ', AfterAll(k));
  Bad('X-Big', '1');
  Bad('grpc-status', '1');
  Bad('te', '1');
  Bad('', '1');
  Bad('x y', '1');
  Bad('x-line', 'a'#10'b');
  Bad('x-utf', #$C3#$A9);
end;

{ metadata of others: by hand }
procedure Foreign(Port: Integer);
var
  c: THttp2Client;
  a: THttp2Answer;
begin
  c := Wait(Http2Connect('127.0.0.1', Port));
  a := c.Request('POST', '/s.S/Meta', [Http2Header('content-type', 'application/grpc'),
    Http2Header('te', 'trailers'), Http2Header('x-a', #$C3#$A9), Http2Header('k-bin', 'AAE=, /w,!,/w=='),
    Http2Header('raw-bin', 'YQ==')], '');
  Writeln(Length(a.Body), ' ', Http2Value(a.Trailers, 'raw-bin'), ' ', Http2Value(a.Trailers, 'grpc-status'));
  Writeln(Bytes(Copy(a.Body, Pos('x-a=', a.Body), 26)));
  c.Free;
end;

procedure Early(C: TGrpcChannel);
var
  k: TGrpcClientCall owned;
  i: Integer;
begin
  { the server ends it well: what is sent later is dropped }
  k := C.Open('/s.S/Three');
  i := 0;
  while not k.Over and (i < 100000) do
  begin
    k.Send(Pattern(1000, 1));
    i := i + 1;
  end;
  Writeln('over: ', k.Over);
  k.Send('more');
  k.CloseSend;
  Writeln(AfterAll(k));
  { with an error: Send says so }
  k := C.Open('/s.S/Three');
  k.Send('a');
  k.Send('b');
  try
    for i := 1 to 100000 do
      k.Send('fail');
    Writeln('all sent');
  except
    on E: EGrpcError do Writeln('Send: ', GrpcStatusName(E.Code), ' ', E.Message);
  end;
  Writeln(AfterAll(k));
end;

function Cancels(C: TGrpcChannel): async;
var
  k: TGrpcClientCall owned;
  s: string;
  i, n: Integer;
begin
  { the client does not read: the server waits }
  Sent.Store(0);
  Ended.Store(0);
  k := C.Open('/s.S/Endless');
  k.CloseSend;
  k.Receive(s);
  repeat
    n := Sent.Load;
    Sleep(100);
  until Sent.Load = n;
  Writeln('held back: ', n < 200);
  k.Cancel;
  Writeln(Pos('CANCELLED "nethttp2: cancelled here', AfterAll(k)) > 0);
  while Ended.Load = 0 do
    Sleep(1);
  Writeln('its handler: ', GrpcStatusName(TGrpcStatus(Good.Load)));
  { freed, not cancelled }
  k := C.Open('/s.S/Endless');
  k.Receive(s);
  k := nil;
  while Ended.Load = 1 do
    Sleep(1);
  Writeln('ended: ', Ended.Load);
  { the task that waits is cancelled, and the handler's waits end }
  Ended.Store(0);
  Started := TDone.Create;
  k := C.Open('/s.S/Wait');
  await Started.Task;
  try
    scope TCancelToken.Create.WithTimeout(20)
      k.Receive(s);
    end;
    Writeln('received');
  except
    on EOperationCancelled do Writeln('the task was cancelled');
  end;
  k.Send('go on');                 { (the call is as it was) }
  Sleep(20);
  k := nil;
  while Ended.Load = 0 do
    Sleep(1);
  Started.Free;
  { the server's own }
  k := C.Open('/s.S/Own');
  Writeln(AfterAll(k));
  for i := 1 to 3 do
  begin
    k := C.Open('/s.S/Echo');
    k.Send('x');
  end;
end;

{ ---- the hooks ---- }

procedure Hooks(Port: Integer);
var
  c: TGrpcChannel;
  k: TGrpcClientCall;
  s: string;
begin
  Server.Around := procedure(Call: TGrpcServerCall; Next: TGrpcHandler) => begin
    if Call.Metadata('authorization') <> 'Bearer x' then
      raise EGrpcError.Create(gsUnauthenticated, 'who are you?');
    Call.SetTrailer('x-around', Call.Method);
    try
      Next(Call);
      Writeln('  server: ', Call.Method, ' ended');
      Ended.Increment;
    except
      on E: EGrpcError do
      begin
        Writeln('  server: ', Call.Method, ' ', GrpcStatusName(E.Code));
        Ended.Increment;
        raise;
      end;
    end;
  end;
  c := TGrpcChannel.Create('127.0.0.1', Port);
  c.OnEnd := procedure(Call: TGrpcClientCall; Status: TGrpcStatus) => begin
    Writeln('  client: ', Call.Method, ' ', GrpcStatusName(Status), ' ', Call.Trailer('x-around'));
  end;
  try
    s := c.Call('/s.S/Echo', 'x');
  except
    on E: EGrpcError do Writeln(E.Message);
  end;
  c.OnStart := procedure(const Path: string; var Options: TGrpcOptions) => begin
    Options.Add('authorization', 'Bearer x');
  end;
  Writeln(c.Call('/s.S/Echo', 'x'));
  try
    s := c.Call('/s.S/Own', 'x');
  except
    on E: EGrpcError do Writeln(E.Message);
  end;
  Ended.Store(0);
  k := c.Open('/s.S/Echo');
  k.Send('x');
  k.Receive(s);
  k.Free;
  while Ended.Load = 0 do
    Sleep(1);
  c.Free;
  Server.Around := nil;
end;

procedure Session(Port: Integer; Tls: Boolean);
var
  c: TGrpcChannel;
begin
  if Tls then
    c := TGrpcChannel.CreateTls('127.0.0.1', Port, CliCfg)
  else
    c := TGrpcChannel.Create('127.0.0.1', Port);
  Streams(c);
  Good.Store(0);
  if Tls then
    Wait(Both(c, 30, 10000))
  else
    Wait(Both(c, 300, 10000));
  Writeln('both ways: ', Good.Load);
  Metadatas(c);
  Early(c);
  Wait(Cancels(c));
  if Tls then
    Wait(Many(c, 5))
  else
    Wait(Many(c, 50));
  c.Free;
end;

{ the heap in use, once the connections have ended: until it stays the same,
  or is at most Enough }
function Settled(Enough: Int64): Int64;
var
  last: Int64;
  i, same: Integer;
begin
  Result := GetFPCHeapStatus.CurrHeapUsed;
  same := 0;
  for i := 1 to 600 do
  begin
    Sleep(50);
    last := Result;
    Result := GetFPCHeapStatus.CurrHeapUsed;
    if Result = last then
      same := same + 1
    else
      same := 0;
    { (a connection may take its time to end: longer if it seems a leak) }
    if (same >= 5) and ((Result <= Enough) or (same >= 200)) then
      exit;
  end;
end;

var
  plain, secure: TSocket;
  certPem, keyPem: string;
  srvCfg: TTlsServerConfig;
  before, after: Int64;
  i: Integer;
  c: TGrpcChannel;
begin
  Sent := TCount.Create(0);
  Ended := TCount.Create(0);
  Good := TCount.Create(0);
  TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], certPem, keyPem);
  srvCfg := TTlsServerConfig.Create;
  srvCfg.LoadPem(certPem, keyPem);
  srvCfg.AlpnProtocols := ['h2'];
  CliCfg := TTlsClientConfig.Create;
  CliCfg.InsecureSkipVerify := true;
  CliCfg.AlpnProtocols := ['h2'];
  Server := TGrpcServer.Create;
  Server.Add('/s.S/Sum', @Sum);
  Server.Add('/s.S/Count', @Count);
  Server.Add('/s.S/Echo', @Echo);
  Server.Add('/s.S/Meta', @Meta);
  Server.Add('/s.S/Three', @Three);
  Server.Add('/s.S/Endless', @Endless);
  Server.Add('/s.S/Wait', @Wait_);
  Server.Add('/s.S/Own', @Own);
  plain := NetListen(0, 128, false);
  secure := NetListen(0, 128, false);
  detached Server.Serve(plain);
  detached Server.ServeTls(secure, srvCfg);
  Writeln('plain');
  Session(NetBoundPort(plain), false);
  Writeln('TLS');
  Session(NetBoundPort(secure), true);
  Writeln('by hand');
  Foreign(NetBoundPort(plain));
  Writeln('hooks');
  Hooks(NetBoundPort(plain));
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(plain));
  Wait(Many(c, 10));
  before := Settled(High(Int64));
  for i := 1 to 3 do
    Wait(Many(c, 10));
  after := Settled(before + 20000);
  if after - before > 20000 then
    Writeln('120 streams left ', after - before, ' bytes')
  else
    Writeln('120 streams left nothing');
  c.Free;
end.
