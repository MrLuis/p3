program wschat;
(* A chat room over WebSockets: open http://127.0.0.1:8080/ in two browser
  windows and talk.

    wschat [--port N]

  The page (GET /) is plain HTTP; its script opens a WebSocket on /chat.
  Every message a client sends goes to every client, with its name. The
  server runs netloop's engine with one loop, so the callbacks (OnOpen,
  OnMessage, OnClose) all run on one thread, and the list of the people in
  the room needs no lock. With more loops, a message would have to be
  handed to each loop's thread to send it there. *)
{$H+}
uses sysutils, classes, netloop, netrouter, nethttp, netws, chatpage;

type
  { who is behind a connection (its Ws.Data) }
  TGuest = class
    Name: string;
  end;

var
  Room: TList;           { the TWebSocket of everyone in the room }
  NextId: Integer = 1;

function NameOf(Ws: TWebSocket): string;
begin
  Result := TGuest(Ws.Data).Name;
end;

{ text as a JSON string }
function Quote(const S: string): string;
var
  i: Integer;
begin
  Result := '"';
  for i := 1 to Length(S) do
    case S[i] of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #0..#31: Result := Result + '\u00' + IntToHex(Ord(S[i]), 2);
    else
      Result := Result + S[i];
    end;
  Result := Result + '"';
end;

procedure Broadcast(const Json: string);
var
  i: Integer;
begin
  for i := 0 to Room.Count - 1 do
    TWebSocket(Room[i]).SendText(Json);
end;

procedure Joined(Ws: TWebSocket);
var
  g: TGuest;
begin
  g := TGuest.Create;
  g.Name := 'guest ' + IntToStr(NextId);
  Inc(NextId);
  Ws.Data := g;
  Room.Add(Ws);
  Broadcast('{"who":"room","text":' + Quote(g.Name + ' joined (' + IntToStr(Room.Count) +
    ' here)') + '}');
end;

procedure Said(Ws: TWebSocket; const M: TWsMessage);
begin
  if M.Binary or (Length(M.Data) > 2000) then
  begin
    Ws.Close(WsPolicyViolation, 'text messages of up to 2000 bytes');
    exit;
  end;
  Broadcast('{"who":' + Quote(NameOf(Ws)) + ',"text":' + Quote(M.Data) + '}');
end;

procedure Left(Ws: TWebSocket; Code: Integer; const Reason: string);
begin
  Room.Remove(Ws);
  Broadcast('{"who":"room","text":' + Quote(NameOf(Ws) + ' left') + '}');
  Ws.Data.Free;
  Ws.Data := nil;
end;

var
  Router: THttpRouter;
  Events: TWsEvents;
  Srv: TNetLoopServer;
  Port: Integer = 8080;
begin
  if (ParamCount = 2) and (ParamStr(1) = '--port') then
    Port := StrToIntDef(ParamStr(2), 8080);
  Room := TList.Create;
  Events.OnOpen := @Joined;
  Events.OnMessage := @Said;
  Events.OnClose := @Left;
  Router := THttpRouter.Create;
  Router.Get('/', procedure(C: THttpContext; R: TRouteContext) => C.Html(200, ChatPageHtml));
  Router.Get('/chat', procedure(C: THttpContext; R: TRouteContext) => WsAcceptLoop(C, Events));
  Srv := TNetLoopServer.Create(1);
  Srv.Listen('127.0.0.1', Port);
  HttpServeLoop(Srv, RouterHandler(Router));
  Writeln('wschat on http://127.0.0.1:', Srv.BoundPort, '/');
  Flush(Output);
  Srv.Run;
end.
