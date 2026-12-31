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

   Messages are those of p3proto (TProtoMessage), or any bytes, in a string. *)
unit netgrpc;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses netgrpc_needs_mode_objfpc;
{$ELSE}

uses sysutils, threading, netasync, nettls, nethttp2, protobuf, hashes;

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

  { One call, at either end: messages both ways. What waits here parks the
    task; one task may receive while another sends. Each raises EGrpcError
    when the call is over before its time, and EOperationCancelled when the
    task itself is cancelled. }
  TGrpcCall = class
  private
    FStream: THttp2Stream;
    FMax: Integer;
    FPart: string;                  { bytes that came; used up to FUsed }
    FUsed: Integer;
    FRefused: Boolean;              { (client) the server did nothing of it }
    procedure Failed(E: Exception);
    function Before: Boolean; virtual;
    function More: Boolean;
    function Take(N: Integer; out S: string): Integer;
    procedure Cut; virtual;
    procedure Compressed; virtual; abstract;
    procedure AtEnd; virtual;
    procedure Put(const Bytes: string; Last: Boolean); virtual;
  public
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
    property Stream: THttp2Stream read FStream;
  end;

  { A call, for its handler. }
  TGrpcServerCall = class(TGrpcCall)
  private
    FMethod: string;
    FAnswered: Boolean;             { the headers were sent }
    procedure Compressed; override;
    procedure Put(const Bytes: string; Last: Boolean); override;
    procedure Finish(Status: TGrpcStatus; const Text, Details: string);
  public
    { its path: /package.Service/Method }
    property Method: string read FMethod;
  end;

  { Answers a call: receives the messages, sends the answer's. The call ends
    well when it returns; with the error's status when it raises EGrpcError,
    and with gsUnknown at any other exception, whose text stays here. }
  TGrpcHandler = reference to procedure(Call: TGrpcServerCall);
  TGrpcErrorProc = reference to procedure(Call: TGrpcServerCall; E: Exception);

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
  public
    { a larger message ends the call with gsResourceExhausted }
    MaxReceiveBytes: Integer;
    { an exception that is not an EGrpcError ended a call: for a log. It may
      be called from several threads at once }
    OnError: TGrpcErrorProc;
    constructor Create;
    { Path: /package.Service/Method, as the .proto file spells them }
    procedure Add(const Path: string; Handler: TGrpcHandler);
    { answers one HTTP/2 request: a THttp2Handler, for a server that has
      others too }
    procedure Answer(Stream: THttp2Stream);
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
  TGrpcClientCall = class(TGrpcCall)
  private
    FLink: TGrpcLink;
    FLine: TGrpcLine;
    FSaidAll, FOver, FChecked: Boolean;
    function Before: Boolean; override;
    procedure Cut; override;
    procedure Compressed; override;
    procedure AtEnd; override;
    procedure Put(const Bytes: string; Last: Boolean); override;
  public
    destructor Destroy; override;
    { there is no more to send }
    procedure CloseSend;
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
    procedure Close;
  public
    constructor Create;
    destructor Destroy; override;
  end;

  { The calls to one server, from any thread. }
  TGrpcChannel = class
  private
    FLink: TGrpcLink;
  public
    { a larger message ends the call with gsResourceExhausted }
    MaxReceiveBytes: Integer;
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
    { Starts a call: send, and receive. Free it. }
    function Open(const Path: string): TGrpcClientCall;
  end;

{ NOT_FOUND for gsNotFound }
function GrpcStatusName(Status: TGrpcStatus): string;
{ what a client makes of an answer that has no grpc-status: by the HTTP
  status, or the code of the HTTP/2 error that ended it }
function GrpcStatusOfHttp(Status: Integer): TGrpcStatus;
function GrpcStatusOfHttp2(Code: Cardinal): TGrpcStatus;
{ grpc-message: percent-encoded (what is not valid there stays as it is) }
function GrpcEncodeMessage(const S: string): string;
function GrpcDecodeMessage(const S: string): string;
{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

const
  ContentType = 'application/grpc';
  UserAgent = 'grpc-pascal-p3/1.0';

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
function GrpcStatusOfHttp2(Code: Cardinal): TGrpcStatus;
begin
  case Code of
    H2RefusedStream: Result := gsUnavailable;
    H2Cancel: Result := gsCancelled;
    H2EnhanceYourCalm: Result := gsResourceExhausted;
    H2InadequateSecurity: Result := gsPermissionDenied;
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

{ application/grpc, perhaps with +proto or ;... after it }
function IsGrpc(const Kind: string): Boolean;
begin
  Result := (LowerCase(Copy(Kind, 1, Length(ContentType))) = ContentType) and
            ((Length(Kind) = Length(ContentType)) or
             (Kind[Length(ContentType) + 1] in ['+', ';', ' ']));
end;

{ ---- messages in a stream ---- }

function Prefixed(const Msg: string): string;
var
  n: Integer;
begin
  n := Length(Msg);
  SetLength(Result, n + 5);
  Result[1] := #0;
  Result[2] := Chr(n shr 24 and 255);
  Result[3] := Chr(n shr 16 and 255);
  Result[4] := Chr(n shr 8 and 255);
  Result[5] := Chr(n and 255);
  if n > 0 then
    Move(Msg[1], Result[6], n);
end;

destructor TGrpcCall.Destroy;
begin
  inherited Destroy;
end;

{ E ended a wait: what it is for gRPC }
procedure TGrpcCall.Failed(E: Exception);
var
  s: EHttp2StreamError;
begin
  if E is EHttp2StreamError then
  begin
    s := EHttp2StreamError(E);
    if s.ErrorCode = H2RefusedStream then
      FRefused := true;
    if s.Lost then
      raise EGrpcError.Create(gsUnavailable, E.Message);
    raise EGrpcError.Create(GrpcStatusOfHttp2(s.ErrorCode), E.Message);
  end;
  raise EGrpcError.Create(gsInternal, E.Message);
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
    on E: EHttp2Error do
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
  raise EGrpcError.Create(gsInternal, 'netgrpc: the messages end in the middle of one');
end;

procedure TGrpcCall.AtEnd;
begin
end;

function TGrpcCall.Receive(out Msg: string): Boolean;
var
  h: string;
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
    Compressed;
  if h[1] <> #0 then
    raise EGrpcError.Create(gsInternal, 'netgrpc: a message that starts with ' + IntToStr(Ord(h[1])));
  size := Int64(Ord(h[2])) shl 24 + Ord(h[3]) shl 16 + Ord(h[4]) shl 8 + Ord(h[5]);
  if size > FMax then
    raise EGrpcError.Create(gsResourceExhausted, 'netgrpc: a message of ' + IntToStr(size) +
                            ' bytes, over the limit of ' + IntToStr(FMax));
  if Take(Integer(size), Msg) < size then
    Cut;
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
        raise EGrpcError.Create(gsInternal, 'netgrpc: ' + E.Message);
    end;
end;

function TGrpcCall.ReceiveOnly: string;
var
  s: string;
begin
  if not Receive(Result) then
    raise EGrpcError.Create(gsUnimplemented, 'netgrpc: no message, where there has to be one');
  if Receive(s) then
    raise EGrpcError.Create(gsUnimplemented, 'netgrpc: a second message, where there has to be one');
end;

procedure TGrpcCall.ReceiveOnly(Msg: TProtoMessage);
begin
  try
    Msg.FromBytes(ReceiveOnly);
  except
    on E: EProtoError do
      raise EGrpcError.Create(gsInternal, 'netgrpc: ' + E.Message);
  end;
end;

procedure TGrpcCall.Put(const Bytes: string; Last: Boolean);
begin
  try
    FStream.Write(Bytes, Last);
  except
    on E: EHttp2Error do
      Failed(E);
  end;
end;

procedure TGrpcCall.Send(const Msg: string);
begin
  Put(Prefixed(Msg), false);
end;

procedure TGrpcCall.Send(Msg: TProtoMessage);
begin
  Send(Msg.ToBytes);
end;

{ ---- a server ---- }

{ (the client is told what it could use: grpc-accept-encoding) }
procedure TGrpcServerCall.Compressed;
var
  how: string;
begin
  how := FStream.Header('grpc-encoding');
  if (how = '') or (how = 'identity') then
    raise EGrpcError.Create(gsInternal, 'netgrpc: a compressed message, without a grpc-encoding');
  raise EGrpcError.Create(gsUnimplemented, 'netgrpc: messages compressed with ' + how +
                          ' are not supported');
end;

procedure TGrpcServerCall.Put(const Bytes: string; Last: Boolean);
begin
  if not FAnswered then
  begin
    FAnswered := true;
    try
      FStream.SendHeaders(200, [Http2Header('content-type', ContentType)]);
    except
      on E: EHttp2Error do
        Failed(E);
    end;
  end;
  inherited Put(Bytes, Last);
end;

{ the end of the call: trailers, or headers only when nothing was sent }
procedure TGrpcServerCall.Finish(Status: TGrpcStatus; const Text, Details: string);
var
  h: THttp2Headers;

  procedure Add(const Name, Value: string);
  begin
    SetLength(h, Length(h) + 1);
    h[High(h)] := Http2Header(Name, Value);
  end;

begin
  if not FAnswered then
    Add('content-type', ContentType);
  Add('grpc-status', IntToStr(Ord(Status)));
  if Text <> '' then
    Add('grpc-message', GrpcEncodeMessage(Text));
  if Details <> '' then
    Add('grpc-status-details-bin', EncodeBin(Details));
  if Status = gsUnimplemented then
    Add('grpc-accept-encoding', 'identity');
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

procedure TGrpcServer.Answer(Stream: THttp2Stream);
var
  call: TGrpcServerCall;
  m: TGrpcMethod;
begin
  if Stream.Header(':method') <> 'POST' then
  begin
    Stream.SendHeaders(405, [Http2Header('allow', 'POST')], true);
    exit;
  end;
  if not IsGrpc(Stream.Header('content-type')) then
  begin
    Stream.SendHeaders(415, [Http2Header('accept-post', ContentType)], true);
    exit;
  end;
  call := TGrpcServerCall.Create;
  try
    call.FStream := Stream;
    call.FMax := MaxReceiveBytes;
    call.FMethod := Stream.Header(':path');
    try
      { a proxy that does not pass on trailers takes this away }
      if LowerCase(Stream.Header('te')) <> 'trailers' then
        raise EGrpcError.Create(gsInternal, 'netgrpc: a request without te: trailers');
      m := Find(call.FMethod);
      if m = nil then
        raise EGrpcError.Create(gsUnimplemented, 'there is no method ' + call.FMethod);
      m.Handler(call);
      call.Finish(gsOk, '', '');
    except
      on E: EGrpcError do
        if E.Code = gsOk then
          call.Finish(gsUnknown, 'an error whose status is OK', '')
        else
          call.Finish(E.Code, E.Message, E.Details);
      on E: EHttp2Error do
        raise;                  { the call is over: there is nobody to tell }
      on E: EOperationCancelled do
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

destructor TGrpcClientCall.Destroy;
begin
  FStream.Free;
  if FLink <> nil then
  begin
    FLink.Drop(FLine);
    FLink.Release;
  end;
  inherited Destroy;
end;

{ the answer's headers; one that is not gRPC's has no messages }
function TGrpcClientCall.Before: Boolean;
var
  h: THttp2Headers;
begin
  if FChecked then
    exit(true);
  try
    h := FStream.Headers;
  except
    on E: EHttp2Error do
      Failed(E);
  end;
  FChecked := true;
  Result := (Http2Value(h, 'grpc-status') = '') and (FStream.Status = 200) and
            IsGrpc(Http2Value(h, 'content-type'));
end;

{ how the server ended it: in the trailers, or the headers when there is
  nothing else }
procedure TGrpcClientCall.AtEnd;
var
  h: THttp2Headers;
  value, details: string;
  code: Integer;
begin
  h := FStream.Trailers;
  if Http2Value(h, 'grpc-status') = '' then
    h := FStream.Headers;
  value := Http2Value(h, 'grpc-status');
  if value = '' then
    raise EGrpcError.Create(GrpcStatusOfHttp(FStream.Status),
                            'netgrpc: the answer has no grpc-status (its HTTP status is ' +
                            IntToStr(FStream.Status) + ')');
  if value = '0' then
    exit;
  code := StrToIntDef(value, -1);
  if (code < 1) or (code > Ord(High(TGrpcStatus))) then
    code := Ord(gsUnknown);
  DecodeBin(Http2Value(h, 'grpc-status-details-bin'), details);
  raise EGrpcError.Create(TGrpcStatus(code), GrpcDecodeMessage(Http2Value(h, 'grpc-message')), details);
end;

procedure TGrpcClientCall.Cut;
begin
  AtEnd;
  inherited Cut;
end;

procedure TGrpcClientCall.Compressed;
begin
  raise EGrpcError.Create(gsInternal, 'netgrpc: a compressed message, which was not asked for');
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
    on E: EHttp2Error do
    begin
      { if the server has said how the call ended, that is it }
      if Length(FStream.Trailers) = 0 then
        try
          if Http2Value(FStream.Headers, 'grpc-status') = '' then
            Failed(E);
        except
          on EHttp2Error do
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

function TGrpcChannel.Open(const Path: string): TGrpcClientCall;
var
  call: TGrpcClientCall owned;
  tries: Integer;
begin
  call := TGrpcClientCall.Create;
  call.FMax := MaxReceiveBytes;
  call.FLink := FLink;
  FLink.Retain;
  tries := 0;
  while call.FStream = nil do
  begin
    call.FLine := call.FLink.Borrow;
    try
      call.FStream := call.FLine.FClient.Open('POST', Path,
        [Http2Header('content-type', ContentType), Http2Header('te', 'trailers'),
         Http2Header('user-agent', UserAgent)], false);
    except
      on E: EHttp2Error do
      begin
        { nothing was sent. The connection may have ended since it was
          chosen: another one will do }
        tries := tries + 1;
        if call.FLine.FClient.Usable then
          raise EGrpcError.Create(gsInternal, E.Message);
        if tries = 3 then
          raise EGrpcError.Create(gsUnavailable, E.Message);
        call.FLink.Drop(call.FLine);
        call.FLine := nil;
      end;
    end;
  end;
  Result := move call;
end;

function TGrpcChannel.Call(const Path, Request: string): string;
var
  call: TGrpcClientCall;
  again: Boolean;
begin
  Result := '';
  again := true;
  while true do
  begin
    call := Open(Path);
    try
      try
        call.Put(Prefixed(Request), true);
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

procedure TGrpcChannel.Call(const Path: string; Request, Reply: TProtoMessage);
var
  s: string;
begin
  s := Call(Path, Request.ToBytes);
  try
    Reply.FromBytes(s);
  except
    on E: EProtoError do
      raise EGrpcError.Create(gsInternal, 'netgrpc: ' + E.Message);
  end;
end;
{$ENDIF}
end.
