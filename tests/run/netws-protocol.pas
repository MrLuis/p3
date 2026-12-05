{ netws's protocol rules (RFC 6455), on frames written by hand: the reader
  on both sides (a server's needs masked frames, a client's unmasked ones),
  fragments with control frames between them, every refusal and its close
  code, the length forms and WsLimits, close codes and reasons, UTF-8; the
  handshake's key; then both engines answering bad frames with the close
  code and ending the connection.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/netws-protocol.expected
}
{$H+}
program netws_protocol;
uses sysutils, threading, netasync, netloop, netrouter, nethttp, netws;

const
  M4 = #1#2#3#4;

{ a frame with FIN and RSV bits and opcode as given }
function F(B0: Integer; const Payload, Mask: string): string;
begin
  Result := WsFrame(B0 and $0F, Payload, Mask);
  Result[1] := Chr(B0);
end;

function Show(const S: string): string;
var
  i: Integer;
begin
  Result := '';
  for i := 1 to Length(S) do
    if (S[i] >= ' ') and (S[i] < #127) then
      Result := Result + S[i]
    else
      Result := Result + '\x' + IntToHex(Ord(S[i]), 2);
end;

{ feeds Bytes to a reader (server side unless Client) and prints its events }
procedure Feed(const Name, Bytes: string; Client: Boolean = false);
var
  rd: TWsReader;
  off, used, code: Integer;
  kind: TWsEventKind;
  data, line: string;
begin
  rd.Init(not Client);
  off := 0;
  line := '';
  while off < Length(Bytes) do
  begin
    if not rd.Next(PAnsiChar(Bytes) + off, Length(Bytes) - off, used, kind, data, code) then
    begin
      line := line + ' [incomplete]';
      break;
    end;
    off := off + used;
    case kind of
      weNone: line := line + ' fragment';
      weMessage:
        if rd.MsgBinary then
          line := line + ' binary(' + IntToStr(Length(data)) + ')'
        else
          line := line + ' text "' + Show(data) + '"';
      wePing: line := line + ' ping "' + Show(data) + '"';
      wePong: line := line + ' pong "' + Show(data) + '"';
      weClose: line := line + ' close ' + IntToStr(code) + ' "' + Show(data) + '"';
      weError:
        begin
          line := line + ' ERROR ' + IntToStr(code) + ' (' + data + ')';
          break;
        end;
    end;
  end;
  Writeln(Name, ':', line);
end;

function Pattern(n: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, n);
  for i := 1 to n do
    Result[i] := Chr(i mod 256);
end;

{ ---- the engines: a raw client sends Frames after the handshake; what the
  server sent back, then whether it closed the connection ---- }

function Raw(Port: Integer; const Frames: string): string;
var
  s: TSocket;
  req, got, ending: string;
  buf: array[0..65535] of AnsiChar;
  n, e, off, used, code: Integer;
  rd: TWsReader;
  kind: TWsEventKind;
  data: string;
begin
  s := Wait(NetConnect('127.0.0.1', Port));
  req := 'GET /ws HTTP/1.1'#13#10'Host: x'#13#10'Upgrade: websocket'#13#10 +
         'Connection: Upgrade'#13#10'Sec-WebSocket-Version: 13'#13#10 +
         'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ=='#13#10#13#10 + Frames;
  Wait(NetSendPtr(s, @req[1], Length(req)));
  got := '';
  ending := ' | closed';
  repeat
    try
      n := Wait(NetReadInto(s, @buf[0], SizeOf(buf)));
    except
      on ENetError do
      begin
        n := 0;
        ending := ' | reset';
      end;
    end;
    if n > 0 then
    begin
      SetLength(got, Length(got) + n);
      Move(buf[0], got[Length(got) - n + 1], n);
    end;
  until n <= 0;                        { the server ends the connection }
  NetClose(s);
  e := Pos(#13#10#13#10, got);
  Result := Copy(got, 1, Pos(#13#10, got) - 1) + ' |';
  rd.Init(false);
  off := e + 3;
  while off < Length(got) do
  begin
    if not rd.Next(PAnsiChar(got) + off, Length(got) - off, used, kind, data, code) then
      break;
    off := off + used;
    case kind of
      weMessage: Result := Result + ' text "' + Show(data) + '"';
      wePong: Result := Result + ' pong "' + Show(data) + '"';
      weClose: Result := Result + ' close ' + IntToStr(code);
    end;
  end;
  Result := Result + ending;
end;

procedure Engine(Port: Integer; const Name: string);
begin
  Writeln(Name, ' text, then a close: ', Raw(Port, F($81, 'hi', M4) + F($88, #3#232, M4)));
  Writeln(Name, ' ping, then a close: ', Raw(Port, F($89, 'p?', M4) + F($88, #3#232, M4)));
  Writeln(Name, ' unmasked frame: ', Raw(Port, F($81, 'hi', '')));
  Writeln(Name, ' bad UTF-8: ', Raw(Port, F($81, #$C3#$28, M4)));
  Writeln(Name, ' reserved bit: ', Raw(Port, F($C1, 'x', M4)));
  Writeln(Name, ' opcode 3: ', Raw(Port, F($83, 'x', M4)));
  { (the header is enough to refuse it: no payload left unread, which would
    make the close a reset) }
  Writeln(Name, ' too big: ', Raw(Port, Copy(F($82, Pattern(70000), M4), 1, 14)));
  Writeln(Name, ' close without a code: ', Raw(Port, F($88, '', M4)));
end;

{ (the loop engine's client runs in a pool task while the loop runs on the
  main thread) }
function LoopClient(Srv: TNetLoopServer): async;
begin
  try
    Engine(Srv.BoundPort, 'loop ');
  finally
    Srv.Stop;
  end;
end;

var
  r: THttpRouter;
  ev: TWsEvents;
  srv: TNetLoopServer;
  opt: TNetListenOpts;
  lst: TSocket;
  clients: async;
begin
  { the handshake's example key (RFC 6455, section 1.3) }
  Writeln('accept key: ', WsAcceptKey('dGhlIHNhbXBsZSBub25jZQ=='));
  { UTF-8 }
  Writeln('utf-8: ', WsValidUtf8(''), WsValidUtf8('plain'), WsValidUtf8('h'#$C3#$A9'llo'),
    WsValidUtf8(#$F0#$9F#$98#$80), ' / ', WsValidUtf8(#$C0#$AF), WsValidUtf8(#$ED#$A0#$80),
    WsValidUtf8(#$F4#$90#$80#$80), WsValidUtf8(#$E2#$82), WsValidUtf8(#$80), WsValidUtf8(#$FF));
  { the length forms }
  Writeln('frame sizes: ', Length(WsFrame(1, Pattern(125), '')), ' ', Length(WsFrame(1, Pattern(126), '')),
    ' ', Length(WsFrame(2, Pattern(65535), '')), ' ', Length(WsFrame(2, Pattern(65536), '')),
    ' ', Length(WsFrame(2, Pattern(10), M4)));

  Feed('text', F($81, 'hello', M4));
  Feed('two in one buffer', F($81, 'a', M4) + F($82, Pattern(300), M4));
  Feed('fragments, a ping between', F($01, 'frag', M4) + F($89, 'p', M4) + F($00, 'men', M4) +
    F($80, 'ted', M4));
  Feed('binary 70000', F($82, Pattern(70000), M4));
  Feed('cut short', Copy(F($81, 'hello', M4), 1, 8));
  Feed('header cut short', Copy(F($82, Pattern(70000), M4), 1, 5));
  Feed('close 1000 with reason', F($88, #3#232'done', M4));
  Feed('close without payload', F($88, '', M4));
  Feed('pong', F($8A, 'po', M4));
  Feed('client side, unmasked', F($81, 'from server', ''), true);
  Feed('a UTF-8 character across fragments', F($01, 'caf'#$C3, M4) + F($80, #$A9, M4));
  { refusals }
  Feed('unmasked to a server', F($81, 'x', ''));
  Feed('masked to a client', F($81, 'x', M4), true);
  Feed('RSV1', F($C1, 'x', M4));
  Feed('RSV3', F($91, 'x', M4));
  Feed('opcode 3', F($83, 'x', M4));
  Feed('opcode 11', F($8B, 'x', M4));
  Feed('fragmented ping', F($09, 'x', M4));
  Feed('ping of 126', F($89, Pattern(126), M4));
  Feed('continuation first', F($80, 'x', M4));
  Feed('new message inside one', F($01, 'a', M4) + F($81, 'b', M4));
  Feed('bad UTF-8', F($81, #$C3#$28, M4));
  Feed('surrogate', F($81, #$ED#$A0#$80, M4));
  Feed('bad UTF-8 across fragments', F($01, 'ok', M4) + F($80, #$FF, M4));
  Feed('close of 1 byte', F($88, #3, M4));
  Feed('close 1005 sent', F($88, #3#237, M4));
  Feed('close 999', F($88, #3#231, M4));
  Feed('close 2000', F($88, #7#208, M4));
  Feed('close 4999', F($88, #19#135, M4));
  Feed('close reason not UTF-8', F($88, #3#232#$FF, M4));
  Feed('64-bit length, top bit set', #$82#$FF#$80#0#0#0#0#0#0#1 + M4);
  WsLimits.MaxMessageBytes := 1000;
  Feed('over the limit', F($82, Pattern(1001), M4));
  Feed('over the limit in fragments', F($02, Pattern(600), M4) + F($80, Pattern(600), M4));
  Feed('at the limit', F($82, Pattern(1000), M4));
  WsLimits.MaxMessageBytes := 65536;

  { the engines }
  r := THttpRouter.Create;
  r.Get('/ws', procedure(C: THttpContext; R: TRouteContext) =>
    WsAccept(C, procedure(Ws: TWebSocket) => begin
      var m: TWsMessage;
      while Ws.Receive(m) do
        Ws.Send(m);
    end));
  opt.ReuseAddr := true;
  opt.ReusePort := false;
  lst := NetListenTo('127.0.0.1', 0, 128, opt);
  detached HttpServeAsync(lst, RouterHandler(r));
  Engine(NetBoundPort(lst), 'async');

  ev.OnMessage := procedure(Ws: TWebSocket; const M: TWsMessage) => Ws.Send(M);
  r := THttpRouter.Create;
  r.Get('/ws', procedure(C: THttpContext; R: TRouteContext) => WsAcceptLoop(C, ev));
  srv := TNetLoopServer.Create(1);
  srv.Listen('127.0.0.1', 0);
  HttpServeLoop(srv, RouterHandler(r));
  clients := Pool.Run(LoopClient(srv));
  srv.Run;
  Wait(clients);
end.
