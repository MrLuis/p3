{ A customer at a terminal:

    order SHOP_HOST:PORT NAME DRINK }
program order;

{$H+}

uses sysutils, threading, netasync, netgrpc, cafe_pb, cafetools;

const
  Stages: array[STAGE_UNKNOWN..STAGE_FAILED] of string =
    ('ordered', 'grinding', 'brewing', 'ready', 'failed');

function Buy(const Host: string; Port: Integer; const Name, Drink: string): async Integer;
var
  shop: TShopClient;
  channel: TGrpcChannel;
  q: TOrderRequest owned;
  a: TOrderReply owned;
  w: TWatchRequest owned;
  state: TOrderState owned;
  watching: TShop_WatchClientStream owned;
begin
  Result := 0;
  channel := TGrpcChannel.Create(Host, Port);
  shop := TShopClient.Create(channel);
  q := TOrderRequest.Create;
  a := TOrderReply.Create;
  w := TWatchRequest.Create;
  state := TOrderState.Create;
  try
    q.Customer := Name;
    q.Drink := Drink;
    shop.Order(q, a, GrpcOptions(3000));        { at most 3 seconds }
    Say(`${Name}, you are number ${IntToStr(a.Number)}`);

    w.Number := a.Number;
    watching := shop.Watch(w);
    while watching.Receive(state) do
      if state.Stage in [STAGE_UNKNOWN..STAGE_FAILED] then
        Say('  ' + Stages[state.Stage]);
  except
    on E: EGrpcError do
    begin
      Say(`${GrpcStatusName(E.Code)}: ${E.Message}`);
      Result := 1;
    end;
  end;
  watching := nil;
  shop.Free;
  channel.Free;
end;

var
  host: string;
  port: Integer;
begin
  if (ParamCount <> 3) or not SplitHostPort(ParamStr(1), host, port) then
  begin
    Say('usage: order HOST:PORT NAME DRINK');
    Halt(2);
  end;
  Halt(Wait(Buy(host, port, ParamStr(2), ParamStr(3))));
end.
