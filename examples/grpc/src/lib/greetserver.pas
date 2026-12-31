{ The greeter's server: the methods of proto/greet.proto. }
unit greetserver;

{$H+}

interface

uses threading, netgrpc, greet_pb;

type
  { Each call runs in a task of its own: what the methods share would need a
    lock. A method that returns ends its call well; EGrpcError ends it with a
    status that the client gets. }
  TGreeter = class(TGreeterServer)
    function SayHello(ACall: TGrpcServerCall; ARequest: THelloRequest;
                      AReply: THelloReply): async; override;
    function Countdown(AStream: TGreeter_CountdownServerStream;
                       ARequest: TCountdownRequest): async; override;
    function SayHelloToAll(AStream: TGreeter_SayHelloToAllServerStream;
                           AReply: THelloReply): async; override;
    function Chat(AStream: TGreeter_ChatServerStream): async; override;
  end;

implementation

uses sysutils, google_protobuf_duration_pb;

var
  Started: Int64;

function Hello(const Name: string; Language: Integer): string;
begin
  case Language of
    LANGUAGE_ENGLISH: Result := 'Hello, ' + Name + '!';
    LANGUAGE_SPANISH: Result := '¡Hola, ' + Name + '!';
    LANGUAGE_FRENCH: Result := 'Bonjour, ' + Name + ' !';
  else
    { a client with a newer .proto file may send others }
    raise EGrpcError.Create(gsInvalidArgument, 'no language ' + IntToStr(Language));
  end;
end;

function TGreeter.SayHello(ACall: TGrpcServerCall; ARequest: THelloRequest;
                           AReply: THelloReply): async;
begin
  if ARequest.Name = '' then
    raise EGrpcError.Create(gsInvalidArgument, 'who is it?');
  AReply.Text := Hello(ARequest.Name, ARequest.Language);
  AReply.UpFor := TDuration.Create;
  AReply.UpFor.Seconds := (GetTickCount64 - Started) div 1000;
end;

function TGreeter.Countdown(AStream: TGreeter_CountdownServerStream;
                            ARequest: TCountdownRequest): async;
var
  a: TCountdownReply owned;
  i: Integer;
begin
  a := TCountdownReply.Create;
  for i := ARequest.From downto 0 do
  begin
    a.Number := i;
    AStream.Send(a);
    { (this ends when the client goes away, or has no time left) }
    if i > 0 then
      Sleep(ARequest.PauseMs);
  end;
end;

function TGreeter.SayHelloToAll(AStream: TGreeter_SayHelloToAllServerStream;
                                AReply: THelloReply): async;
var
  q: THelloRequest owned;
  names: string;
begin
  q := THelloRequest.Create;
  names := '';
  while AStream.Receive(q) do
  begin
    if names <> '' then
      names := names + ', ';
    names := names + q.Name;
  end;
  AReply.Text := Hello(names, q.Language);
end;

function TGreeter.Chat(AStream: TGreeter_ChatServerStream): async;
var
  q, a: TChatLine owned;
begin
  q := TChatLine.Create;
  a := TChatLine.Create;
  while AStream.Receive(q) do
  begin
    a.Text := 'you said "' + q.Text + '"';
    AStream.Send(a);
  end;
end;

initialization
  Started := GetTickCount64;
end.
