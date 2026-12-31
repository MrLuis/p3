{ The cafe in a browser:

    web [PORT [SHOP_HOST:PORT]]   (8080, 127.0.0.1:50051)

  A page cannot make gRPC calls: browsers do not give scripts the HTTP/2
  frames and trailers that it needs. So the page talks JSON to this program,
  and this program talks gRPC to the shop:

    POST /orders   Shop.Order: one request, one answer
    GET  /board    Shop.Watch: a WebSocket, a text message for each change }
program web;

{$H+}
{$modeswitch advancedrecords}   { (the json generator gives the records methods) }

uses sysutils, threading, netasync, netrouter, nethttp, netws, json, netgrpc,
  cafe_pb, cafetools;

const
  Page: AnsiString = Embed('page.html');

type
  { the JSON that the page sends and gets }
  [Json]
  TOrderForm = partial record
    Customer: string;
    Drink: string;
  end;

  [Json]
  TOrderAnswer = partial record
    Number: Integer;
    Status: string;      { gRPC's name for it }
    Problem: string;
  end;

  [Json]
  TBoardLine = partial record
    Number: Integer;
    Customer: string;
    Drink: string;
    Stage: Integer;
    Problem: string;
  end;

var
  Shop: TShopClient;

{ the HTTP status that says the same, as other gateways have it }
function HttpStatusOf(Code: TGrpcStatus): Integer;
begin
  case Code of
    gsOk: Result := 200;
    gsInvalidArgument, gsFailedPrecondition, gsOutOfRange: Result := 400;
    gsUnauthenticated: Result := 401;
    gsPermissionDenied: Result := 403;
    gsNotFound: Result := 404;
    gsAlreadyExists, gsAborted: Result := 409;
    gsResourceExhausted: Result := 429;
    gsUnimplemented: Result := 501;
    gsUnavailable: Result := 503;
    gsDeadlineExceeded: Result := 504;
  else
    Result := 500;
  end;
end;

{ Shop.Order for a form in JSON }
procedure PlaceOrder(C: THttpContext; R: TRouteContext);
var
  form: TOrderForm;
  answer: TOrderAnswer;
  q: TOrderRequest owned;
  a: TOrderReply owned;
  code: TGrpcStatus;
begin
  q := TOrderRequest.Create;
  a := TOrderReply.Create;
  code := gsOk;
  try
    { (another site's page can send a form here, but not JSON) }
    if Pos('application/json', C.Header('Content-Type')) <> 1 then
      raise EGrpcError.Create(gsInvalidArgument, 'an order is application/json');
    form := TOrderForm.FromJson(C.Body);
    q.Customer := form.Customer;
    q.Drink := form.Drink;
    Shop.Order(q, a, GrpcOptions(3000));
    answer.Number := a.Number;
  except
    on E: EGrpcError do
    begin
      code := E.Code;
      answer.Problem := E.Message;
      if code = gsUnavailable then
      begin
        { (the text may name hosts and ports: it is for this log) }
        Say(E.Message);
        answer.Problem := 'no orders now, try again later';
      end;
    end;
    on E: EJsonError do
    begin
      code := gsInvalidArgument;
      answer.Problem := E.Message;
    end;
  end;
  answer.Status := GrpcStatusName(code);
  C.Json(HttpStatusOf(code), answer.ToJson);
end;

{ every change that the shop tells goes to the browser }
function Forward(Ws: TWebSocket; Watching: TShop_WatchClientStream): async;
var
  state: TOrderState owned;
  line: TBoardLine;
begin
  state := TOrderState.Create;
  try
    while Watching.Receive(state) do
    begin
      line.Number := state.Number;
      line.Customer := state.Customer;
      line.Drink := state.Drink;
      line.Stage := state.Stage;
      line.Problem := state.Problem;
      Ws.SendText(line.ToJson);
    end;
  except
    { the shop went away, or the browser did (gsCancelled, from ShowBoard) }
    on E: EGrpcError do
      Ws.Close(WsGoingAway, GrpcStatusName(E.Code));
  end;
end;

{ Shop.Watch, for as long as the browser has the page open }
procedure ShowBoard(Ws: TWebSocket);
var
  all: TWatchRequest owned;
  watching: TShop_WatchClientStream owned;
  m: TWsMessage;
begin
  all := TWatchRequest.Create;
  try
    watching := Shop.Watch(all);
  except
    on E: EGrpcError do                { the shop is closed: the page tries again }
    begin
      Ws.Close(WsGoingAway, GrpcStatusName(E.Code));
      exit;
    end;
  end;
  scope                                { waits for Forward at its end }
    spawn Forward(Ws, watching);
    while Ws.Receive(m) do ;           { the page says nothing: until it is gone }
    watching.Call.Cancel;
  end;
end;

{ A page of another site can open a WebSocket to here too: only ours may. }
procedure Board(C: THttpContext; R: TRouteContext);
begin
  if (C.Header('Origin') <> '') and (C.Header('Origin') <> 'http://' + C.Header('Host')) then
    C.Text(403, 'only for the page of this server' + #10)
  else
    WsAccept(C, @ShowBoard);
end;

var
  routes: THttpRouter;
  host: string;
  port: Integer;
begin
  host := '127.0.0.1';
  port := 50051;
  if (ParamCount >= 2) and not SplitHostPort(ParamStr(2), host, port) then
  begin
    Say('usage: web [PORT [SHOP_HOST:PORT]]');
    Halt(2);
  end;
  Shop := TShopClient.Create(TGrpcChannel.Create(host, port));
  routes := THttpRouter.Create;
  routes.Get('/', procedure(C: THttpContext; R: TRouteContext) => C.Html(200, Page));
  routes.Post('/orders', @PlaceOrder);
  routes.Get('/board', @Board);
  Wait(HttpServeAsync(ListenOn('web', StrToIntDef(ParamStr(1), 8080)), RouterHandler(routes)));
end.
