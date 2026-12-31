{ Made by p3proto from bench.proto: change that file, not this one. }
unit bench_pb;

{$H+}

interface

uses threading, protobuf, netgrpc;

type
  TLine = class;
  TOrder = class;
  TChunk = class;

  TLine = class(TProtoMessage)
  public
    Item: string;
    Count: Integer;
    Price: Int64;
    Weight: Double;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TOrder = class(TProtoMessage)
  public
    Id: Int64;
    Customer: string;
    Lines: array of TLine owned;
    Tags: array of Integer;
    Paid: Boolean;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TChunk = class(TProtoMessage)
  public
    Data: string;
    class function ProtoName: string; override;
    procedure Clear; override;
    procedure WriteTo(AWriter: TProtoWriter); override;
    procedure MergeFrom(AReader: TProtoReader); override;
  end;

  TBench_DownServerStream = specialize TGrpcServerStream<TChunk, TChunk>;
  TBench_DownClientStream = specialize TGrpcClientStream<TChunk, TChunk>;
  TBench_UpServerStream = specialize TGrpcServerStream<TChunk, TChunk>;
  TBench_UpClientStream = specialize TGrpcClientStream<TChunk, TChunk>;

  { For a server: override the methods, and Register an object of it. They run
    at the same time, for different calls. One that is not overridden answers
    UNIMPLEMENTED. }
  TBenchServer = class
  private
    procedure HandleEcho(ACall: TGrpcServerCall);
    procedure HandleDown(ACall: TGrpcServerCall);
    procedure HandleUp(ACall: TGrpcServerCall);
  public
    function Echo(ACall: TGrpcServerCall; ARequest: TOrder; AReply: TOrder): async; virtual;
    function Down(AStream: TBench_DownServerStream; ARequest: TChunk): async; virtual;
    function Up(AStream: TBench_UpServerStream; AReply: TChunk): async; virtual;
    { (free it after AServer) }
    procedure Register(AServer: TGrpcServer);
  end;

  { For a client: calls through AChannel, which stays the program's. }
  TBenchClient = class
  private
    FChannel: TGrpcChannel;
  public
    constructor Create(AChannel: TGrpcChannel);
    procedure Echo(ARequest: TOrder; AReply: TOrder);
    procedure Echo(ARequest: TOrder; AReply: TOrder; const AOptions: TGrpcOptions);
    function Down(ARequest: TChunk): TBench_DownClientStream;
    function Down(ARequest: TChunk; const AOptions: TGrpcOptions): TBench_DownClientStream;
    function Up: TBench_UpClientStream;
    function Up(const AOptions: TGrpcOptions): TBench_UpClientStream;
    property Channel: TGrpcChannel read FChannel;
  end;

const
  Bench_Service = 'bench.Bench';

implementation

{ TLine }

class function TLine.ProtoName: string;
begin
  Result := 'bench.Line';
end;

procedure TLine.Clear;
begin
  inherited Clear;
  Item := '';
  Count := 0;
  Price := 0;
  Weight := 0;
end;

procedure TLine.WriteTo(AWriter: TProtoWriter);
begin
  if Item <> '' then
    AWriter.WriteString(1, Item);
  if Count <> 0 then
    AWriter.WriteInt32(2, Count);
  if Price <> 0 then
    AWriter.WriteInt64(3, Price);
  if DoubleToBits(Weight) <> 0 then
    AWriter.WriteDouble(4, Weight);
  AWriter.Add(UnknownFields);
end;

procedure TLine.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Item := AReader.AsString;
      16: Count := AReader.AsInt32;
      24: Price := AReader.AsInt64;
      33: Weight := AReader.AsDouble;
    else
      KeepUnknown(AReader);
    end;
end;

{ TOrder }

class function TOrder.ProtoName: string;
begin
  Result := 'bench.Order';
end;

procedure TOrder.Clear;
begin
  inherited Clear;
  Id := 0;
  Customer := '';
  SetLength(Lines, 0);
  Tags := nil;
  Paid := false;
end;

procedure TOrder.WriteTo(AWriter: TProtoWriter);
var
  LIndex: Integer;
begin
  if Id <> 0 then
    AWriter.WriteInt64(1, Id);
  if Customer <> '' then
    AWriter.WriteString(2, Customer);
  for LIndex := 0 to High(Lines) do
    AWriter.WriteMessage(3, Lines[LIndex]);
  if Length(Tags) > 0 then
  begin
    AWriter.Open(4);
    for LIndex := 0 to High(Tags) do
      AWriter.AddInt64(Tags[LIndex]);
    AWriter.Close;
  end;
  if Paid then
    AWriter.WriteBool(5, Paid);
  AWriter.Add(UnknownFields);
end;

procedure TOrder.MergeFrom(AReader: TProtoReader);
var
  LCount: Integer;
begin
  while AReader.Next do
    case AReader.Tag of
      8: Id := AReader.AsInt64;
      18: Customer := AReader.AsString;
      26:
        begin
          LCount := Length(Lines);
          SetLength(Lines, LCount + 1);
          Lines[LCount] := TLine.Create;
          AReader.ReadMessage(Lines[LCount]);
        end;
      32, 34:
        begin
          LCount := Length(Tags);
          SetLength(Tags, LCount + AReader.ItemCount(0));
          while AReader.NextItem do
          begin
            Tags[LCount] := AReader.AsInt32;
            LCount := LCount + 1;
          end;
        end;
      40: Paid := AReader.AsBool;
    else
      KeepUnknown(AReader);
    end;
end;

{ TChunk }

class function TChunk.ProtoName: string;
begin
  Result := 'bench.Chunk';
end;

procedure TChunk.Clear;
begin
  inherited Clear;
  Data := '';
end;

procedure TChunk.WriteTo(AWriter: TProtoWriter);
begin
  if Data <> '' then
    AWriter.WriteBytes(1, Data);
  AWriter.Add(UnknownFields);
end;

procedure TChunk.MergeFrom(AReader: TProtoReader);
begin
  while AReader.Next do
    case AReader.Tag of
      10: Data := AReader.AsBytes;
    else
      KeepUnknown(AReader);
    end;
end;

{ TBenchServer }

function TBenchServer.Echo(ACall: TGrpcServerCall; ARequest: TOrder; AReply: TOrder): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'bench.Bench.Echo is not there');
end;

procedure TBenchServer.HandleEcho(ACall: TGrpcServerCall);
var
  LRequest: TOrder owned;
  LReply: TOrder owned;
begin
  LRequest := TOrder.Create;
  ACall.ReceiveOnly(LRequest);
  LReply := TOrder.Create;
  scope
    spawn Echo(ACall, LRequest, LReply);
  end;
  ACall.Send(LReply);
end;

function TBenchServer.Down(AStream: TBench_DownServerStream; ARequest: TChunk): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'bench.Bench.Down is not there');
end;

procedure TBenchServer.HandleDown(ACall: TGrpcServerCall);
var
  LStream: TBench_DownServerStream;
  LRequest: TChunk owned;
begin
  LStream.Call := ACall;
  LRequest := TChunk.Create;
  ACall.ReceiveOnly(LRequest);
  scope
    spawn Down(LStream, LRequest);
  end;
end;

function TBenchServer.Up(AStream: TBench_UpServerStream; AReply: TChunk): async;
begin
  raise EGrpcError.Create(gsUnimplemented, 'bench.Bench.Up is not there');
end;

procedure TBenchServer.HandleUp(ACall: TGrpcServerCall);
var
  LStream: TBench_UpServerStream;
  LReply: TChunk owned;
begin
  LStream.Call := ACall;
  LReply := TChunk.Create;
  scope
    spawn Up(LStream, LReply);
  end;
  ACall.Send(LReply);
end;

procedure TBenchServer.Register(AServer: TGrpcServer);
begin
  AServer.Add('/bench.Bench/Echo', procedure(ACall: TGrpcServerCall) => HandleEcho(ACall));
  AServer.Add('/bench.Bench/Down', procedure(ACall: TGrpcServerCall) => HandleDown(ACall));
  AServer.Add('/bench.Bench/Up', procedure(ACall: TGrpcServerCall) => HandleUp(ACall));
end;

{ TBenchClient }

constructor TBenchClient.Create(AChannel: TGrpcChannel);
begin
  inherited Create;
  FChannel := AChannel;
end;

procedure TBenchClient.Echo(ARequest: TOrder; AReply: TOrder);
begin
  FChannel.Call('/bench.Bench/Echo', ARequest, AReply);
end;

procedure TBenchClient.Echo(ARequest: TOrder; AReply: TOrder; const AOptions: TGrpcOptions);
begin
  FChannel.Call('/bench.Bench/Echo', ARequest, AReply, AOptions);
end;

function TBenchClient.Down(ARequest: TChunk): TBench_DownClientStream;
begin
  Result := TBench_DownClientStream.Create(FChannel.Open('/bench.Bench/Down'));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

function TBenchClient.Down(ARequest: TChunk; const AOptions: TGrpcOptions): TBench_DownClientStream;
begin
  Result := TBench_DownClientStream.Create(FChannel.Open('/bench.Bench/Down', AOptions));
  try
    Result.Send(ARequest);
    Result.CloseSend;
  except
    Result.Free;
    raise;
  end;
end;

function TBenchClient.Up: TBench_UpClientStream;
begin
  Result := TBench_UpClientStream.Create(FChannel.Open('/bench.Bench/Up'));
end;

function TBenchClient.Up(const AOptions: TGrpcOptions): TBench_UpClientStream;
begin
  Result := TBench_UpClientStream.Create(FChannel.Open('/bench.Bench/Up', AOptions));
end;

end.
