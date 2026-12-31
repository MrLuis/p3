{ The kitchen makes drinks, for the shop:

    kitchen [PORT [CUPS [PAUSE]]]   (50052, beans for 20 cups, 1500 ms a stage) }
program kitchen;

{$H+}

uses sysutils, threading, netasync, netgrpc, cafe_pb, cafetools;

type
  TCafeKitchen = class(TKitchenServer)
    function Make(AStream: TKitchen_MakeServerStream; ARequest: TTicket): async; override;
  end;

var
  Beans: specialize TAtomic<Integer>;     { cups that they are enough for }
  Pause: Integer;

{ Each call is a task of its own: many drinks are made at once, and Sleep
  holds up nobody else. If the shop goes away, Sleep and Send end this with an
  exception. }
function TCafeKitchen.Make(AStream: TKitchen_MakeServerStream; ARequest: TTicket): async;
var
  p: TProgress owned;
  stage: Integer;
begin
  case ARequest.Drink of
    'espresso', 'latte', 'cappuccino': ;
  else
    raise EGrpcError.Create(gsInvalidArgument, 'we do not make "' + ARequest.Drink + '"');
  end;
  if Beans.Decrement < 0 then
  begin
    Beans.Increment;
    raise EGrpcError.Create(gsResourceExhausted, 'we are out of beans');
  end;
  Say(`#${IntToStr(ARequest.Number)}: ${ARequest.Drink}`);
  p := TProgress.Create;
  for stage in [STAGE_GRINDING, STAGE_BREWING, STAGE_READY] do
  begin
    p.Stage := stage;
    AStream.Send(p);
    if stage <> STAGE_READY then
      Sleep(Pause);
  end;
end;

var
  server: TGrpcServer;
  service: TCafeKitchen;
begin
  Beans := specialize TAtomic<Integer>.Create(StrToIntDef(ParamStr(2), 20));
  Pause := StrToIntDef(ParamStr(3), 1500);
  server := TGrpcServer.Create;
  service := TCafeKitchen.Create;
  service.Register(server);
  Wait(server.Serve(ListenOn('kitchen', StrToIntDef(ParamStr(1), 50052))));
end.
