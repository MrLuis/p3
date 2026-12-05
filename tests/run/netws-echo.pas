{ netws on both engines, with its own client: text and binary messages of
  every frame length form (7, 16 and 64 bits), UTF-8 text, pings, the
  chosen subprotocol, the closing handshake from the client and from the
  server, 40 clients at once, and the answers to requests that are not a
  WebSocket handshake (404, 400, 426).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/netws-echo.expected
}
{$H+}
program netws_echo;
uses sysutils, threading, netasync, netloop, netrouter, nethttp, netws;

type
  TCount = specialize TAtomic<Integer>;

var
  Opened, ClosedOk: TCount;

function Pattern(n: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, n);
  for i := 1 to n do
    Result[i] := Chr(i mod 251);
end;

procedure Echo(Port: Integer; const Name: string);
var
  ws: TWebSocket;
  m: TWsMessage;
  sizes: array[0..7] of Integer = (0, 1, 125, 126, 65535, 65536, 70000, 300000);
  i: Integer;
  ok: Boolean;
begin
  ws := Wait(WsConnect('ws://127.0.0.1:' + IntToStr(Port) + '/echo', 'chat, superchat'));
  Writeln(Name, ': subprotocol "', ws.Subprotocol, '"');
  ws.SendText('héllo, wörld');
  ok := ws.Receive(m);
  Writeln(Name, ': text ', ok, ' ', m.Binary, ' ', m.Data);
  for i := 0 to High(sizes) do
  begin
    ws.SendBinary(Pattern(sizes[i]));
    ok := ws.Receive(m);
    Writeln(Name, ': binary ', sizes[i], ' ', ok and m.Binary and (m.Data = Pattern(sizes[i])));
  end;
  ws.Ping('ping data');
  ws.SendText('after a ping');
  ok := ws.Receive(m);
  Writeln(Name, ': ', ok, ' ', m.Data);
  ws.Close(WsNormal, 'client done');
  ok := ws.Receive(m);
  Writeln(Name, ': closed ', not ok, ', the server answered ', ws.CloseCode);
  ws.Free;
end;

procedure ServerCloses(Port: Integer; const Name: string);
var
  ws: TWebSocket;
  m: TWsMessage;
  ok: Boolean;
begin
  ws := Wait(WsConnect('ws://127.0.0.1:' + IntToStr(Port) + '/bye'));
  ws.SendText('anything');
  ok := ws.Receive(m);
  Writeln(Name, ': server closed: ', not ok, ' ', ws.CloseCode, ' "', ws.CloseReason, '"');
  ws.Free;
end;

function Many(Port: Integer; K: Integer): async Integer;
var
  ws: TWebSocket;
  m: TWsMessage;
  i: Integer;
begin
  Result := 0;
  ws := await WsConnect('ws://127.0.0.1:' + IntToStr(Port) + '/echo');
  for i := 1 to 5 do
  begin
    ws.SendText(IntToStr(K) + '/' + IntToStr(i));
    if ws.Receive(m) and (m.Data = IntToStr(K) + '/' + IntToStr(i)) then
      Result := Result + 1;
  end;
  ws.Close;
  ws.Receive(m);
  ws.Free;
end;

procedure Crowd(Port: Integer; const Name: string);
var
  tasks: array[0..39] of async Integer;
  i, total: Integer;
begin
  for i := 0 to High(tasks) do
    tasks[i] := Pool.Run(Many(Port, i));
  total := 0;
  for i := 0 to High(tasks) do
    total := total + Wait(tasks[i]);
  Writeln(Name, ': 40 clients, ', total, ' of 200 messages echoed');
end;

{ a raw request: the status line of the answer }
function Status(Port: Integer; const Head: string): string;
var
  s: TSocket;
  req, answer: string;
  buf: array[0..4095] of AnsiChar;
  n: LongInt;
begin
  s := Wait(NetConnect('127.0.0.1', Port));
  req := 'GET /echo HTTP/1.1'#13#10'Host: x'#13#10 + Head + #13#10;
  Wait(NetSendPtr(s, @req[1], Length(req)));
  n := Wait(NetReadInto(s, @buf[0], SizeOf(buf)));
  NetClose(s);
  SetLength(answer, n);
  if n > 0 then
    Move(buf[0], answer[1], n);
  Result := Copy(answer, 1, Pos(#13#10, answer) - 1);
  if Pos('Sec-WebSocket-Version: 13', answer) > 0 then
    Result := Result + ' (Sec-WebSocket-Version: 13)';
end;

procedure Refusals(Port: Integer; const Name: string);
begin
  Writeln(Name, ': plain GET: ', Status(Port, 'Connection: close'#13#10));
  Writeln(Name, ': no key: ', Status(Port, 'Upgrade: websocket'#13#10'Connection: Upgrade'#13#10 +
    'Sec-WebSocket-Version: 13'#13#10));
  Writeln(Name, ': version 8: ', Status(Port, 'Upgrade: websocket'#13#10'Connection: Upgrade'#13#10 +
    'Sec-WebSocket-Version: 8'#13#10'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=='#13#10));
  try
    Wait(WsConnect('ws://127.0.0.1:' + IntToStr(Port) + '/nowhere'));
  except
    on E: EWsError do Writeln(Name, ': ', E.Message);
  end;
end;

procedure Session(Ws: TWebSocket);
var
  m: TWsMessage;
begin
  Opened.Increment;
  while Ws.Receive(m) do
    Ws.Send(m);
  if Ws.CloseCode = WsNormal then
    ClosedOk.Increment;
end;

procedure Bye(Ws: TWebSocket);
var
  m: TWsMessage;
begin
  if Ws.Receive(m) then
    Ws.Close(4000, 'server says bye');
  while Ws.Receive(m) do ;
end;

{ the loop engine's clients: in a pool task, while the server's loop runs
  on the main thread (a loop run in a pool task would keep its thread from
  the pool's other tasks) }
function LoopClients(Srv: TNetLoopServer): async;
begin
  try
    Echo(Srv.BoundPort, 'loop');
    ServerCloses(Srv.BoundPort, 'loop');
    Crowd(Srv.BoundPort, 'loop');
    Refusals(Srv.BoundPort, 'loop');
  finally
    Srv.Stop;
  end;
end;

var
  r: THttpRouter;
  srv: TNetLoopServer;
  clients: async;
  opt: TNetListenOpts;
  lst: TSocket;
  ev, evBye: TWsEvents;
begin
  Opened := TCount.Create(0);
  ClosedOk := TCount.Create(0);

  { the async engine }
  r := THttpRouter.Create;
  r.Get('/echo', procedure(C: THttpContext; R: TRouteContext) => WsAccept(C, @Session, 'superchat'));
  r.Get('/bye', procedure(C: THttpContext; R: TRouteContext) => WsAccept(C, @Bye));
  opt.ReuseAddr := true;
  opt.ReusePort := false;
  lst := NetListenTo('127.0.0.1', 0, 128, opt);
  detached HttpServeAsync(lst, RouterHandler(r));
  Echo(NetBoundPort(lst), 'async');
  ServerCloses(NetBoundPort(lst), 'async');
  Crowd(NetBoundPort(lst), 'async');
  Refusals(NetBoundPort(lst), 'async');

  { the loop engine }
  ev.OnOpen := procedure(Ws: TWebSocket) => Opened.Increment;
  ev.OnMessage := procedure(Ws: TWebSocket; const M: TWsMessage) => Ws.Send(M);
  ev.OnClose := procedure(Ws: TWebSocket; Code: Integer; const Reason: string) => begin
    if Code = WsNormal then
      ClosedOk.Increment;
  end;
  evBye.OnMessage := procedure(Ws: TWebSocket; const M: TWsMessage) => Ws.Close(4000, 'server says bye');
  r := THttpRouter.Create;
  r.Get('/echo', procedure(C: THttpContext; R: TRouteContext) => WsAcceptLoop(C, ev, 'superchat'));
  r.Get('/bye', procedure(C: THttpContext; R: TRouteContext) => WsAcceptLoop(C, evBye));
  srv := TNetLoopServer.Create(2);
  srv.Listen('127.0.0.1', 0);
  HttpServeLoop(srv, RouterHandler(r));
  clients := Pool.Run(LoopClients(srv));
  srv.Run;
  Wait(clients);

  Writeln('sessions opened: ', Opened.Load, ', closed with 1000: ', ClosedOk.Load);
end.
