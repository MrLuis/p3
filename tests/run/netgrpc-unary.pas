(* netgrpc: unary calls. Every status there and back, with its text and
   details; messages that are empty, large, at the limit and over it; 40
   clients at once, on one channel and on their own, plain and over TLS (ALPN
   h2); a server that is not there, that goes away and comes back, that ends
   its connection after each request; answers that are not gRPC's, by hand:
   every HTTP status and HTTP/2 error of the tables; requests that are not
   valid; a message in pieces of any size; and that all of it gives its
   memory back.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/netgrpc-unary.expected
*)
{$H+}
{$heapstats on}
program netgrpc_unary;
uses sysutils, threading, netasync, nettls, nethttp2, protobuf, netgrpc,
  google_protobuf_wrappers_pb, google_protobuf_empty_pb, google_rpc_status_pb,
  google_protobuf_any_pb;

type
  TCount = specialize TAtomic<Integer>;
  TDone = specialize TCompletion<Integer>;

var
  SrvCfg: TTlsServerConfig;
  CliCfg: TTlsClientConfig;
  Handled, Failures: TCount;
  Release: TDone;
  Server: TGrpcServer;
  Plain: TSocket;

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
    Result[i] := Chr((i * 29 + Seed) and 255);
end;

{ ---- the server ---- }

procedure Echo(Call: TGrpcServerCall);
begin
  Handled.Increment;
  Call.Send(Call.ReceiveOnly);
end;

procedure Upper(Call: TGrpcServerCall);
var
  q, a: TStringValue owned;
begin
  q := TStringValue.Create;
  a := TStringValue.Create;
  Call.ReceiveOnly(q);
  Sleep(5);
  a.Value := UpperCase(q.Value) + ' ' + Call.Method;
  Call.Send(a);
end;

{ ends with the status whose number is asked for }
procedure Fail(Call: TGrpcServerCall);
var
  q: TInt32Value owned;
  s: TStatus owned;
begin
  q := TInt32Value.Create;
  Call.ReceiveOnly(q);
  s := TStatus.Create;
  s.Code := q.Value;
  SetLength(s.Details, 1);
  s.Details[0] := TAny.Create;
  s.Details[0].TypeUrl := 'x/y';
  s.Details[0].Value := Copy(Pattern(8, q.Value), 1, q.Value mod 4);
  raise EGrpcError.Create(TGrpcStatus(q.Value), 'status ' + IntToStr(q.Value) + ': 100% '#$C3#$A9#10'line 2',
                          s.ToBytes);
end;

procedure Crash(Call: TGrpcServerCall);
var
  i: Integer;
begin
  i := StrToInt(Call.ReceiveOnly);
  Call.Send(IntToStr(100 div i));
end;

procedure Late(Call: TGrpcServerCall);
begin
  Call.Send('something');
  raise EGrpcError.Create(gsAborted, 'after the message');
end;

procedure Twice(Call: TGrpcServerCall);
begin
  Call.Send('one');
  Call.Send('two');
end;

procedure Nothing(Call: TGrpcServerCall);
begin
end;

procedure Hang(Call: TGrpcServerCall);
begin
  Handled.Increment;
  Release.TrySetResult(1);
  try
    Sleep(60000);
  except
    on EOperationCancelled do
      Handled.Increment;
  end;
end;

procedure Refuse(Call: TGrpcServerCall);
begin
  raise EGrpcError.Create(gsPermissionDenied, 'not read');
end;

function NewServer: TGrpcServer;
begin
  Result := TGrpcServer.Create;
  Result.Add('/t.T/Echo', @Echo);
  Result.Add('/t.T/Upper', @Upper);
  Result.Add('/t.T/Fail', @Fail);
  Result.Add('/t.T/Crash', @Crash);
  Result.Add('/t.T/Late', @Late);
  Result.Add('/t.T/Twice', @Twice);
  Result.Add('/t.T/Nothing', @Nothing);
  Result.Add('/t.T/Hang', @Hang);
  Result.Add('/t.T/Refuse', @Refuse);
  Result.OnError := procedure(Call: TGrpcServerCall; E: Exception) => begin
    Failures.Increment;
  end;
end;

{ ---- answers by hand ---- }

procedure ByHand(S: THttp2Stream);
var
  path: string;
  p, n, i: Integer;
  body: string;
begin
  path := S.Header(':path');
  p := Pos('/', Copy(path, 2, 100));
  n := StrToInt(Copy(path, p + 2, 100));
  case Copy(path, 2, p - 1) of
    'http':
      begin
        S.SendHeaders(n, [H('content-type', 'text/html')]);
        S.Write('<html>', true);
      end;
    'reset':
      if n = H2RefusedStream then
      begin
        Handled.Increment;
        S.Cancel(n);
      end
      else if n = H2NoError then
        S.Cancel(n)
      else
      begin
        S.SendHeaders(200, [H('content-type', 'application/grpc')]);
        S.Write(#0#0#0#0#1);
        S.Cancel(n);
      end;
    'status':
      { a status that does not exist, or that HTTP does not agree with }
      S.SendHeaders(503, [H('grpc-status', IntToStr(n)), H('grpc-message', 'a%zz%41%')], true);
    'pieces':
      begin
        S.SendHeaders(200, [H('content-type', 'application/grpc+proto')]);
        body := #0#0#0#1#44 + Pattern(300, 1);
        i := 1;
        while i <= Length(body) do
        begin
          S.Write(Copy(body, i, n));
          i := i + n;
          Sleep(0);
        end;
        S.SendTrailers([H('grpc-status', '0')]);
      end;
    'cut':
      begin
        S.SendHeaders(200, [H('content-type', 'application/grpc')]);
        S.Write(Copy(#0#0#0#0#5'hello', 1, n));
        S.SendTrailers([H('grpc-status', '0')]);
      end;
    'flag':
      begin
        S.SendHeaders(200, [H('content-type', 'application/grpc')]);
        S.Write(Chr(n) + #0#0#0#0);
        S.SendTrailers([H('grpc-status', '0')]);
      end;
  end;
end;

{ takes two connections, reads a little, and hangs up }
function HangUp(L: TSocket): async;
var
  s: TSocket;
  i: Integer;
begin
  for i := 1 to 2 do
  begin
    s := NetAcceptDirect(L);
    NetReadSomeDirect(s, 100);
    Sleep(20);
    NetClose(s);
  end;
end;

{ ---- the clients ---- }

procedure Try_(C: TGrpcChannel; const What, Path, Request: string);
var
  s: string;
begin
  try
    s := C.Call(Path, Request);
    Writeln(What, ': ', Length(s), ' bytes ', s = Request);
  except
    on E: EGrpcError do
    begin
      s := E.Message;
      while Pos(#10, s) > 0 do
        s[Pos(#10, s)] := '|';
      Writeln(What, ': ', GrpcStatusName(E.Code), ' "', s, '"');
    end;
  end;
end;

procedure Statuses(C: TGrpcChannel);
var
  i: Integer;
  q: TInt32Value owned;
  a: TEmpty owned;
  s: TStatus owned;
begin
  q := TInt32Value.Create;
  a := TEmpty.Create;
  s := TStatus.Create;
  for i := 0 to 16 do
  begin
    q.Value := i;
    try
      C.Call('/t.T/Fail', q, a);
      Writeln('no error');
    except
      on E: EGrpcError do
      begin
        s.Clear;
        s.FromBytes(E.Details);
        Writeln(Ord(E.Code), ' ', GrpcStatusName(E.Code), ' ', Length(E.Message), ' ',
                (i = 0) or (E.Message = 'status ' + IntToStr(i) + ': 100% '#$C3#$A9#10'line 2'), ' ',
                s.Code, ' ', (i = 0) or (s.Details[0].Value = Copy(Pattern(8, i), 1, i mod 4)));
      end;
    end;
  end;
end;

function OneClient(C: TGrpcChannel; Port: Integer; Tls: Boolean; N: Integer): async;
var
  own: TGrpcChannel;
  q, a: TStringValue owned;
  i: Integer;
begin
  own := nil;
  if C = nil then
  begin
    if Tls then
      own := TGrpcChannel.CreateTls('127.0.0.1', Port, CliCfg)
    else
      own := TGrpcChannel.Create('127.0.0.1', Port);
    C := own;
  end;
  q := TStringValue.Create;
  a := TStringValue.Create;
  try
    for i := 1 to 10 do
    begin
      q.Value := 'client ' + IntToStr(N) + ' ' + IntToStr(i);
      C.Call('/t.T/Upper', q, a);
      if a.Value <> UpperCase(q.Value) + ' /t.T/Upper' then
        Writeln('wrong: ', a.Value);
      Handled.Increment;
    end;
  finally
    own.Free;
  end;
end;

function OnPool(C: TGrpcChannel; Port: Integer; Tls: Boolean; N: Integer): async;
begin
  await Pool.Run(OneClient(C, Port, Tls, N));
end;

procedure Many(C: TGrpcChannel; Port: Integer; Tls: Boolean; const What: string);
var
  i: Integer;
begin
  Handled.Store(0);
  scope
    for i := 1 to 40 do
      spawn OnPool(C, Port, Tls, i);
  end;
  Writeln(What, ': ', Handled.Load);
end;

{ requests that are not valid, without a channel }
procedure Raw(Port: Integer);
var
  c: THttp2Client;

  procedure Ask(const What, Method, Path: string; const Headers: array of THttp2Header;
                const Body: string);
  var
    a: THttp2Answer;
    t: THttp2Headers;
  begin
    a := c.Request(Method, Path, Headers, Body);
    t := a.Trailers;
    if Length(t) = 0 then
      t := a.Headers;
    Writeln(What, ': ', a.Status, ' ', Http2Value(a.Headers, 'content-type'), ' ',
            Length(a.Body), ' ', Http2Value(t, 'grpc-status'), ' "',
            Http2Value(t, 'grpc-message'), '" ', Http2Value(t, 'grpc-accept-encoding'));
  end;

const
  One = #0#0#0#0#1'x';
begin
  c := Wait(Http2Connect('127.0.0.1', Port));
  Ask('right', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc'), H('te', 'trailers')], One);
  Ask('+proto', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc+proto'), H('te', 'trailers')], One);
  Ask('GET', 'GET', '/t.T/Echo', [H('content-type', 'application/grpc'), H('te', 'trailers')], '');
  Ask('no type', 'POST', '/t.T/Echo', [H('te', 'trailers')], One);
  Ask('web', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc-web'), H('te', 'trailers')], One);
  Ask('no te', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc')], One);
  Ask('nothing', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc'), H('te', 'trailers')], '');
  Ask('two', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc'), H('te', 'trailers')], One + One);
  Ask('cut', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc'), H('te', 'trailers')], One + #0);
  Ask('snappy', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc'), H('te', 'trailers'),
      H('grpc-encoding', 'snappy')], #1#0#0#0#1'x');
  Ask('compression not said', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc'), H('te', 'trailers')],
      #1#0#0#0#1'x');
  Ask('4 GB', 'POST', '/t.T/Echo', [H('content-type', 'application/grpc'), H('te', 'trailers')],
      #0#255#255#255#255'x');
  Ask('not protobuf', 'POST', '/t.T/Upper', [H('content-type', 'application/grpc'), H('te', 'trailers')], One);
  c.Free;
end;

procedure Hands(Port: Integer);
const
  HttpStatuses: array[0..10] of Integer = (200, 204, 400, 401, 403, 404, 429, 500, 502, 503, 504);
var
  c: TGrpcChannel;
  i: Integer;
begin
  c := TGrpcChannel.Create('127.0.0.1', Port);
  for i := 0 to High(HttpStatuses) do
    Try_(c, 'http ' + IntToStr(HttpStatuses[i]), '/http/' + IntToStr(HttpStatuses[i]), '');
  for i := 0 to 13 do
    Try_(c, 'reset ' + IntToStr(i), '/reset/' + IntToStr(i), '');
  { it did nothing of it: it was asked once more }
  Handled.Store(0);
  Try_(c, 'refused', '/reset/7', '');
  Writeln('  asked: ', Handled.Load);
  Try_(c, 'status 0', '/status/0', '');
  Try_(c, 'status 5', '/status/5', '');
  Try_(c, 'status 17', '/status/17', '');
  Try_(c, 'pieces 1', '/pieces/1', Pattern(300, 1));
  Try_(c, 'pieces 4', '/pieces/4', Pattern(300, 1));
  Try_(c, 'pieces 5', '/pieces/5', Pattern(300, 1));
  Try_(c, 'pieces 304', '/pieces/304', Pattern(300, 1));
  Try_(c, 'cut 3', '/cut/3', '');
  Try_(c, 'cut 5', '/cut/5', '');
  Try_(c, 'cut 9', '/cut/9', '');
  Try_(c, 'flag 1', '/flag/1', '');
  Try_(c, 'flag 2', '/flag/2', '');
  c.Free;
end;

function CallHang(C: TGrpcChannel; const What: string): async;
begin
  Try_(C, What, '/t.T/Hang', '');
end;

{ how a call ends when something else does }
function Ends: async;
var
  l: TSocket;
  c: TGrpcChannel;
  port, i: Integer;
begin
  { the channel is freed }
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(Plain));
  Handled.Store(0);
  Release := TDone.Create;
  scope
    spawn CallHang(c, 'channel freed');
    await Release.Task;
    c.Free;
  end;
  while Handled.Load < 2 do        { (the handler was cancelled too) }
    Sleep(1);
  Release.Free;
  { nobody is there }
  l := NetListen(0, 5, false);
  port := NetBoundPort(l);
  NetClose(l);
  c := TGrpcChannel.Create('127.0.0.1', port);
  try
    c.Call('/t.T/Echo', '');
    Writeln('nobody: an answer');
  except
    on E: EGrpcError do
      Writeln('nobody: ', GrpcStatusName(E.Code), ' ',
              Pos('no connection to 127.0.0.1:' + IntToStr(port) + ': ', E.Message) > 0);
  end;
  c.Free;
  { it hangs up in the middle; the channel connects again for the next call }
  l := NetListen(0, 5, false);
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  scope
    spawn HangUp(l);
    for i := 1 to 2 do
      try
        c.Call('/t.T/Echo', 'x');
        Writeln('hangs up: an answer');
      except
        on E: EGrpcError do      { (the rest of its message is the system's) }
          Writeln('hangs up: ', GrpcStatusName(E.Code), ' ',
                  Pos('nethttp2: the connection ended', E.Message) = 1);
      end;
  end;
  detached Http2ServeAsync(l, procedure(S: THttp2Stream) => Server.Answer(S));
  Try_(c, 'and is there', '/t.T/Echo', 'x');
  c.Free;
end;

{ a server that takes one request on each connection, or a few }
function Goes(C: TGrpcChannel): async;
var
  i: Integer;
begin
  for i := 1 to 10 do
    if (C.Call('/t.T/Echo', IntToStr(i))) = IntToStr(i) then
      Failures.Increment;
end;

procedure GoAways;
var
  l: TSocket;
  c: TGrpcChannel;
begin
  l := NetListen(0, 64, false);
  detached Http2ServeAsync(l, procedure(S: THttp2Stream) => begin
    S.Connection.Shutdown;
    Server.Answer(S);
  end);
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  Failures.Store(0);
  Wait(Goes(c));
  Writeln('GOAWAY after each request: ', Failures.Load, ' of 10');
  c.Free;
end;

procedure Session(Port: Integer; Tls: Boolean);
var
  c: TGrpcChannel;
  size: Integer;
begin
  { larger than every window (encrypting is slow without -O2) }
  if Tls then
  begin
    size := 300000;
    c := TGrpcChannel.CreateTls('127.0.0.1', Port, CliCfg);
  end
  else
  begin
    size := 3000000;
    c := TGrpcChannel.Create('127.0.0.1', Port);
  end;
  Statuses(c);
  Try_(c, 'empty', '/t.T/Echo', '');
  Try_(c, 'large', '/t.T/Echo', Pattern(size, 1));
  if not Tls then
  begin
    Try_(c, 'at the limit', '/t.T/Echo', Pattern(GrpcDefaultMaxReceive, 2));
    Try_(c, 'over it', '/t.T/Echo', Pattern(GrpcDefaultMaxReceive + 1, 2));
  end;
  c.MaxReceiveBytes := 1000;
  Try_(c, 'at the client''s', '/t.T/Echo', Pattern(1000, 2));
  Try_(c, 'over it', '/t.T/Echo', Pattern(1001, 2));
  c.MaxReceiveBytes := GrpcDefaultMaxReceive;
  Failures.Store(0);
  Try_(c, 'crash', '/t.T/Crash', '0');
  Try_(c, 'crash', '/t.T/Crash', 'x');
  Writeln('told: ', Failures.Load);
  Try_(c, 'late', '/t.T/Late', '');
  Try_(c, 'twice', '/t.T/Twice', '');
  Try_(c, 'nothing', '/t.T/Nothing', '');
  Try_(c, 'not read', '/t.T/Refuse', Pattern(size, 1));
  Try_(c, 'unknown', '/t.T/Unknown', '');
  Try_(c, 'other case', '/t.t/Echo', '');
  Many(c, Port, Tls, 'one channel');
  Many(nil, Port, Tls, 'their own');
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
  secure, byhand_: TSocket;
  certPem, keyPem: string;
  before, after: Int64;
begin
  Handled := TCount.Create(0);
  Failures := TCount.Create(0);
  TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], certPem, keyPem);
  SrvCfg := TTlsServerConfig.Create;
  SrvCfg.LoadPem(certPem, keyPem);
  SrvCfg.AlpnProtocols := ['h2'];
  CliCfg := TTlsClientConfig.Create;
  CliCfg.InsecureSkipVerify := true;
  CliCfg.AlpnProtocols := ['h2'];
  Server := NewServer;
  Plain := NetListen(0, 128, false);
  secure := NetListen(0, 128, false);
  byhand_ := NetListen(0, 128, false);
  detached Server.Serve(Plain);
  detached Server.ServeTls(secure, SrvCfg);
  detached Http2ServeAsync(byhand_, @ByHand);
  Writeln('plain');
  Session(NetBoundPort(Plain), false);
  Writeln('TLS');
  Session(NetBoundPort(secure), true);
  Writeln('by hand');
  Raw(NetBoundPort(Plain));
  Hands(NetBoundPort(byhand_));
  Wait(Ends);
  GoAways;
  Many(nil, NetBoundPort(Plain), false, 'and');
  before := Settled(High(Int64));
  Many(nil, NetBoundPort(Plain), false, 'again');
  Many(nil, NetBoundPort(secure), true, 'again');
  after := Settled(before + 20000);
  if after - before > 20000 then
    Writeln('80 channels left ', after - before, ' bytes')
  else
    Writeln('80 channels left nothing');
end.
