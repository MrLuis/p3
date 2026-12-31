{ The service of every.proto, as p3proto writes it (p3proto-services.test):
  each kind of method, one that is not overridden, errors, options, and that
  a call's end reaches the method. }
{$H+}
{$heapstats on}
program serve;
uses sysutils, threading, netasync, netgrpc, every_pb, google_protobuf_empty_pb;

type
  TCount = specialize TAtomic<Integer>;

  TMine = class(TGreeterServer)
    function Hello(ACall: TGrpcServerCall; ARequest: TScalars;
                   AReply: google_protobuf_empty_pb.TEmpty): async; override;
    function Up(AStream: TGreeter_UpServerStream; AReply: every_pb.TEmpty): async; override;
    function Down(AStream: TGreeter_DownServerStream; ARequest: TScalars): async; override;
  end;

var
  Ended, Inside, Early: TCount;

function TMine.Hello(ACall: TGrpcServerCall; ARequest: TScalars;
                     AReply: google_protobuf_empty_pb.TEmpty): async;
var
  t: Int64;
begin
  if ARequest.AString = 'wait' then
  begin
    Inside.Increment;
    try
      Sleep(60000);
    finally
      { it takes its time to leave, and uses its messages meanwhile }
      t := GetTickCount64 + 50;
      while GetTickCount64 < t do
        if ARequest.AString <> 'wait' then
          Early.Increment;
      Inside.Decrement;
      Ended.Increment;
    end;
  end;
  if ARequest.AString = 'fail' then
    raise EGrpcError.Create(gsAborted, 'as asked');
  if ARequest.AString = 'crash' then
    raise Exception.Create('secret');
  ACall.SetTrailer('x-got', ARequest.AString + ACall.Metadata('x-a'));
end;

function TMine.Up(AStream: TGreeter_UpServerStream; AReply: every_pb.TEmpty): async;
var
  q: TScalars owned;
  n: Integer;
begin
  q := TScalars.Create;
  n := 0;
  while AStream.Receive(q) do
    n := n + q.AnInt32;
  AStream.Call.SetTrailer('x-sum', IntToStr(n));
end;

function TMine.Down(AStream: TGreeter_DownServerStream; ARequest: TScalars): async;
var
  a: TChoice owned;
  i: Integer;
begin
  a := TChoice.Create;
  try
    i := 0;
    while i <> ARequest.AnInt32 do
    begin
      i := i + 1;
      a.Number := i;
      AStream.Send(a);
    end;
  finally
    Ended.Increment;
  end;
end;

{ a call is over when its method has left, not before }
procedure Watch(Call: TGrpcServerCall; Next: TGrpcHandler);
begin
  try
    Next(Call);
  finally
    if Inside.Load <> 0 then
      Early.Increment;
  end;
end;

procedure Calls(C: TGrpcChannel);
var
  client: TGreeterClient;
  q: TScalars owned;
  a: google_protobuf_empty_pb.TEmpty owned;
  e: every_pb.TEmpty owned;
  one: TChoice owned;
  up: TGreeter_UpClientStream owned;
  down: TGreeter_DownClientStream owned;
  both: TGreeter_BothClientStream owned;
  s: Tstream owned;
  o: TGrpcOptions;
  n, i: Integer;

  procedure Hello(const What: string; const O: TGrpcOptions);
  begin
    q.AString := What;
    try
      client.Hello(q, a, O);
      Writeln(What, ': OK');
    except
      on E: EGrpcError do Writeln(What, ': ', GrpcStatusName(E.Code), ' ', E.Message);
    end;
  end;

begin
  client := TGreeterClient.Create(C);
  Writeln(Greeter_Service, ' ', client.Channel = C);
  q := TScalars.Create;
  a := google_protobuf_empty_pb.TEmpty.Create;
  client.Hello(q, a);
  o := GrpcOptions(-1);
  Hello('fail', o);
  Hello('crash', o);
  o.TimeoutMs := 50;
  Hello('wait', o);
  { (on a slow machine the time may be over before the method has begun) }
  n := 0;
  while Ended.Load < 1 do
  begin
    Sleep(1);
    n := n + 1;
    if n mod 1000 = 0 then
      try
        client.Hello(q, a, o);
      except
        on E: EGrpcError do ;
      end;
  end;
  Ended.Store(1);
  Writeln('over before the method had left: ', Early.Load);
  { a stream of requests }
  up := client.Up;
  for i := 1 to 100 do
  begin
    q.AnInt32 := i;
    up.Send(q);
  end;
  up.CloseSend;
  e := every_pb.TEmpty.Create;
  up.ReceiveOnly(e);
  Writeln('up: ', up.Call.Trailer('x-sum'));
  { of answers }
  one := TChoice.Create;
  q.AnInt32 := 100;
  down := client.Down(q);
  n := 0;
  while down.Receive(one) do
    n := n + Integer(one.Number);
  Writeln('down: ', n);
  while Ended.Load < 2 do
    Sleep(1);
  { which goes on until nobody listens }
  q.AnInt32 := -1;
  down := client.Down(q, GrpcOptions(60000));
  down.Receive(one);
  Writeln('left: ', down.Call.TimeLeft > 0);
  down := nil;
  while Ended.Load < 3 do
    Sleep(1);
  { not overridden }
  both := client.Both;
  s := Tstream.Create;
  both.CloseSend;
  try
    Writeln(both.Receive(s));
  except
    on E: EGrpcError do Writeln('both: ', GrpcStatusName(E.Code), ' ', E.Message);
  end;
  both := nil;
  client.Free;
end;

var
  l: TSocket;
  server: TGrpcServer;
  mine: TMine;
  c: TGrpcChannel;
begin
  Ended := TCount.Create(0);
  Inside := TCount.Create(0);
  Early := TCount.Create(0);
  mine := TMine.Create;
  server := TGrpcServer.Create;
  server.Around := @Watch;
  mine.Register(server);
  try
    mine.Register(server);
  except
    on E: EGrpcError do Writeln(E.Message);
  end;
  l := NetListen(0, 20, false);
  detached server.Serve(l);
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  Calls(c);
  c.Free;
end.
