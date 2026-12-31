(* netgrpc: deadlines. The time a call has goes with it (grpc-timeout), and
   both ends keep it: a handler that waits is cancelled, one that computes can
   ask, and one that calls others passes it on; a client stops waiting for the
   answer, for room to send, for room for its call, or for a server that says
   nothing. Values of grpc-timeout that are not valid.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/netgrpc-deadline.expected
*)
{$H+}
program netgrpc_deadline;
uses sysutils, threading, netasync, nethttp2, netgrpc;

type
  TCount = specialize TAtomic<Integer>;

var
  Server: TGrpcServer;
  Channel: TGrpcChannel;            { the server's own, to itself }
  Started, Ended: TCount;

{ ---- the server ---- }

procedure Hang(Call: TGrpcServerCall);
begin
  Started.Increment;
  try
    Sleep(60000);
  finally
    Ended.Increment;
  end;
end;

procedure Left(Call: TGrpcServerCall);
begin
  Call.Send(IntToStr(Call.TimeLeft));
end;

{ never waits }
procedure Compute(Call: TGrpcServerCall);
begin
  while not Call.Cancelled do ;
  Ended.Increment;
end;

{ asks the method that is named, in the time there is }
procedure Pass(Call: TGrpcServerCall);
begin
  Call.Send(Channel.Call(Call.ReceiveOnly, '', GrpcOptions(Call.TimeLeft)));
end;

{ ---- the clients ---- }

procedure Say(const What: string; C: TGrpcChannel; const Path, Request: string;
              const O: TGrpcOptions);
var
  t: Int64;
  s: string;
  ms: Integer;
begin
  t := GetTickCount64;
  try
    s := C.Call(Path, Request, O);
    ms := StrToIntDef(s, -2);
    if ms > 0 then
      Writeln(What, ': ', (ms <= O.TimeoutMs) and (ms > O.TimeoutMs - 30000))
    else
      Writeln(What, ': ', s);
  except
    on E: EGrpcError do
    begin
      t := GetTickCount64 - t;
      Writeln(What, ': ', GrpcStatusName(E.Code), ' "', E.Message, '" ',
              (t >= O.TimeoutMs - 1) and (t < 30000));
    end;
  end;
end;

{ requests with a timeout of any text, and nobody at this end who counts }
procedure Raw(Port: Integer);
var
  c: THttp2Client;

  procedure Ask(const Path, Timeout: string);
  var
    a: THttp2Answer;
    t: THttp2Headers;
  begin
    a := c.Request('POST', Path, [Http2Header('content-type', 'application/grpc'),
      Http2Header('te', 'trailers'), Http2Header('grpc-timeout', Timeout)], #0#0#0#0#0);
    t := a.Trailers;
    if Length(t) = 0 then
      t := a.Headers;
    Writeln('"', Timeout, '": ', Http2Value(t, 'grpc-status'), ' "', Http2Value(t, 'grpc-message'), '" ',
            StrToIntDef(Copy(a.Body, 6, 20), 0) > 0);
  end;

begin
  c := Wait(Http2Connect('127.0.0.1', Port));
  Ask('/d.D/Left', '1H');
  Ask('/d.D/Left', '99999999H');
  Ask('/d.D/Left', '5M');
  Ask('/d.D/Left', '00000300S');
  Ask('/d.D/Left', '99999999m');
  Ask('/d.D/Left', '99999999u');
  Ask('/d.D/Hang', '20m');
  Ask('/d.D/Hang', '20000u');
  Ask('/d.D/Hang', '1n');
  Ask('/d.D/Hang', '0S');
  Ask('/d.D/Hang', '1');
  Ask('/d.D/Hang', 'S');
  Ask('/d.D/Hang', '1s');
  Ask('/d.D/Hang', '-1S');
  Ask('/d.D/Hang', '1 S');
  Ask('/d.D/Hang', '100000000S');
  c.Free;
end;

{ A handler of such a call was cancelled, and has ended. (On a slow machine the
  time may be over before the handler has begun: with another call then.) }
procedure Reached(C: TGrpcChannel; const Path, Request: string; Ms: Integer);
var
  i: Integer;
begin
  while Ended.Load = 0 do
  begin
    i := 0;
    while (Ended.Load = 0) and (i < 1000) do
    begin
      Sleep(1);
      i := i + 1;
    end;
    if Ended.Load = 0 then
      try
        C.Call(Path, Request, GrpcOptions(Ms));
      except
        on E: EGrpcError do ;
      end;
  end;
  Ended.Store(0);
end;

procedure Codes;
const
  Some: array[0..6] of Integer = (0, 1, 5000, 99999999, 100000000, 100000001, MaxInt);
var
  i: Integer;
begin
  for i := 0 to High(Some) do
    Writeln(Some[i], ' ', GrpcEncodeTimeout(Some[i]), ' ', GrpcDecodeTimeout(GrpcEncodeTimeout(Some[i])));
end;

function Hold(C: TGrpcChannel): async;
begin
  Say('the first', C, '/d.D/Hang', '', GrpcOptions(2000));
end;

var
  l, silent, one: TSocket;
  c: TGrpcChannel;

{ the time is the whole call's, whatever happens meanwhile }
procedure Sending;
var
  k: TGrpcClientCall owned;
  s: string;
  i: Integer;
begin
  k := c.Open('/d.D/Hang', GrpcOptions(1000));
  Writeln('left: ', (k.TimeLeft > 0) and (k.TimeLeft <= 1000));
  try
    for i := 1 to 100000 do
      k.Send('some more that is not read, until there is no room for it');
    Writeln('all sent');
  except
    on E: EGrpcError do Writeln('Send: ', GrpcStatusName(E.Code), ' ', k.TimeLeft);
  end;
  try
    k.Receive(s);
    Writeln('received');
  except
    on E: EGrpcError do Writeln('Receive: ', GrpcStatusName(E.Code));
  end;
end;

function Rooms: async;
begin
  Started.Store(0);
  scope
    spawn Hold(c);
    while Started.Load = 0 do
      Sleep(1);
    Say('no room', c, '/d.D/Left', '', GrpcOptions(50));
  end;
end;

begin
  Started := TCount.Create(0);
  Ended := TCount.Create(0);
  Codes;
  Server := TGrpcServer.Create;
  Server.Add('/d.D/Hang', @Hang);
  Server.Add('/d.D/Left', @Left);
  Server.Add('/d.D/Compute', @Compute);
  Server.Add('/d.D/Pass', @Pass);
  l := NetListen(0, 128, false);
  detached Server.Serve(l);
  Channel := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  Say('none', c, '/d.D/Left', '', GrpcOptions(-1));
  Say('a minute', c, '/d.D/Left', '', GrpcOptions(60000));
  Say('passed on', c, '/d.D/Pass', '/d.D/Left', GrpcOptions(60000));
  Say('no time', c, '/d.D/Left', '', GrpcOptions(0));
  Say('waits', c, '/d.D/Hang', '', GrpcOptions(50));
  Reached(c, '/d.D/Hang', '', 100);
  Say('computes', c, '/d.D/Compute', '', GrpcOptions(50));
  Reached(c, '/d.D/Compute', '', 100);
  Say('passed on, waits', c, '/d.D/Pass', '/d.D/Hang', GrpcOptions(100));
  Reached(c, '/d.D/Pass', '/d.D/Hang', 200);
  Sending;
  Reached(c, '/d.D/Hang', '', 100);
  { the hook gives those without one a time }
  c.OnStart := procedure(const Path: string; var Options: TGrpcOptions) => begin
    if Options.TimeoutMs < 0 then
      Options.TimeoutMs := 50;
  end;
  Say('by the hook', c, '/d.D/Hang', '', GrpcOptions(-1));
  c.Free;
  { a server that says nothing }
  silent := NetListen(0, 5, false);
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(silent));
  Say('silence', c, '/d.D/Left', '', GrpcOptions(100));
  c.Free;
  Raw(NetBoundPort(l));
  { one that takes one call at a time }
  Http2Settings.MaxConcurrentStreams := 1;
  one := NetListen(0, 5, false);
  detached Server.Serve(one);
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(one));
  Say('alone', c, '/d.D/Left', '', GrpcOptions(-1));   { (its SETTINGS came) }
  Wait(Rooms);
  c.Free;
end.
