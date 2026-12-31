(* httpstream: a THttpStream of the program's own, in memory and without
   HTTP/2. A TGrpcServer answers it as it does those of nethttp2, and the class
   itself finds headers, a status, and a whole body.

   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/netgrpc-anystream.expected
*)
program netgrpcanystream;

{$H+}

uses sysutils, threading, httpstream, netgrpc;

type
  { gives what is in Parts, one with each Read, then fails, or waits, if it is
    to; and writes down what it is told to send }
  TMemStream = class(THttpStream)
  private
    FHeaders: THttpHeaders;
    FParts: array of string;
    FNext: Integer;
    FToken: TCancelToken;
    procedure Show(const Headers: array of THttpHeader);
  public
    Fails: Boolean;
    Why: THttpBroken;
    Lost: Boolean;
    Waits: Boolean;            { for more parts, which do not come }
    Sent: string;
    constructor Create(const Path: string);
    procedure Add(const Name, Value: string);
    procedure Give(const Part: string);
    function Headers: THttpHeaders; override;
    function Read(Max: Integer = MaxInt): string; override;
    function Trailers: THttpHeaders; override;
    procedure SendHeaders(Status: Integer; const Headers: array of THttpHeader;
                          EndStream: Boolean = false); override;
    procedure Write(const Data: string; EndStream: Boolean = false); override;
    procedure SendTrailers(const Headers: array of THttpHeader); override;
    procedure Cancel; override;
    function Token: TCancelToken; override;
    function Version: string; override;
    procedure CloseConnection; override;
  end;

constructor TMemStream.Create(const Path: string);
begin
  FToken := TCancelToken.Create;
  Add(':method', 'POST');
  Add(':path', Path);
  Add('content-type', 'application/grpc');
  Add('te', 'trailers');
end;

procedure TMemStream.Add(const Name, Value: string);
begin
  SetLength(FHeaders, Length(FHeaders) + 1);
  FHeaders[High(FHeaders)] := HttpHeader(Name, Value);
end;

procedure TMemStream.Give(const Part: string);
begin
  SetLength(FParts, Length(FParts) + 1);
  FParts[High(FParts)] := Part;
end;

procedure TMemStream.Show(const Headers: array of THttpHeader);
var
  h: THttpHeader;
begin
  for h in Headers do
    Sent := Sent + ' ' + h.Name + '=' + h.Value;
  Sent := Sent + ';';
end;

function TMemStream.Headers: THttpHeaders;
begin
  Result := FHeaders;
end;

function TMemStream.Read(Max: Integer): string;
var
  e: EHttpStreamBroken;
begin
  Result := '';
  if FNext <= High(FParts) then
  begin
    Result := Copy(FParts[FNext], 1, Max);
    Delete(FParts[FNext], 1, Length(Result));
    if FParts[FNext] = '' then
      FNext := FNext + 1;
  end
  else if Fails then
  begin
    e := EHttpStreamBroken.Create('it broke');
    e.Why := Why;
    e.Lost := Lost;
    raise e;
  end
  else if Waits then
    Sleep(60000)
  else if DeadlineAt <> 0 then
    { (as if the time were over: at the real end of it the server cancels the
      handler, and either may be first) }
    raise EHttpStreamTimeout.Create('it took too long');
end;

function TMemStream.Trailers: THttpHeaders;
begin
  Result := nil;
end;

procedure TMemStream.SendHeaders(Status: Integer; const Headers: array of THttpHeader;
                                     EndStream: Boolean);
begin
  Sent := Sent + ' ' + IntToStr(Status) + (if EndStream then ' (all)' else '');
  Show(Headers);
end;

procedure TMemStream.Write(const Data: string; EndStream: Boolean);
begin
  Sent := Sent + ' [' + Copy(Data, 6, Length(Data)) + '];';
end;

procedure TMemStream.SendTrailers(const Headers: array of THttpHeader);
begin
  Show(Headers);
end;

procedure TMemStream.Cancel;
begin
  Sent := Sent + ' cancelled;';
  FToken.Cancel;
end;

function TMemStream.Token: TCancelToken;
begin
  Result := FToken;
end;

function TMemStream.Version: string;
begin
  Result := 'memory';
end;

procedure TMemStream.CloseConnection;
begin
end;

function Framed(const Msg: string): string;
begin
  Result := #0#0#0#0 + Chr(Length(Msg)) + Msg;
end;

var
  Server: TGrpcServer;

{ has S answered in a task, as a real one is }
function Answered(S: TMemStream): async;
begin
  Server.Answer(S);
end;

procedure Try_(const What: string; S: TMemStream);
begin
  Wait(Answered(S));
  Writeln(What, ':', S.Sent);
  S.Free;
end;

procedure Hello(Call: TGrpcServerCall);
var
  q: string;
begin
  while Call.Receive(q) do
  begin
    if q = 'nobody' then
      raise EGrpcError.Create(gsInvalidArgument, 'who is it?');
    Call.Send('hello ' + q + ' over ' + Call.Stream.Version);
  end;
  Call.SetTrailer('x-end', 'yes');
end;

{ what a handler is told of a stream that breaks }
procedure Broken(Call: TGrpcServerCall);
var
  q: string;
begin
  try
    while Call.Receive(q) do ;
  except
    on E: EGrpcError do
    begin
      Write(GrpcStatusName(E.Code), ' (', E.Message, ') ');
      raise;
    end;
  end;
end;

var
  s: TMemStream;
  why: THttpBroken;
  i: Integer;
begin
  Server := TGrpcServer.Create;
  Server.Add('/t.T/Hello', @Hello);
  Server.Add('/t.T/Broken', @Broken);

  s := TMemStream.Create('/t.T/Hello');
  s.Give(Framed('ada'));
  Try_('one', s);
  { messages do not end where the pieces do }
  s := TMemStream.Create('/t.T/Hello');
  s.Give(Framed('ada') + Copy(Framed('grace'), 1, 7));
  s.Give(Copy(Framed('grace'), 8, 9));
  Try_('two', s);
  s := TMemStream.Create('/t.T/Hello');
  s.Give(Framed('nobody'));
  Try_('an error', s);
  Try_('no such method', TMemStream.Create('/t.T/No'));

  for why := Low(THttpBroken) to High(THttpBroken) do
  begin
    s := TMemStream.Create('/t.T/Broken');
    s.Fails := true;
    s.Why := why;
    Try_('broken ' + IntToStr(Ord(why)), s);
  end;
  s := TMemStream.Create('/t.T/Broken');
  s.Fails := true;
  s.Lost := true;
  Try_('lost', s);
  s := TMemStream.Create('/t.T/Broken');
  s.Add('grpc-timeout', '1H');
  Try_('too late, says the stream', s);
  s := TMemStream.Create('/t.T/Broken');
  s.Waits := true;
  s.Add('grpc-timeout', '20m');
  Try_('too late, says the server', s);

  { what the class does by itself }
  s := TMemStream.Create('/x');
  Writeln(s.Header(':path'), ' ', s.Header('none') = '', ' ', s.Status);
  s.Add(':status', '404');
  Writeln(s.Status);
  Writeln('empty: ', Length(s.ReadAll));
  for i := 1 to 1000 do
    s.Give(IntToStr(i) + ',');
  Writeln('body: ', Length(s.ReadAll(3893)));      { 9 + 180 + 2700 + 4, and 1000 commas }
  for i := 1 to 3 do
    s.Give('12345');
  try
    s.ReadAll(14);
  except
    on E: EHttpStreamError do Writeln(E.Message);
  end;
  s.Free;
  s := TMemStream.Create('/x');
  s.Give('12345');
  try
    s.ReadAll(4);
  except
    on E: EHttpStreamError do Writeln(E.Message);
  end;
  s.Free;
  Server.Free;
end.
