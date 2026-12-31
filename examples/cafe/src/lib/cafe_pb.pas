{ Made by p3proto from cafe.proto: change that file, not this one. }
unit cafe_pb;

{$H+}

interface

uses threading, protobuf, netgrpc;

type
  TOrderRequest = class;
  TOrderReply = class;
  TWatchRequest = class;
  TOrderState = class;
  TTicket = class;
  TProgress = class;
  TStage = Integer;

  TOrderRequest = class(TProtoMessage)
  public
    Customer: string;
    Drink: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TOrderReply = class(TProtoMessage)
  public
    Number: Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TWatchRequest = class(TProtoMessage)
  public
    // Only this order, until it is over; 0 for all of them, without an end.
    Number: Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TOrderState = class(TProtoMessage)
  public
    Number: Integer;
    Customer: string;
    Drink: string;
    Stage: TStage;
    // What went wrong, when the stage is STAGE_FAILED.
    Problem: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TTicket = class(TProtoMessage)
  public
    Number: Integer;
    Drink: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TProgress = class(TProtoMessage)
  public
    Stage: TStage;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TShop_WatchServerStream = specialize TGrpcServerStream<TWatchRequest, TOrderState>;
  TShop_WatchClientStream = specialize TGrpcClientStream<TOrderState, TWatchRequest>;

  { For a server: override the methods, and Register an object of it. They run
    at the same time, for different calls. One that is not overridden answers
    UNIMPLEMENTED. }
  TShopServer = class
  private
    procedure HandleOrder(ACall: TGrpcServerCall);
    procedure HandleWatch(ACall: TGrpcServerCall);
  public
    // Takes an order. It answers when the kitchen has begun, or says why not.
    function Order(ACall: TGrpcServerCall; ARequest: TOrderRequest; AReply: TOrderReply): async; virtual;
    // The orders as they are, and then each change.
    function Watch(AStream: TShop_WatchServerStream; ARequest: TWatchRequest): async; virtual;
    { (free it after AServer) }
    procedure Register(AServer: TGrpcServer);
  end;

  { For a client: calls through AChannel, which stays the program's. }
  TShopClient = class
  private
    FChannel: TGrpcChannel;
  public
    constructor Create(AChannel: TGrpcChannel);
    // Takes an order. It answers when the kitchen has begun, or says why not.
    procedure Order(ARequest: TOrderRequest; AReply: TOrderReply);
    procedure Order(ARequest: TOrderRequest; AReply: TOrderReply; const AOptions: TGrpcOptions);
    // The orders as they are, and then each change.
    function Watch(ARequest: TWatchRequest): TShop_WatchClientStream;
    function Watch(ARequest: TWatchRequest; const AOptions: TGrpcOptions): TShop_WatchClientStream;
    property Channel: TGrpcChannel read FChannel;
  end;

  TKitchen_MakeServerStream = specialize TGrpcServerStream<TTicket, TProgress>;
  TKitchen_MakeClientStream = specialize TGrpcClientStream<TProgress, TTicket>;

  { For a server: override the methods, and Register an object of it. They run
    at the same time, for different calls. One that is not overridden answers
    UNIMPLEMENTED. }
  TKitchenServer = class
  private
    procedure HandleMake(ACall: TGrpcServerCall);
  public
    // Makes one drink, and says how far it is.
    function Make(AStream: TKitchen_MakeServerStream; ARequest: TTicket): async; virtual;
    { (free it after AServer) }
    procedure Register(AServer: TGrpcServer);
  end;

  { For a client: calls through AChannel, which stays the program's. }
  TKitchenClient = class
  private
    FChannel: TGrpcChannel;
  public
    constructor Create(AChannel: TGrpcChannel);
    // Makes one drink, and says how far it is.
    function Make(ARequest: TTicket): TKitchen_MakeClientStream;
    function Make(ARequest: TTicket; const AOptions: TGrpcOptions): TKitchen_MakeClientStream;
    property Channel: TGrpcChannel read FChannel;
  end;

const
  { TStage }
  STAGE_UNKNOWN = 0;
  STAGE_GRINDING = 1;
  STAGE_BREWING = 2;
  STAGE_READY = 3;
  STAGE_FAILED = 4;

const
  Shop_Service = 'cafe.Shop';
  Kitchen_Service = 'cafe.Kitchen';

implementation

{ TOrderRequest }

class function TOrderRequest.ProtoName: string;
begin
  Result := 'cafe.OrderRequest';
end;

procedure TOrderRequest.Clear;
begin
  inherited Clear;
  Customer := '';
  Drink := '';
end;

procedure TOrderRequest.WriteTo(AWriter: TProtoWriter);
begin
  if Customer <> '' then
    AWriter.WriteString(1, Customer);
  if Drink <> '' then
    AWriter.WriteString(2, Drink);
  AWriter.Add(UnknownFields);
end;

procedure TOrderRequest.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Customer := AReader.AsString;
      18: Drink := AReader.AsString;
    else
      KeepUnknown(AReader);
    end;
end;

{ TOrderReply }

class function TOrderReply.ProtoName: string;
begin
  Result := 'cafe.OrderReply';
end;

procedure TOrderReply.Clear;
begin
  inherited Clear;
  Number := 0;
end;

procedure TOrderReply.WriteTo(AWriter: TProtoWriter);
begin
  if Number <> 0 then
    AWriter.WriteInt32(1, Number);
  AWriter.Add(UnknownFields);
end;

procedure TOrderReply.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Number := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ TWatchRequest }

class function TWatchRequest.ProtoName: string;
begin
  Result := 'cafe.WatchRequest';
end;

procedure TWatchRequest.Clear;
begin
  inherited Clear;
  Number := 0;
end;

procedure TWatchRequest.WriteTo(AWriter: TProtoWriter);
begin
  if Number <> 0 then
    AWriter.WriteInt32(1, Number);
  AWriter.Add(UnknownFields);
end;

procedure TWatchRequest.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Number := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ TOrderState }

class function TOrderState.ProtoName: string;
begin
  Result := 'cafe.OrderState';
end;

procedure TOrderState.Clear;
begin
  inherited Clear;
  Number := 0;
  Customer := '';
  Drink := '';
  Stage := 0;
  Problem := '';
end;

procedure TOrderState.WriteTo(AWriter: TProtoWriter);
begin
  if Number <> 0 then
    AWriter.WriteInt32(1, Number);
  if Customer <> '' then
    AWriter.WriteString(2, Customer);
  if Drink <> '' then
    AWriter.WriteString(3, Drink);
  if Stage <> 0 then
    AWriter.WriteInt32(4, Stage);
  if Problem <> '' then
    AWriter.WriteString(5, Problem);
  AWriter.Add(UnknownFields);
end;

procedure TOrderState.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Number := AReader.AsInt32;
      18: Customer := AReader.AsString;
      26: Drink := AReader.AsString;
      32: Stage := AReader.AsInt32;
      42: Problem := AReader.AsString;
    else
      KeepUnknown(AReader);
    end;
end;

{ TTicket }

class function TTicket.ProtoName: string;
begin
  Result := 'cafe.Ticket';
end;

procedure TTicket.Clear;
begin
  inherited Clear;
  Number := 0;
  Drink := '';
end;

procedure TTicket.WriteTo(AWriter: TProtoWriter);
begin
  if Number <> 0 then
    AWriter.WriteInt32(1, Number);
  if Drink <> '' then
    AWriter.WriteString(2, Drink);
  AWriter.Add(UnknownFields);
end;

procedure TTicket.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Number := AReader.AsInt32;
      18: Drink := AReader.AsString;
    else
      KeepUnknown(AReader);
    end;
end;

{ TProgress }

class function TProgress.ProtoName: string;
begin
  Result := 'cafe.Progress';
end;

procedure TProgress.Clear;
begin
  inherited Clear;
  Stage := 0;
end;

procedure TProgress.WriteTo(AWriter: TProtoWriter);
begin
  if Stage <> 0 then
    AWriter.WriteInt32(1, Stage);
  AWriter.Add(UnknownFields);
end;

procedure TProgress.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Stage := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ TShopServer }

function TShopServer.Order(ACall: TGrpcServerCall; ARequest: TOrderRequest; AReply: TOrderReply): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'cafe.Shop.Order is not there');
end;

procedure TShopServer.HandleOrder(ACall: TGrpcServerCall);
var
  LRequest: TOrderRequest owned;
  LReply: TOrderReply owned;
begin
  LRequest := TOrderRequest.Create;
  ACall.ReceiveOnly(LRequest);
  LReply := TOrderReply.Create;
  scope
    spawn Order(ACall, LRequest, LReply);
  end;
  ACall.Send(LReply);
end;

function TShopServer.Watch(AStream: TShop_WatchServerStream; ARequest: TWatchRequest): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'cafe.Shop.Watch is not there');
end;

procedure TShopServer.HandleWatch(ACall: TGrpcServerCall);
var
  LStream: TShop_WatchServerStream;
  LRequest: TWatchRequest owned;
begin
  LStream.Call := ACall;
  LRequest := TWatchRequest.Create;
  ACall.ReceiveOnly(LRequest);
  scope
    spawn Watch(LStream, LRequest);
  end;
end;

procedure TShopServer.Register(AServer: TGrpcServer);
begin
  AServer.Add('/cafe.Shop/Order', procedure(ACall: TGrpcServerCall) => HandleOrder(ACall));
  AServer.Add('/cafe.Shop/Watch', procedure(ACall: TGrpcServerCall) => HandleWatch(ACall));
end;

{ TShopClient }

constructor TShopClient.Create(AChannel: TGrpcChannel);
begin
  inherited Create;
  FChannel := AChannel;
end;

procedure TShopClient.Order(ARequest: TOrderRequest; AReply: TOrderReply);
begin
  FChannel.Call('/cafe.Shop/Order', ARequest, AReply);
end;

procedure TShopClient.Order(ARequest: TOrderRequest; AReply: TOrderReply; const AOptions: TGrpcOptions);
begin
  FChannel.Call('/cafe.Shop/Order', ARequest, AReply, AOptions);
end;

function TShopClient.Watch(ARequest: TWatchRequest): TShop_WatchClientStream;
begin
  Result := TShop_WatchClientStream.Create(FChannel.Open('/cafe.Shop/Watch'));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

function TShopClient.Watch(ARequest: TWatchRequest; const AOptions: TGrpcOptions): TShop_WatchClientStream;
begin
  Result := TShop_WatchClientStream.Create(FChannel.Open('/cafe.Shop/Watch', AOptions));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

{ TKitchenServer }

function TKitchenServer.Make(AStream: TKitchen_MakeServerStream; ARequest: TTicket): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'cafe.Kitchen.Make is not there');
end;

procedure TKitchenServer.HandleMake(ACall: TGrpcServerCall);
var
  LStream: TKitchen_MakeServerStream;
  LRequest: TTicket owned;
begin
  LStream.Call := ACall;
  LRequest := TTicket.Create;
  ACall.ReceiveOnly(LRequest);
  scope
    spawn Make(LStream, LRequest);
  end;
end;

procedure TKitchenServer.Register(AServer: TGrpcServer);
begin
  AServer.Add('/cafe.Kitchen/Make', procedure(ACall: TGrpcServerCall) => HandleMake(ACall));
end;

{ TKitchenClient }

constructor TKitchenClient.Create(AChannel: TGrpcChannel);
begin
  inherited Create;
  FChannel := AChannel;
end;

function TKitchenClient.Make(ARequest: TTicket): TKitchen_MakeClientStream;
begin
  Result := TKitchen_MakeClientStream.Create(FChannel.Open('/cafe.Kitchen/Make'));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

function TKitchenClient.Make(ARequest: TTicket; const AOptions: TGrpcOptions): TKitchen_MakeClientStream;
begin
  Result := TKitchen_MakeClientStream.Create(FChannel.Open('/cafe.Kitchen/Make', AOptions));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

end.
