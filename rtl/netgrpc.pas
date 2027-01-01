{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* netgrpc - gRPC calls, over nethttp2 and protobuf. Needs --mode=objfpc.

   A server has a handler for each method, by its path. It runs in a task of
   its own for each call:

     procedure SayHello(Call: TGrpcServerCall);
     var
       Q: THelloRequest owned;
       A: THelloReply owned;
     begin
       Q := THelloRequest.Create;
       A := THelloReply.Create;
       Call.ReceiveOnly(Q);
       if Q.Name = '' then
         raise EGrpcError.Create(gsInvalidArgument, 'who are you?');
       A.Message := 'hello ' + Q.Name;
       Call.Send(A);
     end;

     S := TGrpcServer.Create;
     S.Add('/greet.Greeter/SayHello', @SayHello);
     Wait(S.Serve(NetListen(50051, 128, true)));

   A client has a channel, which makes its connection when it is needed, and
   again when it was lost. Many calls go through it at once, from any thread:

     C := TGrpcChannel.Create('127.0.0.1', 50051);
     C.Call('/greet.Greeter/SayHello', Q, A);
     C.Free;

   A call that fails raises EGrpcError, with one of gRPC's status codes:
   what the handler raised, or what went wrong on the way (gsUnavailable:
   there is no connection).

   Streams. A call may have any number of messages each way:

     while Call.Receive(Q) do          { until the client sends no more }
       Call.Send(AnswerTo(Q));

     K := C.Open('/chat.Chat/Talk', GrpcOptions(5000));     { 5 seconds }
     K.Send(Q);
     K.CloseSend;
     while K.Receive(A) do ...;        { raises the server's error }
     K.Free;

   Send waits while the other end does not read. A call ends early when its
   time is over (gsDeadlineExceeded) or either end gives it up
   (gsCancelled); the handler's task is cancelled then, whatever it waits
   for. A handler that makes calls passes its time on:
   GrpcOptions(Call.TimeLeft).

   Metadata are the headers and trailers of a call that are the program's:
   a name in small letters, and a value of printable ASCII, or of any bytes
   when the name ends in -bin.

   Messages that come compressed with gzip are taken. To send them so, set
   Compress of the channel or the server.

   Messages are those of p3proto (TProtoMessage), or any bytes, in a string. *)
unit netgrpc;

{$H+}
{$modeswitch advancedrecords}

interface

{$IFNDEF P3_OBJFPC}
uses netgrpc_needs_mode_objfpc;
{$ELSE}

uses sysutils, threading, netasync, nettls, httpstream, nethttp2, protobuf, hashes, gzip;

const
  { the largest message taken, unless MaxReceiveBytes says otherwise }
  GrpcDefaultMaxReceive = 4 * 1024 * 1024;

type
  { How a call ended; the numbers are gRPC's (gsNotFound is 5). }
  TGrpcStatus = (gsOk, gsCancelled, gsUnknown, gsInvalidArgument,
    gsDeadlineExceeded, gsNotFound, gsAlreadyExists, gsPermissionDenied,
    gsResourceExhausted, gsFailedPrecondition, gsAborted, gsOutOfRange,
    gsUnimplemented, gsInternal, gsUnavailable, gsDataLoss, gsUnauthenticated);

  { A call that did not end well. Raised in a handler, it is how the call ends
    for the client, where it is raised again. }
  EGrpcError = class(Exception)
  private
    FCode: TGrpcStatus;
    FText, FDetails: string;
  public
    { Text: for the developer of the client. Details: a google.rpc.Status,
      encoded, with more about it (unit google_rpc_status_pb), or '' }
    constructor Create(ACode: TGrpcStatus; const AText: string; const ADetails: string = '');
    property Code: TGrpcStatus read FCode;
    { (all of it: Exception's own holds 255 characters) }
    property Message: string read FText;
    property Details: string read FDetails;
  end;

  { a name and its value (of a -bin one: the bytes) }
  TGrpcPair = record
    Name, Value: string;
  end;
  TGrpcMetadata = array of TGrpcPair;

  { of a call, for who makes it: GrpcOptions }
  TGrpcOptions = record
    TimeoutMs: Integer;             { all of the call (-1: no limit) }
    Metadata: TGrpcMetadata;
    procedure Add(const Name, Value: string);
  end;

  { One call, at either end: messages both ways. What waits here parks the
    task; one task may receive while another sends. Each raises EGrpcError
    when the call is over before its time, and EOperationCancelled when the
    task itself is cancelled. }
  TGrpcCall = class
  private
    FStream: THttpStream;
    FMax: Integer;
    FPart: string;                  { bytes that came; used up to FUsed }
    FUsed: Integer;
    FRefused: Boolean;              { (client) the server did nothing of it }
    FStatus: TGrpcStatus;           { how it ended, or gsCancelled }
    FGzip: Boolean;                 { the headers sent say grpc-encoding: gzip }
    FWasCompressed: Boolean;
    procedure Stop(Status: TGrpcStatus; const Why: string);
    procedure Failed(E: Exception);
    function Before: Boolean; virtual;
    function More: Boolean;
    function Take(N: Integer; out S: string): Integer;
    procedure Cut; virtual;
    { the grpc-encoding that the other end stated }
    function Encoding: string; virtual; abstract;
    { ends the call for a compression that is not known here }
    procedure BadEncoding(const Name: string); virtual; abstract;
    { before a message is sent }
    procedure Ready; virtual;
    function Expanded(const Msg: string): string;
    function Framed(const Msg: string): string;
    procedure AtEnd; virtual;
    procedure Put(const Bytes: string; Last: Boolean); virtual;
  public
    { Send compresses (gzip) what gets smaller by it. As the server or the
      channel has it; a server's handler may turn it on before the first Send,
      and either end may turn it off, and on again, between messages. Not for
      messages that hold a secret beside a text that others choose: the size
      tells about it }
    Compress: Boolean;
    destructor Destroy; override;
    { the next message; False when the other end has sent its last }
    function Receive(out Msg: string): Boolean;
    function Receive(Msg: TProtoMessage): Boolean;
    { the message of a call that has one only; it is an error if there is none
      or a second one }
    function ReceiveOnly: string;
    procedure ReceiveOnly(Msg: TProtoMessage);
    procedure Send(const Msg: string);
    procedure Send(Msg: TProtoMessage);
    { the ms until its deadline (at least 0), or -1 if it has none }
    function TimeLeft: Integer;
    { the last message received came compressed }
    property WasCompressed: Boolean read FWasCompressed;
    property Stream: THttpStream read FStream;
  end;

  { A call, for its handler. }
  TGrpcServerCall = class(TGrpcCall)
  private
    FMethod: string;
    FAnswered: Boolean;             { the headers were sent }
    FHeaders, FTrailers: THttpHeaders;
    function Encoding: string; override;
    procedure BadEncoding(const Name: string); override;
    procedure Ready; override;
    procedure Finish(Status: TGrpcStatus; const Text, Details: string);
  public
    { its path: /package.Service/Method }
    property Method: string read FMethod;
    { what the client sent with the call: the first with this name ('' if
      absent), or all }
    function Metadata(const Name: string): string;
    function AllMetadata: TGrpcMetadata;
    { sent to it before the first message (SendHeaders, or the first Send,
      sends them), and at the end }
    procedure SetHeader(const Name, Value: string);
    procedure SetTrailer(const Name, Value: string);
    procedure SendHeaders;
    { the client gave it up, or its time is over (a handler that waits is
      told by an exception; one that computes for long asks) }
    function Cancelled: Boolean;
  end;

  { Answers a call: receives the messages, sends the answer's. The call ends
    well when it returns; with the error's status when it raises EGrpcError,
    and with gsUnknown at any other exception, whose text stays here. }
  TGrpcHandler = reference to procedure(Call: TGrpcServerCall);
  TGrpcErrorProc = reference to procedure(Call: TGrpcServerCall; E: Exception);
  TGrpcAround = reference to procedure(Call: TGrpcServerCall; Next: TGrpcHandler);

  TGrpcMethod = class
    Path: string;
    Handler: TGrpcHandler;
    Next: TGrpcMethod owned;
  end;

  { The methods of a server. Add them all before it serves; free it after. }
  TGrpcServer = class
  private
    FMethods: array[0..127] of TGrpcMethod owned;
    function Find(const Path: string): TGrpcMethod;
    procedure Run(Call: TGrpcServerCall; Handler: TGrpcHandler);
  public
    { a larger message ends the call with gsResourceExhausted }
    MaxReceiveBytes: Integer;
    { compress the answers, for clients that take gzip }
    Compress: Boolean;
    { an exception that is not an EGrpcError ended a call: for a log. It may
      be called from several threads at once }
    OnError: TGrpcErrorProc;
    { runs in place of each call's handler, which is Next: Next(Call) goes on,
      and raising EGrpcError refuses the call. For authentication and logs }
    Around: TGrpcAround;
    constructor Create;
    { Path: /package.Service/Method, as the .proto file spells them }
    procedure Add(const Path: string; Handler: TGrpcHandler);
    { answers one request, for a server that has others too: call it from that
      one's handler. What carries the stream does not matter }
    procedure Answer(Stream: THttpStream);
    { Serves the connections of Listener (on the pool); does not return.
      With TLS, Config.AlpnProtocols has to have 'h2'. }
    function Serve(Listener: TSocket): async;
    function ServeTls(Listener: TSocket; Config: TTlsServerConfig): async;
  end;

  TGrpcLink = class;

  { a connection, and the calls that use it }
  TGrpcLine = class
  private
    FClient: THttp2Client;
    FUses: Integer;                 { calls, and one more while it is the current one }
    FNext: TGrpcLine;               { of the link's }
  public
    destructor Destroy; override;
  end;

  { A call, for who makes it. When the server has ended it, Receive gives the
    messages that came and then raises its error, if it is one; so does Send.
    What is sent to a server that has ended the call well is dropped (Over).
    Freeing a call cancels it if it is not over. }
  TGrpcClientCall = class;
  TGrpcEndProc = reference to procedure(Call: TGrpcClientCall; Status: TGrpcStatus);
  TGrpcStartProc = reference to procedure(const Path: string; var Options: TGrpcOptions);

  TGrpcClientCall = class(TGrpcCall)
  private
    FMethod: string;
    FOnEnd: TGrpcEndProc;
    FLink: TGrpcLink;
    FLine: TGrpcLine;
    FSaidAll, FOver, FChecked: Boolean;
    FEnded: Boolean;                { the server said how it ended }
    function HasMessages(const H: THttpHeaders): Boolean;
    function Before: Boolean; override;
    procedure Cut; override;
    function Encoding: string; override;
    procedure BadEncoding(const Name: string); override;
    procedure AtEnd; override;
    procedure Put(const Bytes: string; Last: Boolean); override;
  public
    destructor Destroy; override;
    { there is no more to send }
    procedure CloseSend;
    { gives it up }
    procedure Cancel;
    { what the server sent before its first message (waits for it), and at the
      end (after Receive gave False, or raised): the first with this name (''
      if absent), or all }
    function Header(const Name: string): string;
    function AllHeaders: TGrpcMetadata;
    function Trailer(const Name: string): string;
    function AllTrailers: TGrpcMetadata;
    property Method: string read FMethod;
    { the server ended it before it had everything }
    property Over: Boolean read FOver;
  end;

  { what a channel and its calls share: the last one frees it }
  TGrpcLink = class
  private
    FHost: string;
    FPort: Integer;
    FTls: Boolean;
    FConfig: TTlsClientConfig;
    FLock, FChange: Pointer;
    FRefs: Integer;
    FLine: TGrpcLine;               { the one for new calls }
    FLines: TGrpcLine;              { all of them: calls may go on after a GOAWAY }
    FConnecting, FClosed: Boolean;
    FAttempts: Integer;             { that have ended }
    FFailure: string;               { of the last one }
    procedure Retain;
    procedure Release;
    procedure Drop(Line: TGrpcLine);
    function Connect: THttp2Client;
    function Borrow: TGrpcLine;
    procedure Start(Call: TGrpcClientCall; const Headers: THttpHeaders);
    function Starting(Call: TGrpcClientCall; const Headers: THttpHeaders): async;
    procedure Close;
  public
    constructor Create;
    destructor Destroy; override;
  end;

  { The streams of one method, for its handler and for who calls it, with the
    types of its messages: in the units that p3proto writes for services. }
  generic TGrpcServerStream<TIn, TOut> = record
    Call: TGrpcServerCall;
    { False when the client has sent its last }
    function Receive(Msg: TIn): Boolean;
    procedure Send(Msg: TOut);
  end;

  { Freeing it cancels the call if it is not over. }
  generic TGrpcClientStream<TIn, TOut> = class
  private
    FCall: TGrpcClientCall owned;
  public
    constructor Create(ACall: TGrpcClientCall);
    procedure Send(Msg: TOut);
    { there is no more to send }
    procedure CloseSend;
    { False when the server has ended the call; EGrpcError when with an error }
    function Receive(Msg: TIn): Boolean;
    { the answer of a method that has one message for it: after CloseSend }
    procedure ReceiveOnly(Msg: TIn);
    { its metadata, Cancel, TimeLeft... }
    property Call: TGrpcClientCall read FCall;
  end;

  { The calls to one server, from any thread. }
  TGrpcChannel = class
  private
    FLink: TGrpcLink;
    function Begin_(const Path: string; const Options: TGrpcOptions;
                    DeadlineAt: Int64): TGrpcClientCall;
  public
    { a larger message ends the call with gsResourceExhausted }
    MaxReceiveBytes: Integer;
    { compress the requests: only for a server that is known to take gzip
      (one that does not ends the call with gsUnimplemented). Answers may come
      compressed in any case }
    Compress: Boolean;
    { before each call: may add metadata (a token) or change its time }
    OnStart: TGrpcStartProc;
    { when a call is freed: how it ended (gsCancelled: before its end) }
    OnEnd: TGrpcEndProc;
    { nothing is sent until the first call }
    constructor Create(const Host: string; Port: Integer);
    { with TLS. Config (kept, not freed) has to have 'h2' in AlpnProtocols; nil:
      one that verifies the server with the system's roots }
    constructor CreateTls(const Host: string; Port: Integer; Config: TTlsClientConfig = nil);
    { cancels the calls that are not over }
    destructor Destroy; override;
    { One message there, and one back. Path: /package.Service/Method. }
    function Call(const Path, Request: string): string;
    procedure Call(const Path: string; Request, Reply: TProtoMessage);
    function Call(const Path, Request: string; const Options: TGrpcOptions): string;
    procedure Call(const Path: string; Request, Reply: TProtoMessage;
                   const Options: TGrpcOptions);
    { Starts a call: send, and receive. Free it. }
    function Open(const Path: string): TGrpcClientCall;
    function Open(const Path: string; const Options: TGrpcOptions): TGrpcClientCall;
  end;

{ TimeoutMs: -1 for no limit }
function GrpcOptions(TimeoutMs: Integer): TGrpcOptions;
{ NOT_FOUND for gsNotFound }
function GrpcStatusName(Status: TGrpcStatus): string;
{ what a client makes of an answer that has no grpc-status: by the HTTP
  status, or by why its stream ended }
function GrpcStatusOfHttp(Status: Integer): TGrpcStatus;
function GrpcStatusOfBroken(Why: THttpBroken): TGrpcStatus;
{ grpc-message: percent-encoded (what is not valid there stays as it is) }
function GrpcEncodeMessage(const S: string): string;
function GrpcDecodeMessage(const S: string): string;
{ grpc-timeout: 5000m. In ms, rounded up; -1 if it is not valid }
function GrpcEncodeTimeout(Ms: Integer): string;
function GrpcDecodeTimeout(const S: string): Integer;
{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

const
  ContentType = 'application/grpc';
  UserAgent = 'grpc-pascal-p3/1.0';
  { grpc-accept-encoding }
  Accepted = 'identity,gzip';
  { a shorter message is not worth it }
  MinCompress = 100;
  TimeIsOver = 'the time for the call is over';

function pas_atomic_add32(p: Pointer; d: LongInt): LongInt; cdecl; external name '__pas_atomic_add32';

{ ---- statuses ---- }

constructor EGrpcError.Create(ACode: TGrpcStatus; const AText: string; const ADetails: string);
begin
  inherited Create(AText);
  FCode := ACode;
  FText := AText;
  FDetails := ADetails;
end;

function GrpcStatusName(Status: TGrpcStatus): string;
begin
  Result := case Status of
    gsOk: 'OK';
    gsCancelled: 'CANCELLED';
    gsUnknown: 'UNKNOWN';
    gsInvalidArgument: 'INVALID_ARGUMENT';
    gsDeadlineExceeded: 'DEADLINE_EXCEEDED';
    gsNotFound: 'NOT_FOUND';
    gsAlreadyExists: 'ALREADY_EXISTS';
    gsPermissionDenied: 'PERMISSION_DENIED';
    gsResourceExhausted: 'RESOURCE_EXHAUSTED';
    gsFailedPrecondition: 'FAILED_PRECONDITION';
    gsAborted: 'ABORTED';
    gsOutOfRange: 'OUT_OF_RANGE';
    gsUnimplemented: 'UNIMPLEMENTED';
    gsInternal: 'INTERNAL';
    gsUnavailable: 'UNAVAILABLE';
    gsDataLoss: 'DATA_LOSS';
    gsUnauthenticated: 'UNAUTHENTICATED';
  end;
end;

{ (grpc's doc/http-grpc-status-mapping.md; 200 is unknown: a call that ended
  well says so in grpc-status) }
function GrpcStatusOfHttp(Status: Integer): TGrpcStatus;
begin
  case Status of
    400: Result := gsInternal;
    401: Result := gsUnauthenticated;
    403: Result := gsPermissionDenied;
    404: Result := gsUnimplemented;
    429, 502, 503, 504: Result := gsUnavailable;
  else
    Result := gsUnknown;
  end;
end;

{ (doc/PROTOCOL-HTTP2.md, "Errors") }
function GrpcStatusOfBroken(Why: THttpBroken): TGrpcStatus;
begin
  case Why of
    hbRefused: Result := gsUnavailable;
    hbCancelled: Result := gsCancelled;
    hbOverload: Result := gsResourceExhausted;
    hbSecurity: Result := gsPermissionDenied;
  else
    Result := gsInternal;
  end;
end;

function GrpcEncodeMessage(const S: string): string;
const
  Digits = '0123456789ABCDEF';
var
  b: THttp2Buffer;
  i: Integer;
begin
  b.Clear;
  for i := 1 to Length(S) do
    if (S[i] in [' '..'~']) and (S[i] <> '%') then
      b.AddByte(Ord(S[i]))
    else
    begin
      b.AddByte(Ord('%'));
      b.AddByte(Ord(Digits[Ord(S[i]) shr 4 + 1]));
      b.AddByte(Ord(Digits[Ord(S[i]) and 15 + 1]));
    end;
  Result := b.Take;
end;

function HexDigit(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
  else
    Result := -1;
  end;
end;

function GrpcDecodeMessage(const S: string): string;
var
  b: THttp2Buffer;
  i: Integer;
begin
  b.Clear;
  i := 1;
  while i <= Length(S) do
  begin
    if (S[i] = '%') and (i + 2 <= Length(S)) and (HexDigit(S[i + 1]) >= 0) and
       (HexDigit(S[i + 2]) >= 0) then
    begin
      b.AddByte(HexDigit(S[i + 1]) * 16 + HexDigit(S[i + 2]));
      i := i + 3;
    end
    else
    begin
      b.AddByte(Ord(S[i]));
      i := i + 1;
    end;
  end;
  Result := b.Take;
end;

{ the value of a -bin header: base64, whose = at the end may be missing (and
  is, in what we send) }
function EncodeBin(const S: string): string;
begin
  Result := Base64Encode(S);
  while (Result <> '') and (Result[Length(Result)] = '=') do
    SetLength(Result, Length(Result) - 1);
end;

function DecodeBin(const S: string; out Bytes: string): Boolean;
var
  t: string;
begin
  t := S;
  while Length(t) mod 4 <> 0 do
    t := t + '=';
  Bytes := '';
  Result := Base64Decode(t, Bytes);
  if not Result then
    Bytes := '';
end;

function GrpcEncodeTimeout(Ms: Integer): string;
begin
  { (8 digits at most) }
  if Ms <= 99999999 then
    Result := IntToStr(Ms) + 'm'
  else
    Result := IntToStr((Int64(Ms) + 999) div 1000) + 'S';
end;

function GrpcDecodeTimeout(const S: string): Integer;
var
  i: Integer;
  n: Int64;
begin
  if (Length(S) < 2) or (Length(S) > 9) then
    exit(-1);
  n := 0;
  for i := 1 to Length(S) - 1 do
  begin
    if not (S[i] in ['0'..'9']) then
      exit(-1);
    n := n * 10 + Ord(S[i]) - Ord('0');
  end;
  case S[Length(S)] of
    'H': n := n * 3600000;
    'M': n := n * 60000;
    'S': n := n * 1000;
    'm': ;
    'u': n := (n + 999) div 1000;
    'n': n := (n + 999999) div 1000000;
  else
    exit(-1);
  end;
  if n > MaxInt then
    n := MaxInt;                   { (24 days) }
  Result := Integer(n);
end;

{ ---- metadata ---- }

function IsBin(const Name: string): Boolean;
begin
  Result := Copy(Name, Length(Name) - 3, 4) = '-bin';
end;

{ Name and Value as a header }
function MetadataHeader(const Name, Value: string): THttpHeader;
var
  i: Integer;
begin
  for i := 1 to Length(Name) do
    if not (Name[i] in ['a'..'z', '0'..'9', '-', '_', '.']) then
      raise EGrpcError.Create(gsInternal, 'netgrpc: "' + Name +
                              '" is not a name for metadata (small letters, digits, - _ .)');
  if (Name = '') or (Copy(Name, 1, 5) = 'grpc-') or (Name = 'te') or (Name = 'content-type') then
    raise EGrpcError.Create(gsInternal, 'netgrpc: the metadata "' + Name + '" is gRPC''s own');
  if IsBin(Name) then
    exit(HttpHeader(Name, EncodeBin(Value)));
  for i := 1 to Length(Value) do
    if not (Value[i] in [' '..'~']) then
      raise EGrpcError.Create(gsInternal, 'netgrpc: the value of "' + Name +
                              '" is not printable ASCII (name it ' + Name + '-bin to send any bytes)');
  Result := HttpHeader(Name, Trim(Value));
end;

{ the program's of these headers. Values of a -bin one may come joined with
  commas; one that is not base64 is left out. }
function MetadataOf(const Headers: THttpHeaders): TGrpcMetadata;
var
  i, k: Integer;
  rest, value: string;

  procedure Add(const Name, Value: string);
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)].Name := Name;
    Result[High(Result)].Value := Value;
  end;

begin
  Result := nil;
  for i := 0 to High(Headers) do
  begin
    if (Copy(Headers[i].Name, 1, 1) = ':') or (Copy(Headers[i].Name, 1, 5) = 'grpc-') or
       (Headers[i].Name = 'te') or (Headers[i].Name = 'content-type') then
      continue;
    if not IsBin(Headers[i].Name) then
    begin
      Add(Headers[i].Name, Headers[i].Value);
      continue;
    end;
    rest := Headers[i].Value + ',';
    k := Pos(',', rest);
    while k > 0 do
    begin
      if DecodeBin(Trim(Copy(rest, 1, k - 1)), value) then
        Add(Headers[i].Name, value);
      Delete(rest, 1, k);
      k := Pos(',', rest);
    end;
  end;
end;

function FirstOf(const Data: TGrpcMetadata; const Name: string): string;
var
  i: Integer;
begin
  for i := 0 to High(Data) do
    if Data[i].Name = Name then
      exit(Data[i].Value);
  Result := '';
end;

procedure TGrpcOptions.Add(const Name, Value: string);
begin
  SetLength(Metadata, Length(Metadata) + 1);
  Metadata[High(Metadata)].Name := Name;
  Metadata[High(Metadata)].Value := Value;
end;

function GrpcOptions(TimeoutMs: Integer): TGrpcOptions;
begin
  Result.TimeoutMs := TimeoutMs;
  Result.Metadata := nil;
end;

{ by GetTickCount64; 0 for none }
function DeadlineOf(TimeoutMs: Integer): Int64;
begin
  Result := 0;
  if TimeoutMs >= 0 then
    Result := GetTickCount64 + TimeoutMs;
end;

{ application/grpc, perhaps with +proto or ;... after it }
function IsGrpc(const Kind: string): Boolean;
begin
  Result := (LowerCase(Copy(Kind, 1, Length(ContentType))) = ContentType) and
            ((Length(Kind) = Length(ContentType)) or
             (Kind[Length(ContentType) + 1] in ['+', ';', ' ']));
end;

{ ---- messages in a stream ---- }

function Prefixed(const Msg: string; Flag: Char): string;
var
  n: Integer;
begin
  n := Length(Msg);
  SetLength(Result, n + 5);
  Result[1] := Flag;
  Result[2] := Chr(n shr 24 and 255);
  Result[3] := Chr(n shr 16 and 255);
  Result[4] := Chr(n shr 8 and 255);
  Result[5] := Chr(n and 255);
  if n > 0 then
    Move(Msg[1], Result[6], n);
end;

{ Msg as it is sent }
function TGrpcCall.Framed(const Msg: string): string;
var
  small: string;
begin
  if Compress and FGzip and (Length(Msg) > MinCompress) then
  begin
    small := GzipCompress(Msg);
    if Length(small) < Length(Msg) then
      exit(Prefixed(small, #1));
  end;
  Result := Prefixed(Msg, #0);
end;

{ a message that came compressed }
function TGrpcCall.Expanded(const Msg: string): string;
begin
  Result := '';
  try
    Result := GzipDecompress(Msg, FMax);
  except
    on E: EGzipTooLarge do
      Stop(gsResourceExhausted, 'netgrpc: a compressed message of more than ' +
                                IntToStr(FMax) + ' bytes, the limit');
    on E: EGzipError do
      Stop(gsInternal, 'netgrpc: a compressed message: ' + E.Message);
  end;
end;

destructor TGrpcCall.Destroy;
begin
  inherited Destroy;
end;

{ it ends here }
procedure TGrpcCall.Stop(Status: TGrpcStatus; const Why: string);
begin
  FStatus := Status;
  raise EGrpcError.Create(Status, Why);
end;

function TGrpcCall.TimeLeft: Integer;
var
  left: Int64;
begin
  if FStream.DeadlineAt = 0 then
    exit(-1);
  left := FStream.DeadlineAt - GetTickCount64;
  if left < 0 then
    left := 0;
  Result := Integer(left);
end;

{ E ended a wait: what it is for gRPC }
procedure TGrpcCall.Failed(E: Exception);
var
  s: EHttpStreamBroken;
begin
  if E is EHttpStreamTimeout then
  begin
    FStream.Cancel;
    Stop(gsDeadlineExceeded, TimeIsOver);
  end;
  { (the other end may have seen it first) }
  if (E is EHttpStreamBroken) and (EHttpStreamBroken(E).Why = hbCancelled) and
     (TimeLeft = 0) then
    Stop(gsDeadlineExceeded, TimeIsOver);
  if E is EHttpStreamBroken then
  begin
    s := EHttpStreamBroken(E);
    if s.Why = hbRefused then
      FRefused := true;
    if s.Lost then
      Stop(gsUnavailable, E.Message);
    Stop(GrpcStatusOfBroken(s.Why), E.Message);
  end;
  Stop(gsInternal, E.Message);
end;

{ before the first message: False if there are none }
function TGrpcCall.Before: Boolean;
begin
  Result := true;
end;

{ more bytes in FPart (which was used); False at the end }
function TGrpcCall.More: Boolean;
begin
  FUsed := 0;
  FPart := '';
  try
    FPart := FStream.Read;
  except
    on E: EHttpStreamError do
      Failed(E);
  end;
  Result := FPart <> '';
end;

{ the next N bytes: how many there were }
function TGrpcCall.Take(N: Integer; out S: string): Integer;
var
  all: THttp2Buffer;
  k: Integer;
begin
  if Length(FPart) - FUsed >= N then
  begin
    S := Copy(FPart, FUsed + 1, N);
    FUsed := FUsed + N;
    exit(N);
  end;
  all.Clear;
  while all.Count < N do
  begin
    if (FUsed = Length(FPart)) and not More then
      break;
    k := Length(FPart) - FUsed;
    if k > N - all.Count then
      k := N - all.Count;
    all.Add(Copy(FPart, FUsed + 1, k));
    FUsed := FUsed + k;
  end;
  Result := all.Count;
  S := all.Take;
end;

{ the other end stopped in the middle of a message }
procedure TGrpcCall.Cut;
begin
  Stop(gsInternal, 'netgrpc: the messages end in the middle of one');
end;

procedure TGrpcCall.AtEnd;
begin
end;

function TGrpcCall.Receive(out Msg: string): Boolean;
var
  h, how: string;
  n: Integer;
  size: Int64;
begin
  Msg := '';
  n := 0;
  if Before then
    n := Take(5, h);
  if n = 0 then
  begin
    AtEnd;
    exit(false);
  end;
  if n < 5 then
    Cut;
  if h[1] = #1 then
  begin
    how := LowerCase(Encoding);
    if (how = '') or (how = 'identity') then
      Stop(gsInternal, 'netgrpc: a compressed message, without a grpc-encoding');
    if how <> 'gzip' then
      BadEncoding(how);
  end
  else if h[1] <> #0 then
    Stop(gsInternal, 'netgrpc: a message that starts with ' + IntToStr(Ord(h[1])));
  size := Int64(Ord(h[2])) shl 24 + Ord(h[3]) shl 16 + Ord(h[4]) shl 8 + Ord(h[5]);
  if size > FMax then
    Stop(gsResourceExhausted, 'netgrpc: a message of ' + IntToStr(size) +
                            ' bytes, over the limit of ' + IntToStr(FMax));
  if Take(Integer(size), Msg) < size then
    Cut;
  FWasCompressed := h[1] = #1;
  if FWasCompressed then
    Msg := Expanded(Msg);
  Result := true;
end;

function TGrpcCall.Receive(Msg: TProtoMessage): Boolean;
var
  s: string;
begin
  Result := Receive(s);
  if Result then
    try
      Msg.FromBytes(s);
    except
      on E: EProtoError do
        Stop(gsInternal, 'netgrpc: ' + E.Message);
    end;
end;

function TGrpcCall.ReceiveOnly: string;
var
  s: string;
begin
  if not Receive(Result) then
    Stop(gsUnimplemented, 'netgrpc: no message, where there has to be one');
  if Receive(s) then
    Stop(gsUnimplemented, 'netgrpc: a second message, where there has to be one');
end;

procedure TGrpcCall.ReceiveOnly(Msg: TProtoMessage);
begin
  try
    Msg.FromBytes(ReceiveOnly);
  except
    on E: EProtoError do
      Stop(gsInternal, 'netgrpc: ' + E.Message);
  end;
end;

procedure TGrpcCall.Ready;
begin
end;

procedure TGrpcCall.Put(const Bytes: string; Last: Boolean);
begin
  try
    FStream.Write(Bytes, Last);
  except
    on E: EHttpStreamError do
      Failed(E);
  end;
end;

procedure TGrpcCall.Send(const Msg: string);
begin
  Ready;
  Put(Framed(Msg), false);
end;

procedure TGrpcCall.Send(Msg: TProtoMessage);
begin
  Send(Msg.ToBytes);
end;

{ ---- a server ---- }

function TGrpcServerCall.Encoding: string;
begin
  Result := FStream.Header('grpc-encoding');
end;

{ (the client is told what it could use: grpc-accept-encoding) }
procedure TGrpcServerCall.BadEncoding(const Name: string);
begin
  Stop(gsUnimplemented, 'netgrpc: messages compressed with ' + Name + ' are not supported');
end;

procedure AddHeader(var H: THttpHeaders; const One: THttpHeader);
begin
  SetLength(H, Length(H) + 1);
  H[High(H)] := One;
end;

{ a list of names with commas }
function HasGzip(const List: string): Boolean;
begin
  Result := Pos(',gzip,', ',' + StringReplace(LowerCase(List), ' ', '', [rfReplaceAll]) + ',') > 0;
end;

procedure TGrpcServerCall.SendHeaders;
var
  h: THttpHeaders;
  i: Integer;
begin
  if FAnswered then
    exit;
  FAnswered := true;
  AddHeader(h, HttpHeader('content-type', ContentType));
  FGzip := Compress and HasGzip(FStream.Header('grpc-accept-encoding'));
  if FGzip then
    AddHeader(h, HttpHeader('grpc-encoding', 'gzip'));
  for i := 0 to High(FHeaders) do
    AddHeader(h, FHeaders[i]);
  try
    FStream.SendHeaders(200, h);
  except
    on E: EHttpStreamError do
      Failed(E);
  end;
end;

procedure TGrpcServerCall.Ready;
begin
  SendHeaders;
end;

function TGrpcServerCall.AllMetadata: TGrpcMetadata;
begin
  Result := MetadataOf(FStream.Headers);
end;

function TGrpcServerCall.Metadata(const Name: string): string;
begin
  Result := FirstOf(AllMetadata, Name);
end;

procedure TGrpcServerCall.SetHeader(const Name, Value: string);
begin
  if FAnswered then
    raise EGrpcError.Create(gsInternal, 'netgrpc: SetHeader after the headers were sent');
  AddHeader(FHeaders, MetadataHeader(Name, Value));
end;

procedure TGrpcServerCall.SetTrailer(const Name, Value: string);
begin
  AddHeader(FTrailers, MetadataHeader(Name, Value));
end;

function TGrpcServerCall.Cancelled: Boolean;
begin
  Result := FStream.Token.IsCancelled or (TimeLeft = 0);
end;

{ the end of the call: trailers, or headers only when nothing was sent }
procedure TGrpcServerCall.Finish(Status: TGrpcStatus; const Text, Details: string);
var
  h: THttpHeaders;
  i: Integer;

  procedure Add(const Name, Value: string);
  begin
    AddHeader(h, HttpHeader(Name, Value));
  end;

begin
  if not FAnswered then
  begin
    Add('content-type', ContentType);
    for i := 0 to High(FHeaders) do
      AddHeader(h, FHeaders[i]);
  end;
  Add('grpc-status', IntToStr(Ord(Status)));
  if Text <> '' then
    Add('grpc-message', GrpcEncodeMessage(Text));
  if Details <> '' then
    Add('grpc-status-details-bin', EncodeBin(Details));
  if Status = gsUnimplemented then
    Add('grpc-accept-encoding', Accepted);
  for i := 0 to High(FTrailers) do
    AddHeader(h, FTrailers[i]);
  if FAnswered then
    FStream.SendTrailers(h)
  else
    FStream.SendHeaders(200, h, true);
  FAnswered := true;
end;

constructor TGrpcServer.Create;
begin
  inherited Create;
  MaxReceiveBytes := GrpcDefaultMaxReceive;
end;

function BucketOf(const Path: string): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 1 to Length(Path) do
    Result := (Result * 31 + Ord(Path[i])) and $FFFFFF;
  Result := Result and 127;
end;

function TGrpcServer.Find(const Path: string): TGrpcMethod;
begin
  Result := FMethods[BucketOf(Path)];
  while (Result <> nil) and (Result.Path <> Path) do
    Result := Result.Next;
end;

procedure TGrpcServer.Add(const Path: string; Handler: TGrpcHandler);
var
  m: TGrpcMethod;
  b: Integer;
begin
  if (Path = '') or (Path[1] <> '/') then
    raise EGrpcError.Create(gsInternal, 'netgrpc: the path of a method is /package.Service/Method, not "' +
                            Path + '"');
  if Find(Path) <> nil then
    raise EGrpcError.Create(gsInternal, 'netgrpc: ' + Path + ' has a handler already');
  b := BucketOf(Path);
  m := TGrpcMethod.Create;
  m.Path := Path;
  m.Handler := Handler;
  m.Next := move FMethods[b];
  FMethods[b] := m;
end;

procedure TGrpcServer.Run(Call: TGrpcServerCall; Handler: TGrpcHandler);
begin
  if Assigned(Around) then
    Around(Call, Handler)
  else
    Handler(Call);
end;

procedure TGrpcServer.Answer(Stream: THttpStream);
var
  call: TGrpcServerCall;
  m: TGrpcMethod;
  timeout: string;
  ms: Integer;
begin
  if Stream.Header(':method') <> 'POST' then
  begin
    Stream.SendHeaders(405, [HttpHeader('allow', 'POST')], true);
    exit;
  end;
  if not IsGrpc(Stream.Header('content-type')) then
  begin
    Stream.SendHeaders(415, [HttpHeader('accept-post', ContentType)], true);
    exit;
  end;
  call := TGrpcServerCall.Create;
  try
    call.FStream := Stream;
    call.FMax := MaxReceiveBytes;
    call.Compress := Compress;
    call.FMethod := Stream.Header(':path');
    try
      { a proxy that does not pass on trailers takes this away }
      if LowerCase(Stream.Header('te')) <> 'trailers' then
        raise EGrpcError.Create(gsInternal, 'netgrpc: a request without te: trailers');
      m := Find(call.FMethod);
      if m = nil then
        raise EGrpcError.Create(gsUnimplemented, 'there is no method ' + call.FMethod);
      timeout := Stream.Header('grpc-timeout');
      if timeout = '' then
        Run(call, m.Handler)
      else
      begin
        ms := GrpcDecodeTimeout(timeout);
        if ms < 0 then
          raise EGrpcError.Create(gsInternal, 'netgrpc: the grpc-timeout "' + timeout + '"');
        Stream.DeadlineAt := GetTickCount64 + ms;
        if ms = 0 then
          raise EGrpcError.Create(gsDeadlineExceeded, TimeIsOver);
        scope Stream.Token.WithTimeout(ms)
          Run(call, m.Handler);
        end;
      end;
      { (for the client it is over already) }
      if call.TimeLeft = 0 then
        raise EGrpcError.Create(gsDeadlineExceeded, TimeIsOver);
      call.Finish(gsOk, '', '');
    except
      on E: EGrpcError do
        if E.Code = gsOk then
          call.Finish(gsUnknown, 'an error whose status is OK', '')
        else
          call.Finish(E.Code, E.Message, E.Details);
      on E: EHttpStreamError do
        raise;                  { the call is over: there is nobody to tell }
      on E: EOperationCancelled do
        if call.TimeLeft = 0 then
          call.Finish(gsDeadlineExceeded, TimeIsOver, '')
        else
          call.Finish(gsCancelled, 'the call was cancelled', '');
      on E: Exception do
      begin
        if Assigned(OnError) then
          OnError(call, E);
        call.Finish(gsUnknown, 'the handler failed', '');
      end;
    end;
  finally
    call.Free;
  end;
end;

function TGrpcServer.Serve(Listener: TSocket): async;
begin
  await Http2ServeAsync(Listener, procedure(S: THttp2Stream) => Answer(S));
end;

function TGrpcServer.ServeTls(Listener: TSocket; Config: TTlsServerConfig): async;
begin
  await Http2ServeTlsAsync(Listener, Config, procedure(S: THttp2Stream) => Answer(S));
end;

{ ---- a client's connections ---- }

destructor TGrpcLine.Destroy;
begin
  FClient.Free;
  inherited Destroy;
end;

constructor TGrpcLink.Create;
begin
  inherited Create;
  FLock := pas_mutex_new;
  FChange := pas_waitq_new;
  FRefs := 1;
end;

destructor TGrpcLink.Destroy;
begin
  pas_waitq_free(FChange);
  pas_mutex_free(FLock);
  inherited Destroy;
end;

procedure TGrpcLink.Retain;
begin
  pas_atomic_add32(@FRefs, 1);
end;

procedure TGrpcLink.Release;
begin
  if pas_atomic_add32(@FRefs, -1) = 0 then
    Free;
end;

{ a use of the connection less; the last one frees it (without the lock) }
procedure TGrpcLink.Drop(Line: TGrpcLine);
var
  p: TGrpcLine;
  last: Boolean;
begin
  if Line = nil then
    exit;
  pas_mutex_lock(FLock);
  Line.FUses := Line.FUses - 1;
  last := Line.FUses = 0;
  if last then
    if FLines = Line then
      FLines := Line.FNext
    else
    begin
      p := FLines;
      while p.FNext <> Line do
        p := p.FNext;
      p.FNext := Line.FNext;
    end;
  pas_mutex_unlock(FLock);
  if last then
    Line.Free;
end;

function TGrpcLink.Connect: THttp2Client;
begin
  if FTls then
    Result := Wait(Http2ConnectTls(FHost, FPort, FConfig))
  else
    Result := Wait(Http2Connect(FHost, FPort));
end;

{ A connection that takes requests, with a use more. One call connects while
  the others wait for it; if it cannot, all of them fail, and the next call
  tries again. }
function TGrpcLink.Borrow: TGrpcLine;
var
  old: TGrpcLine;
  client: THttp2Client;
  why: string;
  seen: Integer;
  mine: Boolean;
begin
  while true do
  begin
    old := nil;
    mine := false;
    pas_mutex_lock(FLock);
    try
      if FClosed then
        raise EGrpcError.Create(gsCancelled, 'netgrpc: the channel was freed');
      if (FLine <> nil) and FLine.FClient.Usable then
      begin
        FLine.FUses := FLine.FUses + 1;
        exit(FLine);
      end;
      { (the calls on it may go on, after a GOAWAY) }
      old := FLine;
      FLine := nil;
      if FConnecting then
      begin
        seen := FAttempts;
        while FConnecting and (FAttempts = seen) do
          pas_waitq_wait(FChange, FLock);
        if (FAttempts <> seen) and (FFailure <> '') then
          raise EGrpcError.Create(gsUnavailable, FFailure);
      end
      else
      begin
        FConnecting := true;
        mine := true;
      end;
    finally
      pas_mutex_unlock(FLock);
      Drop(old);
    end;
    if not mine then
      continue;
    client := nil;
    why := '';
    try
      try
        client := Connect;
      except
        { (cancelled: who waits tries itself) }
        on E: EOperationCancelled do
          raise;
        on E: Exception do
          why := 'netgrpc: no connection to ' + FHost + ':' + IntToStr(FPort) + ': ' + E.Message;
      end;
    finally
      pas_mutex_lock(FLock);
      FConnecting := false;
      FAttempts := FAttempts + 1;
      FFailure := why;
      if client <> nil then
      begin
        FLine := TGrpcLine.Create;
        FLine.FClient := client;
        FLine.FUses := 1;
        FLine.FNext := FLines;
        FLines := FLine;
      end;
      pas_waitq_broadcast(FChange);
      pas_mutex_unlock(FLock);
    end;
    if why <> '' then
      raise EGrpcError.Create(gsUnavailable, why);
  end;
end;

{ the channel is freed: its calls end, and no new one starts }
procedure TGrpcLink.Close;
var
  old, p: TGrpcLine;
begin
  pas_mutex_lock(FLock);
  FClosed := true;
  old := FLine;
  FLine := nil;
  p := FLines;
  while p <> nil do
  begin
    p.FClient.Close;
    p := p.FNext;
  end;
  pas_mutex_unlock(FLock);
  Drop(old);
end;

{ ---- a client's call ---- }

function TGrpcServerStream.Receive(Msg: TIn): Boolean;
begin
  Result := Call.Receive(Msg);
end;

procedure TGrpcServerStream.Send(Msg: TOut);
begin
  Call.Send(Msg);
end;

constructor TGrpcClientStream.Create(ACall: TGrpcClientCall);
begin
  inherited Create;
  FCall := ACall;
end;

procedure TGrpcClientStream.Send(Msg: TOut);
begin
  FCall.Send(Msg);
end;

procedure TGrpcClientStream.CloseSend;
begin
  FCall.CloseSend;
end;

function TGrpcClientStream.Receive(Msg: TIn): Boolean;
begin
  Result := FCall.Receive(Msg);
end;

procedure TGrpcClientStream.ReceiveOnly(Msg: TIn);
begin
  FCall.ReceiveOnly(Msg);
end;

destructor TGrpcClientCall.Destroy;
begin
  if (FStream <> nil) and Assigned(FOnEnd) then
    FOnEnd(Self, FStatus);
  FStream.Free;
  if FLink <> nil then
  begin
    FLink.Drop(FLine);
    FLink.Release;
  end;
  inherited Destroy;
end;

{ whether messages come after the answer's headers h: not if they say how the
  call ended, or if it is not gRPC's (a proxy's, perhaps) }
function TGrpcClientCall.HasMessages(const H: THttpHeaders): Boolean;
begin
  Result := (HttpValue(H, 'grpc-status') = '') and (FStream.Status = 200) and
            IsGrpc(HttpValue(H, 'content-type'));
end;

{ the answer's headers; one that is not gRPC's has no messages }
function TGrpcClientCall.Before: Boolean;
var
  h: THttpHeaders;
begin
  if FChecked then
    exit(true);
  try
    h := FStream.Headers;
  except
    on E: EHttpStreamError do
      Failed(E);
  end;
  Result := HasMessages(h);
  FChecked := Result;              { (AllHeaders asks too, and Receive after it) }
end;

{ how the server ended it: in the trailers, or the headers when there is
  nothing else }
procedure TGrpcClientCall.AtEnd;
var
  h: THttpHeaders;
  value, details: string;
  code: Integer;
begin
  FEnded := true;
  h := FStream.Trailers;
  if HttpValue(h, 'grpc-status') = '' then
    h := FStream.Headers;
  value := HttpValue(h, 'grpc-status');
  if value = '' then
    Stop(GrpcStatusOfHttp(FStream.Status),
         'netgrpc: the answer has no grpc-status (its HTTP status is ' +
         IntToStr(FStream.Status) + ')');
  if value = '0' then
  begin
    FStatus := gsOk;
    exit;
  end;
  code := StrToIntDef(value, -1);
  if (code < 1) or (code > Ord(High(TGrpcStatus))) then
    code := Ord(gsUnknown);
  FStatus := TGrpcStatus(code);
  DecodeBin(HttpValue(h, 'grpc-status-details-bin'), details);
  raise EGrpcError.Create(TGrpcStatus(code), GrpcDecodeMessage(HttpValue(h, 'grpc-message')), details);
end;

procedure TGrpcClientCall.Cut;
begin
  AtEnd;
  inherited Cut;
end;

function TGrpcClientCall.Encoding: string;
begin
  Result := HttpValue(FStream.Headers, 'grpc-encoding');
end;

procedure TGrpcClientCall.BadEncoding(const Name: string);
begin
  Stop(gsInternal, 'netgrpc: a message compressed with ' + Name + ', which was not offered');
end;

procedure TGrpcClientCall.Put(const Bytes: string; Last: Boolean);
begin
  if FSaidAll then
    raise EGrpcError.Create(gsInternal, 'netgrpc: Send after CloseSend');
  FSaidAll := Last;
  if FOver then
    exit;
  try
    FStream.Write(Bytes, Last);
  except
    on E: EHttpStreamError do
    begin
      { if the server has said how the call ended, that is it: it need not
        read the request, and resets the stream then (RFC 9113, 8.1) }
      if Length(FStream.Trailers) = 0 then
        try
          if HasMessages(FStream.Headers) then
            Failed(E);
        except
          on EHttpStreamError do
            Failed(E);
        end;
      AtEnd;
      FOver := true;
    end;
  end;
end;

procedure TGrpcClientCall.CloseSend;
begin
  if not FSaidAll then
    Put('', true);
end;

procedure TGrpcClientCall.Cancel;
begin
  FStream.Cancel;
end;

function TGrpcClientCall.AllHeaders: TGrpcMetadata;
begin
  { (waits, and says why there are none) }
  if Before then ;
  if HttpValue(FStream.Headers, 'grpc-status') <> '' then
    exit(nil);                 { trailers only }
  Result := MetadataOf(FStream.Headers);
end;

function TGrpcClientCall.Header(const Name: string): string;
begin
  Result := FirstOf(AllHeaders, Name);
end;

function TGrpcClientCall.AllTrailers: TGrpcMetadata;
begin
  if not FEnded then
    exit(nil);
  if Length(FStream.Trailers) > 0 then
    exit(MetadataOf(FStream.Trailers));
  Result := nil;
  if HttpValue(FStream.Headers, 'grpc-status') <> '' then
    Result := MetadataOf(FStream.Headers);
end;

function TGrpcClientCall.Trailer(const Name: string): string;
begin
  Result := FirstOf(AllTrailers, Name);
end;

constructor TGrpcChannel.Create(const Host: string; Port: Integer);
begin
  inherited Create;
  MaxReceiveBytes := GrpcDefaultMaxReceive;
  FLink := TGrpcLink.Create;
  FLink.FHost := Host;
  FLink.FPort := Port;
end;

constructor TGrpcChannel.CreateTls(const Host: string; Port: Integer; Config: TTlsClientConfig);
begin
  Create(Host, Port);
  FLink.FTls := true;
  FLink.FConfig := Config;
end;

destructor TGrpcChannel.Destroy;
begin
  if FLink <> nil then
  begin
    FLink.Close;
    FLink.Release;
  end;
  inherited Destroy;
end;

{ the call's connection and stream }
procedure TGrpcLink.Start(Call: TGrpcClientCall; const Headers: THttpHeaders);
var
  tries: Integer;
begin
  tries := 0;
  while Call.FStream = nil do
  begin
    Call.FLine := Borrow;
    try
      Call.FStream := Call.FLine.FClient.Open('POST', Call.FMethod, Headers, false);
    except
      on E: EHttpStreamError do
      begin
        { nothing was sent. The connection may have ended since it was
          chosen: another one will do }
        tries := tries + 1;
        if Call.FLine.FClient.Usable then
          raise EGrpcError.Create(gsInternal, E.Message);
        if tries = 3 then
          raise EGrpcError.Create(gsUnavailable, E.Message);
        Drop(Call.FLine);
        Call.FLine := nil;
      end;
    end;
  end;
end;

{ (a task: only what runs in one observes a token) }
function TGrpcLink.Starting(Call: TGrpcClientCall; const Headers: THttpHeaders): async;
begin
  Start(Call, Headers);
end;

function TGrpcChannel.Begin_(const Path: string; const Options: TGrpcOptions;
                             DeadlineAt: Int64): TGrpcClientCall;
var
  call: TGrpcClientCall owned;
  o: TGrpcOptions;
  h: THttpHeaders;
  left: Int64;
  i: Integer;
begin
  o := Options;
  if Assigned(OnStart) then
  begin
    OnStart(Path, o);
    if o.TimeoutMs <> Options.TimeoutMs then
      DeadlineAt := DeadlineOf(o.TimeoutMs);
  end;
  AddHeader(h, HttpHeader('content-type', ContentType));
  AddHeader(h, HttpHeader('te', 'trailers'));
  AddHeader(h, HttpHeader('user-agent', UserAgent));
  AddHeader(h, HttpHeader('grpc-accept-encoding', Accepted));
  if Compress then
    AddHeader(h, HttpHeader('grpc-encoding', 'gzip'));
  left := 0;
  if DeadlineAt <> 0 then
  begin
    left := DeadlineAt - GetTickCount64;
    if left <= 0 then
      raise EGrpcError.Create(gsDeadlineExceeded, TimeIsOver);
    AddHeader(h, HttpHeader('grpc-timeout', GrpcEncodeTimeout(Integer(left))));
  end;
  for i := 0 to High(o.Metadata) do
    AddHeader(h, MetadataHeader(o.Metadata[i].Name, o.Metadata[i].Value));
  call := TGrpcClientCall.Create;
  call.FMax := MaxReceiveBytes;
  call.Compress := Compress;
  call.FGzip := Compress;
  call.FMethod := Path;
  call.FStatus := gsCancelled;
  call.FOnEnd := OnEnd;
  call.FLink := FLink;
  FLink.Retain;
  if DeadlineAt = 0 then
    FLink.Start(call, h)
  else
  begin
    try
      { (the time is that of the scope; it waits for its task, which uses
        call, also when it is over) }
      scope TCancelToken.Create.WithTimeout(Integer(left))
        spawn FLink.Starting(call, h);
      end;
    except
      on E: EOperationCancelled do
      begin
        if GetTickCount64 < DeadlineAt then
          raise;
        raise EGrpcError.Create(gsDeadlineExceeded, TimeIsOver);
      end;
    end;
    call.FStream.DeadlineAt := DeadlineAt;
  end;
  Result := move call;
end;

function TGrpcChannel.Open(const Path: string): TGrpcClientCall;
begin
  Result := Begin_(Path, GrpcOptions(-1), 0);
end;

function TGrpcChannel.Open(const Path: string; const Options: TGrpcOptions): TGrpcClientCall;
begin
  Result := Begin_(Path, Options, DeadlineOf(Options.TimeoutMs));
end;

function TGrpcChannel.Call(const Path, Request: string; const Options: TGrpcOptions): string;
var
  call: TGrpcClientCall;
  again: Boolean;
  deadline: Int64;
begin
  Result := '';
  again := true;
  deadline := DeadlineOf(Options.TimeoutMs);
  while true do
  begin
    call := Begin_(Path, Options, deadline);
    try
      try
        call.Put(call.Framed(Request), true);
        exit(call.ReceiveOnly);
      except
        { once more, if the server did nothing of it (a GOAWAY came between) }
        on E: EGrpcError do
          if not (call.FRefused and again) then
            raise;
      end;
      again := false;
    finally
      call.Free;
    end;
  end;
end;

function TGrpcChannel.Call(const Path, Request: string): string;
begin
  Result := Call(Path, Request, GrpcOptions(-1));
end;

procedure TGrpcChannel.Call(const Path: string; Request, Reply: TProtoMessage;
                         const Options: TGrpcOptions);
var
  s: string;
begin
  s := Call(Path, Request.ToBytes, Options);
  try
    Reply.FromBytes(s);
  except
    on E: EProtoError do
      raise EGrpcError.Create(gsInternal, 'netgrpc: ' + E.Message);
  end;
end;

procedure TGrpcChannel.Call(const Path: string; Request, Reply: TProtoMessage);
begin
  Call(Path, Request, Reply, GrpcOptions(-1));
end;
{$ENDIF}
end.
