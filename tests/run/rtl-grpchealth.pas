(* grpchealth: the health service. Check, List and Watch, for the server and
   for services; a watcher sees each change, also of a service that was not
   there yet; one that goes away; 20 watchers at once.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/rtl-grpchealth.expected
*)
{$H+}
{$heapstats on}
program rtl_grpchealth;
uses sysutils, threading, netasync, netgrpc, grpchealth, grpc_health_v1_health_pb;

type
  TCount = specialize TAtomic<Integer>;

var
  H: TGrpcHealth;
  Client: THealthClient;
  Seen, Ended: TCount;

procedure Ask(const Service: string);
var
  q: THealthCheckRequest owned;
  a: THealthCheckResponse owned;
begin
  q := THealthCheckRequest.Create;
  a := THealthCheckResponse.Create;
  q.Service := Service;
  try
    Client.Check(q, a);
    Writeln('"', Service, '": ', a.Status);
  except
    on E: EGrpcError do Writeln('"', Service, '": ', GrpcStatusName(E.Code), ' ', E.Message);
  end;
end;

procedure All;
var
  q: THealthListRequest owned;
  a: THealthListResponse owned;
  i: Integer;
begin
  q := THealthListRequest.Create;
  a := THealthListResponse.Create;
  try
    Client.List(q, a);
    for i := 0 to High(a.Statuses) do
      Writeln('  "', a.Statuses[i].Key, '": ', a.Statuses[i].Value.Status);
  except
    on E: EGrpcError do Writeln('  ', GrpcStatusName(E.Code), ' ', E.Message);
  end;
end;

{ the statuses, until there were N }
function Watch(const Service: string; N: Integer; Quiet: Boolean): async;
var
  q: THealthCheckRequest owned;
  a: THealthCheckResponse owned;
  s: THealth_WatchClientStream owned;
  i: Integer;
begin
  q := THealthCheckRequest.Create;
  a := THealthCheckResponse.Create;
  q.Service := Service;
  s := Client.Watch(q);
  for i := 1 to N do
    if s.Receive(a) then
    begin
      if not Quiet then
        Writeln('watched "', Service, '": ', a.Status);
      Seen.Increment;
    end;
  s := nil;
  Ended.Increment;
end;

procedure Await_(C: TCount; N: Integer);
begin
  while C.Load < N do
    Sleep(1);
end;

function Watches: async;
var
  i: Integer;
begin
  scope
    spawn Watch('later', 4, false);
    Await_(Seen, 1);
    H.SetStatus('other', true);        { (not its business) }
    H.SetStatus('later', false);
    Await_(Seen, 2);
    H.SetStatus('later', false);       { (no change) }
    H.SetStatus('later', true);
    Await_(Seen, 3);
    H.SetAll(false);
    Await_(Ended, 1);
  end;
  Seen.Store(0);
  Ended.Store(0);
  H.SetAll(true);
  scope
    for i := 1 to 20 do
      spawn Watch('', 2, true);
    Await_(Seen, 20);
    H.SetStatus('', false);
    Await_(Ended, 20);
  end;
  Writeln('20 watchers: ', Seen.Load);
end;

var
  l: TSocket;
  server: TGrpcServer;
  c: TGrpcChannel;
  i: Integer;
begin
  Seen := TCount.Create(0);
  Ended := TCount.Create(0);
  server := TGrpcServer.Create;
  H := TGrpcHealth.Create;
  H.Register(server);
  H.SetStatus('a.A', true);
  H.SetStatus('b.B', false);
  l := NetListen(0, 20, false);
  detached server.Serve(l);
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  Client := THealthClient.Create(c);
  Writeln(Health_Service);
  Ask('');
  Ask('a.A');
  Ask('b.B');
  Ask('c.C');
  All;
  Wait(Watches);
  Ask('');
  for i := 1 to 100 do
    H.SetStatus('many ' + IntToStr(i), true);
  All;
  Client.Free;
  c.Free;
end.
