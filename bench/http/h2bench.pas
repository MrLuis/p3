(* HTTP/1.1 against HTTP/2, over loopback: nethttp's async server and small
   clients in one process, so the figures are of both ends together.
   HTTP/1.1 has as many connections, kept open, as requests at once; HTTP/2
   has one connection.

     bench/http/h2bench [SECONDS] *)
{$H+}
program h2bench;
uses sysutils, threading, netasync, nettls, netrouter, nethttp, nethttp2;

type
  TCount = specialize TAtomic<Int64>;

const
  Big = 100000;

var
  Done, Ready: TCount;
  Until_: Int64;                    { 0: not all are connected yet }
  CliCfg: TTlsClientConfig;

function Fill(N: Integer): string;
begin
  SetLength(Result, N);
  FillChar(Result[1], N, 'x');
end;

{ one connection of HTTP/1.1, one request after the other }
function Old(Port: Integer; Tls: Boolean; const Path: string; Size: Integer): async;
var
  s: TSocket;
  t: TTlsStream;
  req, got, part: string;
  head: Integer;
begin
  req := 'GET ' + Path + ' HTTP/1.1'#13#10'Host: x'#13#10#13#10;
  t := nil;
  s := 0;
  if Tls then
    t := await TlsConnect('127.0.0.1', Port, CliCfg)
  else
    s := await NetConnect('127.0.0.1', Port);
  Ready.Increment;
  while Until_ = 0 do
    Sleep(1);
  while GetTickCount64 < Until_ do
  begin
    if Tls then
      t.WriteAll(req)
    else
      NetSendPtrDirect(s, PAnsiChar(req), Length(req));
    got := '';
    head := 0;
    while (head = 0) or (Length(got) < head + 3 + Size) do
    begin
      if Tls then
        part := t.ReadSome(65536)
      else
      begin
        SetLength(part, 65536);
        SetLength(part, NetReadIntoDirect(s, @part[1], 65536));
      end;
      if part = '' then
        raise Exception.Create('the connection ended');
      got := got + part;
      if head = 0 then
        head := Pos(#13#10#13#10, got);
    end;
    Done.Increment;
  end;
  if Tls then
    t.Free
  else
    NetClose(s);
end;

{ requests one after the other on C }
function New_(C: THttp2Client; const Path: string; Size: Integer): async;
begin
  Ready.Increment;
  while Until_ = 0 do
    Sleep(1);
  while GetTickCount64 < Until_ do
  begin
    if Length(C.Request('GET', Path, []).Body) <> Size then
      raise Exception.Create('a wrong answer');
    Done.Increment;
  end;
end;

function Run(Port: Integer; Tls, Two: Boolean; const Path: string; Size, AtOnce, Ms: Integer): async Int64;
var
  c: THttp2Client;
  i: Integer;
  t: Int64;
begin
  Done.Store(0);
  Ready.Store(0);
  Until_ := 0;
  c := nil;
  if Two then
    if Tls then
    begin
      CliCfg.AlpnProtocols := ['h2'];
      c := await Http2ConnectTls('127.0.0.1', Port, CliCfg);
      CliCfg.AlpnProtocols := [];
    end
    else
      c := await Http2Connect('127.0.0.1', Port);
  scope
    for i := 1 to AtOnce do
      if Two then
        spawn New_(c, Path, Size)
      else
        spawn Old(Port, Tls, Path, Size);
    while Ready.Load < AtOnce do
      Sleep(1);
    t := GetTickCount64;
    Until_ := t + Ms;
  end;
  Result := Done.Load * 1000 div (GetTickCount64 - t);
  c.Free;
end;

function All(Plain, Secure, Ms: Integer): async;
var
  tls, two: Boolean;
  port: Integer;
begin
  Writeln('requests a second     1 at once  100 at once   100 kB, 1  100 kB, 100');
  for tls := false to true do
    for two := false to true do
    begin
      if tls then port := Secure else port := Plain;
      Write(if two then 'HTTP/2  ' else 'HTTP/1.1', if tls then ' TLS  ' else ' plain');
      Write((await Run(port, tls, two, '/small', 5, 1, Ms)):17);
      Write((await Run(port, tls, two, '/small', 5, 100, Ms)):13);
      Write((await Run(port, tls, two, '/big', Big, 1, Ms)):13);
      Writeln((await Run(port, tls, two, '/big', Big, 100, Ms)):13);
      Flush(Output);
    end;
end;

var
  r: THttpRouter;
  srvCfg: TTlsServerConfig;
  certPem, keyPem, large: string;
  plain, secure: TSocket;
  ms: Integer;
begin
  ms := 1000;
  if ParamCount > 0 then
    ms := Round(StrToFloat(ParamStr(1)) * 1000);
  Done := TCount.Create(0);
  Ready := TCount.Create(0);
  TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], certPem, keyPem);
  srvCfg := TTlsServerConfig.Create;
  srvCfg.LoadPem(certPem, keyPem);
  srvCfg.AlpnProtocols := ['h2', 'http/1.1'];
  CliCfg := TTlsClientConfig.Create;
  CliCfg.InsecureSkipVerify := true;
  large := Fill(Big);
  r := THttpRouter.Create;
  r.Get('/small', procedure(C: THttpContext; R: TRouteContext) => C.Text(200, 'small'));
  r.Get('/big', procedure(C: THttpContext; R: TRouteContext) => C.Text(200, large));
  plain := NetListen(0, 512, false);
  secure := NetListen(0, 512, false);
  detached HttpServeAsync(plain, RouterHandler(r));
  detached HttpsServeAsync(secure, srvCfg, RouterHandler(r));
  Wait(All(NetBoundPort(plain), NetBoundPort(secure), ms));
end.
