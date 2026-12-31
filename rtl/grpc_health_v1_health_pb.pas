{ Made by p3proto from grpc/health/v1/health.proto: change that file, not this one. }
unit grpc_health_v1_health_pb;

{$H+}

interface

uses threading, protobuf, netgrpc;

type
  THealthCheckRequest = class;
  THealthCheckResponse = class;
  THealthListRequest = class;
  THealthListResponse = class;
  THealthListResponse_StatusesEntry = class;
  THealthCheckResponse_ServingStatus = Integer;

  THealthCheckRequest = class(TProtoMessage)
  public
    // The full name of a service, or nothing for the server as a whole.
    Service: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  THealthCheckResponse = class(TProtoMessage)
  public
    Status: THealthCheckResponse_ServingStatus;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  THealthListRequest = class(TProtoMessage)
  public
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  THealthListResponse = class(TProtoMessage)
  public
    Statuses: array of THealthListResponse_StatusesEntry owned;
    { the place in Statuses of the entry with this key, or -1 }
    function FindStatuses(const AKey: string): Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  THealthListResponse_StatusesEntry = class(TProtoMessage)
  public
    Key: string;
    Value: THealthCheckResponse owned;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  THealth_WatchServerStream = specialize TGrpcServerStream<THealthCheckRequest, THealthCheckResponse>;
  THealth_WatchClientStream = specialize TGrpcClientStream<THealthCheckResponse, THealthCheckRequest>;

  // Tells load balancers and orchestrators whether a server can take calls.
  { For a server: override the methods, and Register an object of it. They run
    at the same time, for different calls. One that is not overridden answers
    UNIMPLEMENTED. }
  THealthServer = class
  private
    procedure HandleCheck(ACall: TGrpcServerCall);
    procedure HandleList(ACall: TGrpcServerCall);
    procedure HandleWatch(ACall: TGrpcServerCall);
  public
    // The status now. NOT_FOUND for a service that the server does not know.
    function Check(ACall: TGrpcServerCall; ARequest: THealthCheckRequest; AReply: THealthCheckResponse): async; virtual;
    // Those of all the services.
    function List(ACall: TGrpcServerCall; ARequest: THealthListRequest; AReply: THealthListResponse): async; virtual;
    // The status now, and then each time that it changes.
    function Watch(AStream: THealth_WatchServerStream; ARequest: THealthCheckRequest): async; virtual;
    { (free it after AServer) }
    procedure Register(AServer: TGrpcServer);
  end;

  // Tells load balancers and orchestrators whether a server can take calls.
  { For a client: calls through AChannel, which stays the program's. }
  THealthClient = class
  private
    FChannel: TGrpcChannel;
  public
    constructor Create(AChannel: TGrpcChannel);
    // The status now. NOT_FOUND for a service that the server does not know.
    procedure Check(ARequest: THealthCheckRequest; AReply: THealthCheckResponse);
    procedure Check(ARequest: THealthCheckRequest; AReply: THealthCheckResponse; const AOptions: TGrpcOptions);
    // Those of all the services.
    procedure List(ARequest: THealthListRequest; AReply: THealthListResponse);
    procedure List(ARequest: THealthListRequest; AReply: THealthListResponse; const AOptions: TGrpcOptions);
    // The status now, and then each time that it changes.
    function Watch(ARequest: THealthCheckRequest): THealth_WatchClientStream;
    function Watch(ARequest: THealthCheckRequest; const AOptions: TGrpcOptions): THealth_WatchClientStream;
    property Channel: TGrpcChannel read FChannel;
  end;

const
  { THealthCheckResponse_ServingStatus }
  HealthCheckResponse_UNKNOWN = 0;
  HealthCheckResponse_SERVING = 1;
  HealthCheckResponse_NOT_SERVING = 2;
  // The server knows no such service (Watch only).
  HealthCheckResponse_SERVICE_UNKNOWN = 3;

const
  Health_Service = 'grpc.health.v1.Health';

implementation

{ THealthCheckRequest }

class function THealthCheckRequest.ProtoName: string;
begin
  Result := 'grpc.health.v1.HealthCheckRequest';
end;

procedure THealthCheckRequest.Clear;
begin
  inherited Clear;
  Service := '';
end;

procedure THealthCheckRequest.WriteTo(AWriter: TProtoWriter);
begin
  if Service <> '' then
    AWriter.WriteString(1, Service);
  AWriter.Add(UnknownFields);
end;

procedure THealthCheckRequest.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Service := AReader.AsString;
    else
      KeepUnknown(AReader);
    end;
end;

{ THealthCheckResponse }

class function THealthCheckResponse.ProtoName: string;
begin
  Result := 'grpc.health.v1.HealthCheckResponse';
end;

procedure THealthCheckResponse.Clear;
begin
  inherited Clear;
  Status := 0;
end;

procedure THealthCheckResponse.WriteTo(AWriter: TProtoWriter);
begin
  if Status <> 0 then
    AWriter.WriteInt32(1, Status);
  AWriter.Add(UnknownFields);
end;

procedure THealthCheckResponse.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Status := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ THealthListRequest }

class function THealthListRequest.ProtoName: string;
begin
  Result := 'grpc.health.v1.HealthListRequest';
end;

procedure THealthListRequest.Clear;
begin
  inherited Clear;
end;

procedure THealthListRequest.WriteTo(AWriter: TProtoWriter);
begin
  AWriter.Add(UnknownFields);
end;

procedure THealthListRequest.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    KeepUnknown(AReader);
end;

{ THealthListResponse }

function THealthListResponse.FindStatuses(const AKey: string): Integer;
begin
  Result := High(Statuses);
  while (Result >= 0) and (Statuses[Result].Key <> AKey) do
    Result := Result - 1;
end;

class function THealthListResponse.ProtoName: string;
begin
  Result := 'grpc.health.v1.HealthListResponse';
end;

procedure THealthListResponse.Clear;
begin
  inherited Clear;
  SetLength(Statuses, 0);
end;

procedure THealthListResponse.WriteTo(AWriter: TProtoWriter);
var
  LIndex: Integer;
begin
  for LIndex := 0 to High(Statuses) do
    AWriter.WriteMessage(1, Statuses[LIndex]);
  AWriter.Add(UnknownFields);
end;

procedure THealthListResponse.MergeFrom(AReader: TProtoReader);
var
  LCount: Integer;
begin
  while AReader.Next do
    case AReader.Tag of
      10:
        begin
          LCount := Length(Statuses);
          SetLength(Statuses, LCount + 1);
          Statuses[LCount] := THealthListResponse_StatusesEntry.Create;
          AReader.ReadMessage(Statuses[LCount]);
        end;
    else
      KeepUnknown(AReader);
    end;
end;

{ THealthListResponse_StatusesEntry }

class function THealthListResponse_StatusesEntry.ProtoName: string;
begin
  Result := 'grpc.health.v1.HealthListResponse.StatusesEntry';
end;

procedure THealthListResponse_StatusesEntry.Clear;
begin
  inherited Clear;
  Key := '';
  Value := nil;
end;

procedure THealthListResponse_StatusesEntry.WriteTo(AWriter: TProtoWriter);
begin
  AWriter.WriteString(1, Key);
  AWriter.WriteMessage(2, Value);
  AWriter.Add(UnknownFields);
end;

procedure THealthListResponse_StatusesEntry.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Key := AReader.AsString;
      18:
        begin
          if Value = nil then
            Value := THealthCheckResponse.Create;
          AReader.ReadMessage(Value);
        end;
    else
      KeepUnknown(AReader);
    end;
end;

{ THealthServer }

function THealthServer.Check(ACall: TGrpcServerCall; ARequest: THealthCheckRequest; AReply: THealthCheckResponse): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'grpc.health.v1.Health.Check is not there');
end;

procedure THealthServer.HandleCheck(ACall: TGrpcServerCall);
var
  LRequest: THealthCheckRequest owned;
  LReply: THealthCheckResponse owned;
begin
  LRequest := THealthCheckRequest.Create;
  ACall.ReceiveOnly(LRequest);
  LReply := THealthCheckResponse.Create;
  scope
    spawn Check(ACall, LRequest, LReply);
  end;
  ACall.Send(LReply);
end;

function THealthServer.List(ACall: TGrpcServerCall; ARequest: THealthListRequest; AReply: THealthListResponse): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'grpc.health.v1.Health.List is not there');
end;

procedure THealthServer.HandleList(ACall: TGrpcServerCall);
var
  LRequest: THealthListRequest owned;
  LReply: THealthListResponse owned;
begin
  LRequest := THealthListRequest.Create;
  ACall.ReceiveOnly(LRequest);
  LReply := THealthListResponse.Create;
  scope
    spawn List(ACall, LRequest, LReply);
  end;
  ACall.Send(LReply);
end;

function THealthServer.Watch(AStream: THealth_WatchServerStream; ARequest: THealthCheckRequest): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'grpc.health.v1.Health.Watch is not there');
end;

procedure THealthServer.HandleWatch(ACall: TGrpcServerCall);
var
  LStream: THealth_WatchServerStream;
  LRequest: THealthCheckRequest owned;
begin
  LStream.Call := ACall;
  LRequest := THealthCheckRequest.Create;
  ACall.ReceiveOnly(LRequest);
  scope
    spawn Watch(LStream, LRequest);
  end;
end;

procedure THealthServer.Register(AServer: TGrpcServer);
begin
  AServer.Add('/grpc.health.v1.Health/Check', procedure(ACall: TGrpcServerCall) => HandleCheck(ACall));
  AServer.Add('/grpc.health.v1.Health/List', procedure(ACall: TGrpcServerCall) => HandleList(ACall));
  AServer.Add('/grpc.health.v1.Health/Watch', procedure(ACall: TGrpcServerCall) => HandleWatch(ACall));
end;

{ THealthClient }

constructor THealthClient.Create(AChannel: TGrpcChannel);
begin
  inherited Create;
  FChannel := AChannel;
end;

procedure THealthClient.Check(ARequest: THealthCheckRequest; AReply: THealthCheckResponse);
begin
  FChannel.Call('/grpc.health.v1.Health/Check', ARequest, AReply);
end;

procedure THealthClient.Check(ARequest: THealthCheckRequest; AReply: THealthCheckResponse; const AOptions: TGrpcOptions);
begin
  FChannel.Call('/grpc.health.v1.Health/Check', ARequest, AReply, AOptions);
end;

procedure THealthClient.List(ARequest: THealthListRequest; AReply: THealthListResponse);
begin
  FChannel.Call('/grpc.health.v1.Health/List', ARequest, AReply);
end;

procedure THealthClient.List(ARequest: THealthListRequest; AReply: THealthListResponse; const AOptions: TGrpcOptions);
begin
  FChannel.Call('/grpc.health.v1.Health/List', ARequest, AReply, AOptions);
end;

function THealthClient.Watch(ARequest: THealthCheckRequest): THealth_WatchClientStream;
begin
  Result := THealth_WatchClientStream.Create(FChannel.Open('/grpc.health.v1.Health/Watch'));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

function THealthClient.Watch(ARequest: THealthCheckRequest; const AOptions: TGrpcOptions): THealth_WatchClientStream;
begin
  Result := THealth_WatchClientStream.Create(FChannel.Open('/grpc.health.v1.Health/Watch', AOptions));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

end.
