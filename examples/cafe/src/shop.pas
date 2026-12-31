{ The shop takes orders, and has the kitchen make them:

    shop [PORT [KITCHEN_HOST:PORT]]   (50051, 127.0.0.1:50052) }
program shop;

{$H+}

uses sysutils, threading, netasync, netgrpc, cafe_pb, cafetools, board;

type
  TCafeShop = class(TShopServer)
    function Order(ACall: TGrpcServerCall; ARequest: TOrderRequest;
                   AReply: TOrderReply): async; override;
    function Watch(AStream: TShop_WatchServerStream; ARequest: TWatchRequest): async; override;
  end;

  { a drink that the kitchen has begun }
  TBegun = record
    Making: TKitchen_MakeClientStream;     { whoever takes it frees it }
    Number: Integer;
  end;

var
  Kitchen: TKitchenClient;
  Wall: TBoard;
  Begun: specialize TChannel<TBegun>;

{ what a customer is told: the kitchen's own words, if it was there to say any }
function Why(E: EGrpcError): string;
begin
  if E.Code = gsUnavailable then
    Result := 'the kitchen is closed'
  else
    Result := E.Message;
end;

{ writes what the kitchen says on the board, until the drink is ready }
function Follow(AMaking: TKitchen_MakeClientStream; Number: Integer): async;
var
  making: TKitchen_MakeClientStream owned;
  p: TProgress owned;
begin
  making := AMaking;
  p := TProgress.Create;
  try
    while making.Receive(p) do
      Wall.Update(Number, p.Stage);
    if p.Stage <> STAGE_READY then
      Wall.Update(Number, STAGE_FAILED, 'the kitchen gave it up');
  except
    on E: EGrpcError do
      Wall.Update(Number, STAGE_FAILED, Why(E));
  end;
end;

{ Follows each of them in a task of its own. Order could start that task
  itself, but what a call starts ends with the call: when its time is over,
  `detached` or not. These belong to the program. }
function FollowAll: async;
var
  b: TBegun;
begin
  for await b in Begun do
    detached Follow(b.Making, b.Number);
end;

function TCafeShop.Order(ACall: TGrpcServerCall; ARequest: TOrderRequest;
                         AReply: TOrderReply): async;
var
  ticket: TTicket owned;
  p: TProgress owned;
  making: TKitchen_MakeClientStream owned;
  b: TBegun;
begin
  if Trim(ARequest.Customer) = '' then
    raise EGrpcError.Create(gsInvalidArgument, 'who is it for?');
  AReply.Number := Wall.Add(ARequest.Customer, ARequest.Drink);
  Say(`#${IntToStr(AReply.Number)}: ${ARequest.Drink} for ${ARequest.Customer}`);

  ticket := TTicket.Create;
  ticket.Number := AReply.Number;
  ticket.Drink := ARequest.Drink;
  p := TProgress.Create;
  try
    making := Kitchen.Make(ticket, GrpcOptions(60000));
    { the first message: the kitchen has begun }
    making.Receive(p);
    Wall.Update(AReply.Number, p.Stage);
  except
    { it has not: whoever ordered gets the same status }
    on E: EGrpcError do
    begin
      Wall.Update(AReply.Number, STAGE_FAILED, Why(E));
      raise EGrpcError.Create(E.Code, Why(E));
    end;
    { whoever ordered did not wait for it: this call was cancelled }
    on E: EOperationCancelled do
    begin
      Wall.Update(AReply.Number, STAGE_FAILED, 'nobody waited');
      raise;
    end;
  end;
  { the answer goes out now, and the rest goes on without this call }
  b.Number := AReply.Number;
  b.Making := move making;
  await Begun.Send(b);
end;

function TCafeShop.Watch(AStream: TShop_WatchServerStream; ARequest: TWatchRequest): async;
var
  a: TOrderState owned;
  line: TBoardLine;
  seen: Int64;
begin
  if (ARequest.Number <> 0) and not Wall.Has(ARequest.Number) then
    raise EGrpcError.Create(gsNotFound, 'there is no order ' + IntToStr(ARequest.Number));
  a := TOrderState.Create;
  seen := 0;
  { until the client goes: whatever waits here is cancelled then }
  while true do
    for line in Wall.Next(seen, ARequest.Number) do
    begin
      a.Number := line.Number;
      a.Customer := line.Customer;
      a.Drink := line.Drink;
      a.Stage := line.Stage;
      a.Problem := line.Problem;
      AStream.Send(a);
      if (ARequest.Number <> 0) and (line.Stage >= STAGE_READY) then
        exit;
    end;
end;

var
  server: TGrpcServer;
  service: TCafeShop;
  host: string;
  port: Integer;
begin
  host := '127.0.0.1';
  port := 50052;
  if (ParamCount >= 2) and not SplitHostPort(ParamStr(2), host, port) then
  begin
    Say('usage: shop [PORT [KITCHEN_HOST:PORT]]');
    Halt(2);
  end;
  { (it connects at the first call, and again when the kitchen was away) }
  Kitchen := TKitchenClient.Create(TGrpcChannel.Create(host, port));
  Wall := TBoard.Create;
  Begun := specialize TChannel<TBegun>.Create;
  server := TGrpcServer.Create;
  service := TCafeShop.Create;
  service.Register(server);
  detached FollowAll;
  Wait(server.Serve(ListenOn('shop', StrToIntDef(ParamStr(1), 50051))));
end.
