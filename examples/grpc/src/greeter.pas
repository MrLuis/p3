{ A gRPC server and its client: see the README.

    greeter serve [PORT]           serves (50051)
    greeter call HOST:PORT NAME... calls each of its methods
    greeter demo                   both, in one process }
program greeter;

{$H+}

uses sysutils, threading, netasync, netgrpc, greet_pb, greetserver;

type
  TNames = array of string;

function Serve(Listener: TSocket): async;
var
  server: TGrpcServer;
  greeter: TGreeter;
begin
  server := TGrpcServer.Create;
  greeter := TGreeter.Create;
  try
    greeter.Register(server);
    await server.Serve(Listener);        { until the program ends }
  finally
    server.Free;
    greeter.Free;
  end;
end;

{ sends the lines of a chat, while another task receives the answers }
function Say(Chat: TGreeter_ChatClientStream; const Names: TNames): async;
var
  q: TChatLine owned;
  i: Integer;
begin
  q := TChatLine.Create;
  for i := 0 to High(Names) do
  begin
    q.Text := 'I am ' + Names[i];
    Chat.Send(q);
  end;
  Chat.CloseSend;
end;

function CallAll(const Host: string; Port: Integer; const Names: TNames): async;
var
  channel: TGrpcChannel;
  client: TGreeterClient;
  q: THelloRequest owned;
  a: THelloReply owned;
  many: TCountdownRequest owned;
  number: TCountdownReply owned;
  line: TChatLine owned;
  countdown: TGreeter_CountdownClientStream owned;
  all: TGreeter_SayHelloToAllClientStream owned;
  chat: TGreeter_ChatClientStream owned;
  i: Integer;
begin
  channel := TGrpcChannel.Create(Host, Port);
  client := TGreeterClient.Create(channel);
  try
    q := THelloRequest.Create;
    a := THelloReply.Create;

    { one request, one answer }
    for i := 0 to High(Names) do
    begin
      q.Name := Names[i];
      q.Language := i mod 3;
      client.SayHello(q, a);
      Writeln(a.Text);
    end;

    { an error: here, one that says what is wrong with the request }
    q.Name := '';
    try
      client.SayHello(q, a);
    except
      on E: EGrpcError do
        Writeln(GrpcStatusName(E.Code), ': ', E.Message);
    end;

    { a stream of answers }
    many := TCountdownRequest.Create;
    many.From := 3;
    many.PauseMs := 10;
    number := TCountdownReply.Create;
    countdown := client.Countdown(many);
    while countdown.Receive(number) do
      Write(number.Number, ' ');
    Writeln('go');

    { and one that does not end in the time it has }
    many.PauseMs := 60000;
    countdown := client.Countdown(many, GrpcOptions(500));
    try
      while countdown.Receive(number) do
        Write(number.Number, ' ');
    except
      on E: EGrpcError do
        Writeln(GrpcStatusName(E.Code), ': ', E.Message);
    end;

    { a stream of requests }
    q.Language := LANGUAGE_ENGLISH;
    all := client.SayHelloToAll;
    for i := 0 to High(Names) do
    begin
      q.Name := Names[i];
      all.Send(q);
    end;
    all.CloseSend;
    all.ReceiveOnly(a);
    Writeln(a.Text);

    { both ways at once }
    line := TChatLine.Create;
    chat := client.Chat;
    scope
      spawn Say(chat, Names);
      while chat.Receive(line) do
        Writeln(line.Text);
    end;
    chat := nil;
  finally
    client.Free;
    channel.Free;
  end;
end;

procedure Usage;
begin
  Writeln('usage: greeter serve [PORT] | greeter call HOST:PORT NAME... | greeter demo');
  Halt(2);
end;

procedure Main;
var
  listener: TSocket;
  names: TNames;
  address: string;
  i, colon: Integer;
begin
  if ParamStr(1) = 'serve' then
  begin
    listener := NetListen(StrToIntDef(ParamStr(2), 50051), 128, true);
    Writeln('serving on port ', NetBoundPort(listener));
    Flush(Output);
    Wait(Serve(listener));
  end
  else if ParamStr(1) = 'demo' then
  begin
    listener := NetListen(0, 128, false);
    detached Serve(listener);
    Wait(CallAll('127.0.0.1', NetBoundPort(listener), ['Ada', 'Grace', 'Niklaus']));
  end
  else if (ParamStr(1) = 'call') and (ParamCount > 2) then
  begin
    address := ParamStr(2);
    colon := Pos(':', address);
    if colon = 0 then
      Usage;
    SetLength(names, ParamCount - 2);
    for i := 0 to High(names) do
      names[i] := ParamStr(i + 3);
    Wait(CallAll(Copy(address, 1, colon - 1), StrToInt(Copy(address, colon + 1, 10)), names));
  end
  else
    Usage;
end;

begin
  Main;
end.
