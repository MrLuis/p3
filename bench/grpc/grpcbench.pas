(* gRPC over loopback, server and client in one process: the figures are of
   both ends together. And protobuf against JSON (unit json, with the readers
   and writers of its generator), for the same data.

   README.md has how to build it. An argument: the seconds for each figure. *)
{$H+}
{$modeswitch advancedrecords}
program grpcbench;
uses sysutils, threading, netasync, json, netgrpc, bench_pb;

type
  TCount = specialize TAtomic<Int64>;

  TBench = class(TBenchServer)
    function Echo(ACall: TGrpcServerCall; ARequest: TOrder; AReply: TOrder): async; override;
    function Down(AStream: TBench_DownServerStream; ARequest: TChunk): async; override;
    function Up(AStream: TBench_UpServerStream; AReply: TChunk): async; override;
  end;

  [Json]
  TJsonLine = partial record
    Item: string;
    Count: Integer;
    Price: Int64;
    Weight: Double;
  end;
  [Json]
  TJsonOrder = partial record
    Id: Int64;
    Customer: string;
    Lines: array of TJsonLine;
    Tags: array of Integer;
    Paid: Boolean;
  end;

const
  ChunkSize = 65536;

var
  Done, Ready: TCount;
  Until_: TCount;                   { 0: not all are ready yet }

function TBench.Echo(ACall: TGrpcServerCall; ARequest: TOrder; AReply: TOrder): async;
begin
  AReply.Id := ARequest.Id;
  AReply.Customer := ARequest.Customer;
end;

function TBench.Down(AStream: TBench_DownServerStream; ARequest: TChunk): async;
begin
  while true do                     { until the client goes }
    AStream.Send(ARequest);
end;

function TBench.Up(AStream: TBench_UpServerStream; AReply: TChunk): async;
var
  q: TChunk owned;
begin
  q := TChunk.Create;
  while AStream.Receive(q) do ;
end;

function Calls(Client: TBenchClient): async;
var
  q, a: TOrder owned;
begin
  q := TOrder.Create;
  a := TOrder.Create;
  q.Id := 42;
  q.Customer := 'Ada';
  Ready.Increment;
  while Until_.Load = 0 do
    Sleep(1);
  while GetTickCount64 < Until_.Load do
  begin
    Client.Echo(q, a);
    Done.Increment;
  end;
end;

function Unary(Client: TBenchClient; AtOnce, Ms: Integer): async Int64;
var
  i: Integer;
  t: Int64;
begin
  Done.Store(0);
  Ready.Store(0);
  Until_.Store(0);
  t := 0;
  scope
    for i := 1 to AtOnce do
      spawn Calls(Client);
    while Ready.Load < AtOnce do
      Sleep(1);
    t := GetTickCount64;
    Until_.Store(t + Ms);
  end;
  Result := Done.Load * 1000 div (GetTickCount64 - t);
end;

{ MB a second }
function Stream(Client: TBenchClient; Up: Boolean; Ms: Integer): async Int64;
var
  c, last: TChunk owned;
  d: TBench_DownClientStream owned;
  u: TBench_UpClientStream owned;
  t, n: Int64;
begin
  c := TChunk.Create;
  last := TChunk.Create;
  SetLength(c.Data, ChunkSize);
  FillChar(c.Data[1], ChunkSize, 'x');
  n := 0;
  t := GetTickCount64;
  if Up then
  begin
    u := Client.Up;
    while GetTickCount64 < t + Ms do
    begin
      u.Send(c);
      n := n + 1;
    end;
    u.CloseSend;
    u.ReceiveOnly(last);
  end
  else
  begin
    d := Client.Down(c);
    while GetTickCount64 < t + Ms do
    begin
      d.Receive(c);
      n := n + 1;
    end;
    d := nil;
  end;
  Result := n * ChunkSize div 1000 div (GetTickCount64 - t);
end;

procedure Formats(Ms: Integer);
var
  o, p: TOrder owned;
  j, k: TJsonOrder;
  i: Integer;
  s: string;
  n, t: Int64;

  procedure Say(const What: string; Size: Integer);
  begin
    t := GetTickCount64 - t;
    Writeln(What:18, Size:8, ' bytes', n * 1000 div t:10, ' a second', n * Size div 1000 div t:7, ' MB/s');
  end;

begin
  o := TOrder.Create;
  p := TOrder.Create;
  o.Id := 1234567;
  o.Customer := 'Ada Lovelace';
  o.Paid := true;
  SetLength(o.Lines, 50);
  SetLength(j.Lines, 50);
  SetLength(o.Tags, 100);
  SetLength(j.Tags, 100);
  j.Id := o.Id;
  j.Customer := o.Customer;
  j.Paid := true;
  for i := 0 to 49 do
  begin
    o.Lines[i] := TLine.Create;
    o.Lines[i].Item := 'item number ' + IntToStr(i);
    o.Lines[i].Count := i * 3;
    o.Lines[i].Price := 1999 * Int64(i);
    o.Lines[i].Weight := i / 7;
    j.Lines[i].Item := o.Lines[i].Item;
    j.Lines[i].Count := i * 3;
    j.Lines[i].Price := 1999 * Int64(i);
    j.Lines[i].Weight := i / 7;
  end;
  for i := 0 to 99 do
  begin
    o.Tags[i] := i * 37;
    j.Tags[i] := i * 37;
  end;
  n := 0;
  t := GetTickCount64;
  while GetTickCount64 < t + Ms do
  begin
    for i := 1 to 100 do
      s := o.ToBytes;
    n := n + 100;
  end;
  Say('protobuf writes', Length(s));
  n := 0;
  t := GetTickCount64;
  while GetTickCount64 < t + Ms do
  begin
    for i := 1 to 100 do
      p.FromBytes(s);
    n := n + 100;
  end;
  Say('reads', Length(s));
  if p.ToBytes <> s then
    Writeln('not the same');
  n := 0;
  t := GetTickCount64;
  while GetTickCount64 < t + Ms do
  begin
    for i := 1 to 100 do
      s := j.ToJson;
    n := n + 100;
  end;
  Say('json writes', Length(s));
  n := 0;
  t := GetTickCount64;
  while GetTickCount64 < t + Ms do
  begin
    for i := 1 to 100 do
      k := TJsonOrder.FromJson(s);
    n := n + 100;
  end;
  Say('reads', Length(s));
  if k.ToJson <> s then
    Writeln('not the same');
end;

function All(Port, Ms: Integer): async;
var
  channel: TGrpcChannel;
  client: TBenchClient;
  n: Integer;
begin
  channel := TGrpcChannel.Create('127.0.0.1', Port);
  client := TBenchClient.Create(channel);
  for n in [1, 10, 100] do
    Writeln('unary calls a second, ', n:3, ' at once: ', await Unary(client, n, Ms));
  Writeln('a stream from the server, 64 kB messages: ', await Stream(client, false, Ms), ' MB/s');
  Writeln('a stream to the server:                   ', await Stream(client, true, Ms), ' MB/s');
  client.Free;
  channel.Free;
end;

var
  l: TSocket;
  server: TGrpcServer;
  bench: TBench;
  ms: Integer;
begin
  ms := StrToIntDef(ParamStr(1), 2) * 1000;
  Done := TCount.Create(0);
  Ready := TCount.Create(0);
  Until_ := TCount.Create(0);
  server := TGrpcServer.Create;
  bench := TBench.Create;
  bench.Register(server);
  l := NetListen(0, 128, false);
  detached server.Serve(l);
  Wait(All(NetBoundPort(l), ms));
  Formats(ms);
end.
