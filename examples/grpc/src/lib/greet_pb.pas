{ Made by p3proto from greet.proto: change that file, not this one. }
unit greet_pb;

{$H+}

interface

uses threading, protobuf, netgrpc, google_protobuf_duration_pb;

type
  THelloRequest = class;
  THelloReply = class;
  TCountdownRequest = class;
  TCountdownReply = class;
  TChatLine = class;
  TLanguage = Integer;

  THelloRequest = class(TProtoMessage)
  public
    Name: string;
    // In which language; English when it is not said.
    Language: TLanguage;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  THelloReply = class(TProtoMessage)
  public
    Text: string;
    // How long the server has been there.
    UpFor: google_protobuf_duration_pb.TDuration owned;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TCountdownRequest = class(TProtoMessage)
  public
    From: Integer;
    // Between a number and the next.
    PauseMs: Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TCountdownReply = class(TProtoMessage)
  public
    Number: Integer;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TChatLine = class(TProtoMessage)
  public
    Text: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TGreeter_CountdownServerStream = specialize TGrpcServerStream<TCountdownRequest, TCountdownReply>;
  TGreeter_CountdownClientStream = specialize TGrpcClientStream<TCountdownReply, TCountdownRequest>;
  TGreeter_SayHelloToAllServerStream = specialize TGrpcServerStream<THelloRequest, THelloReply>;
  TGreeter_SayHelloToAllClientStream = specialize TGrpcClientStream<THelloReply, THelloRequest>;
  TGreeter_ChatServerStream = specialize TGrpcServerStream<TChatLine, TChatLine>;
  TGreeter_ChatClientStream = specialize TGrpcClientStream<TChatLine, TChatLine>;

  { For a server: override the methods, and Register an object of it. They run
    at the same time, for different calls. One that is not overridden answers
    UNIMPLEMENTED. }
  TGreeterServer = class
  private
    procedure HandleSayHello(ACall: TGrpcServerCall);
    procedure HandleCountdown(ACall: TGrpcServerCall);
    procedure HandleSayHelloToAll(ACall: TGrpcServerCall);
    procedure HandleChat(ACall: TGrpcServerCall);
  public
    // One request, one answer.
    function SayHello(ACall: TGrpcServerCall; ARequest: THelloRequest; AReply: THelloReply): async; virtual;
    // One request, a stream of answers.
    function Countdown(AStream: TGreeter_CountdownServerStream; ARequest: TCountdownRequest): async; virtual;
    // A stream of requests, one answer: greets all of them at once.
    function SayHelloToAll(AStream: TGreeter_SayHelloToAllServerStream; AReply: THelloReply): async; virtual;
    // Both ways at once: an answer to each line as it comes.
    function Chat(AStream: TGreeter_ChatServerStream): async; virtual;
    { (free it after AServer) }
    procedure Register(AServer: TGrpcServer);
  end;

  { For a client: calls through AChannel, which stays the program's. }
  TGreeterClient = class
  private
    FChannel: TGrpcChannel;
  public
    constructor Create(AChannel: TGrpcChannel);
    // One request, one answer.
    procedure SayHello(ARequest: THelloRequest; AReply: THelloReply);
    procedure SayHello(ARequest: THelloRequest; AReply: THelloReply; const AOptions: TGrpcOptions);
    // One request, a stream of answers.
    function Countdown(ARequest: TCountdownRequest): TGreeter_CountdownClientStream;
    function Countdown(ARequest: TCountdownRequest; const AOptions: TGrpcOptions): TGreeter_CountdownClientStream;
    // A stream of requests, one answer: greets all of them at once.
    function SayHelloToAll: TGreeter_SayHelloToAllClientStream;
    function SayHelloToAll(const AOptions: TGrpcOptions): TGreeter_SayHelloToAllClientStream;
    // Both ways at once: an answer to each line as it comes.
    function Chat: TGreeter_ChatClientStream;
    function Chat(const AOptions: TGrpcOptions): TGreeter_ChatClientStream;
    property Channel: TGrpcChannel read FChannel;
  end;

const
  { TLanguage }
  LANGUAGE_ENGLISH = 0;
  LANGUAGE_SPANISH = 1;
  LANGUAGE_FRENCH = 2;

const
  Greeter_Service = 'greet.Greeter';

implementation

{ THelloRequest }

class function THelloRequest.ProtoName: string;
begin
  Result := 'greet.HelloRequest';
end;

procedure THelloRequest.Clear;
begin
  inherited Clear;
  Name := '';
  Language := 0;
end;

procedure THelloRequest.WriteTo(AWriter: TProtoWriter);
begin
  if Name <> '' then
    AWriter.WriteString(1, Name);
  if Language <> 0 then
    AWriter.WriteInt32(2, Language);
  AWriter.Add(UnknownFields);
end;

procedure THelloRequest.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Name := AReader.AsString;
      16: Language := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ THelloReply }

class function THelloReply.ProtoName: string;
begin
  Result := 'greet.HelloReply';
end;

procedure THelloReply.Clear;
begin
  inherited Clear;
  Text := '';
  UpFor := nil;
end;

procedure THelloReply.WriteTo(AWriter: TProtoWriter);
begin
  if Text <> '' then
    AWriter.WriteString(1, Text);
  AWriter.WriteMessage(2, UpFor);
  AWriter.Add(UnknownFields);
end;

procedure THelloReply.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Text := AReader.AsString;
      18:
        begin
          if UpFor = nil then
            UpFor := google_protobuf_duration_pb.TDuration.Create;
          AReader.ReadMessage(UpFor);
        end;
    else
      KeepUnknown(AReader);
    end;
end;

{ TCountdownRequest }

class function TCountdownRequest.ProtoName: string;
begin
  Result := 'greet.CountdownRequest';
end;

procedure TCountdownRequest.Clear;
begin
  inherited Clear;
  From := 0;
  PauseMs := 0;
end;

procedure TCountdownRequest.WriteTo(AWriter: TProtoWriter);
begin
  if From <> 0 then
    AWriter.WriteInt32(1, From);
  if PauseMs <> 0 then
    AWriter.WriteInt32(2, PauseMs);
  AWriter.Add(UnknownFields);
end;

procedure TCountdownRequest.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: From := AReader.AsInt32;
      16: PauseMs := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ TCountdownReply }

class function TCountdownReply.ProtoName: string;
begin
  Result := 'greet.CountdownReply';
end;

procedure TCountdownReply.Clear;
begin
  inherited Clear;
  Number := 0;
end;

procedure TCountdownReply.WriteTo(AWriter: TProtoWriter);
begin
  if Number <> 0 then
    AWriter.WriteInt32(1, Number);
  AWriter.Add(UnknownFields);
end;

procedure TCountdownReply.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      8: Number := AReader.AsInt32;
    else
      KeepUnknown(AReader);
    end;
end;

{ TChatLine }

class function TChatLine.ProtoName: string;
begin
  Result := 'greet.ChatLine';
end;

procedure TChatLine.Clear;
begin
  inherited Clear;
  Text := '';
end;

procedure TChatLine.WriteTo(AWriter: TProtoWriter);
begin
  if Text <> '' then
    AWriter.WriteString(1, Text);
  AWriter.Add(UnknownFields);
end;

procedure TChatLine.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Text := AReader.AsString;
    else
      KeepUnknown(AReader);
    end;
end;

{ TGreeterServer }

function TGreeterServer.SayHello(ACall: TGrpcServerCall; ARequest: THelloRequest; AReply: THelloReply): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'greet.Greeter.SayHello is not there');
end;

procedure TGreeterServer.HandleSayHello(ACall: TGrpcServerCall);
var
  LRequest: THelloRequest owned;
  LReply: THelloReply owned;
begin
  LRequest := THelloRequest.Create;
  ACall.ReceiveOnly(LRequest);
  LReply := THelloReply.Create;
  scope
    spawn SayHello(ACall, LRequest, LReply);
  end;
  ACall.Send(LReply);
end;

function TGreeterServer.Countdown(AStream: TGreeter_CountdownServerStream; ARequest: TCountdownRequest): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'greet.Greeter.Countdown is not there');
end;

procedure TGreeterServer.HandleCountdown(ACall: TGrpcServerCall);
var
  LStream: TGreeter_CountdownServerStream;
  LRequest: TCountdownRequest owned;
begin
  LStream.Call := ACall;
  LRequest := TCountdownRequest.Create;
  ACall.ReceiveOnly(LRequest);
  scope
    spawn Countdown(LStream, LRequest);
  end;
end;

function TGreeterServer.SayHelloToAll(AStream: TGreeter_SayHelloToAllServerStream; AReply: THelloReply): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'greet.Greeter.SayHelloToAll is not there');
end;

procedure TGreeterServer.HandleSayHelloToAll(ACall: TGrpcServerCall);
var
  LStream: TGreeter_SayHelloToAllServerStream;
  LReply: THelloReply owned;
begin
  LStream.Call := ACall;
  LReply := THelloReply.Create;
  scope
    spawn SayHelloToAll(LStream, LReply);
  end;
  ACall.Send(LReply);
end;

function TGreeterServer.Chat(AStream: TGreeter_ChatServerStream): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'greet.Greeter.Chat is not there');
end;

procedure TGreeterServer.HandleChat(ACall: TGrpcServerCall);
var
  LStream: TGreeter_ChatServerStream;
begin
  LStream.Call := ACall;
  scope
    spawn Chat(LStream);
  end;
end;

procedure TGreeterServer.Register(AServer: TGrpcServer);
begin
  AServer.Add('/greet.Greeter/SayHello', procedure(ACall: TGrpcServerCall) => HandleSayHello(ACall));
  AServer.Add('/greet.Greeter/Countdown', procedure(ACall: TGrpcServerCall) => HandleCountdown(ACall));
  AServer.Add('/greet.Greeter/SayHelloToAll', procedure(ACall: TGrpcServerCall) => HandleSayHelloToAll(ACall));
  AServer.Add('/greet.Greeter/Chat', procedure(ACall: TGrpcServerCall) => HandleChat(ACall));
end;

{ TGreeterClient }

constructor TGreeterClient.Create(AChannel: TGrpcChannel);
begin
  inherited Create;
  FChannel := AChannel;
end;

procedure TGreeterClient.SayHello(ARequest: THelloRequest; AReply: THelloReply);
begin
  FChannel.Call('/greet.Greeter/SayHello', ARequest, AReply);
end;

procedure TGreeterClient.SayHello(ARequest: THelloRequest; AReply: THelloReply; const AOptions: TGrpcOptions);
begin
  FChannel.Call('/greet.Greeter/SayHello', ARequest, AReply, AOptions);
end;

function TGreeterClient.Countdown(ARequest: TCountdownRequest): TGreeter_CountdownClientStream;
begin
  Result := TGreeter_CountdownClientStream.Create(FChannel.Open('/greet.Greeter/Countdown'));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

function TGreeterClient.Countdown(ARequest: TCountdownRequest; const AOptions: TGrpcOptions): TGreeter_CountdownClientStream;
begin
  Result := TGreeter_CountdownClientStream.Create(FChannel.Open('/greet.Greeter/Countdown', AOptions));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

function TGreeterClient.SayHelloToAll: TGreeter_SayHelloToAllClientStream;
begin
  Result := TGreeter_SayHelloToAllClientStream.Create(FChannel.Open('/greet.Greeter/SayHelloToAll'));
end;

function TGreeterClient.SayHelloToAll(const AOptions: TGrpcOptions): TGreeter_SayHelloToAllClientStream;
begin
  Result := TGreeter_SayHelloToAllClientStream.Create(FChannel.Open('/greet.Greeter/SayHelloToAll', AOptions));
end;

function TGreeterClient.Chat: TGreeter_ChatClientStream;
begin
  Result := TGreeter_ChatClientStream.Create(FChannel.Open('/greet.Greeter/Chat'));
end;

function TGreeterClient.Chat(const AOptions: TGrpcOptions): TGreeter_ChatClientStream;
begin
  Result := TGreeter_ChatClientStream.Create(FChannel.Open('/greet.Greeter/Chat', AOptions));
end;

end.
