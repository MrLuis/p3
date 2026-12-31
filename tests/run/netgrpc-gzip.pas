(* netgrpc: messages compressed with gzip: asked for by either end, for each
   message, only when it is smaller; what expands to more than the limit, is
   damaged, has no encoding or one that is not known ends the call.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/netgrpc-gzip.expected
*)
{$H+}
{$heapstats on}
program netgrpc_gzip;
uses sysutils, threading, netasync, nethttp2, netgrpc, gzip;

var
  Server: TGrpcServer;
  Port: Integer;

procedure Echo(Call: TGrpcServerCall);
var
  s: string;
begin
  while Call.Receive(s) do
  begin
    { (off for one message) }
    if Copy(s, 1, 5) = 'plain' then
      Call.Compress := false;
    Call.Send(s);
    Call.Compress := true;
  end;
end;

{ what comes back for these bytes, sent as they are: the length of the
  answer's bytes, its encoding, and how it ended }
procedure Raw(const What, Encoding, Accept, Bytes: string);
var
  c: THttp2Client;
  s: THttp2Stream;
  h: THttp2Headers;
  part, all: string;
begin
  SetLength(h, 2);
  h[0] := Http2Header('content-type', 'application/grpc');
  h[1] := Http2Header('te', 'trailers');
  if Encoding <> '' then
  begin
    SetLength(h, Length(h) + 1);
    h[High(h)] := Http2Header('grpc-encoding', Encoding);
  end;
  if Accept <> '' then
  begin
    SetLength(h, Length(h) + 1);
    h[High(h)] := Http2Header('grpc-accept-encoding', Accept);
  end;
  c := Wait(Http2Connect('127.0.0.1', Port));
  s := c.Open('POST', '/t.T/Echo', h, false);
  s.Write(Bytes, true);
  all := '';
  repeat
    part := s.Read;
    all := all + part;
  until part = '';
  Write(What, ': ', Length(all));
  if all <> '' then
    Write(' flag ', Ord(all[1]));
  Write(' [', Http2Value(s.Headers, 'grpc-encoding'), ']');
  if Length(s.Trailers) > 0 then
    h := s.Trailers
  else
    h := s.Headers;
  Writeln(' status ', Http2Value(h, 'grpc-status'), ' ',
          GrpcDecodeMessage(Http2Value(h, 'grpc-message')), ' (',
          Http2Value(h, 'grpc-accept-encoding'), ')');
  s.Free;
  c.Free;
end;

function Framed(Flag: Char; const Msg: string): string;
var
  n: Integer;
begin
  n := Length(Msg);
  Result := Flag + Chr(n shr 24 and 255) + Chr(n shr 16 and 255) + Chr(n shr 8 and 255) +
            Chr(n and 255) + Msg;
end;

procedure Calls(Compress: Boolean);
var
  c: TGrpcChannel;
  k: TGrpcClientCall;
  long, s: string;
  i: Integer;
begin
  c := TGrpcChannel.Create('127.0.0.1', Port);
  c.Compress := Compress;
  long := '';
  for i := 1 to 20000 do
    long := long + IntToStr(i) + ' ';
  Writeln('unary ', Compress, ': ', c.Call('/t.T/Echo', long) = long, ' ',
          c.Call('/t.T/Echo', '') = '', ' ', c.Call('/t.T/Echo', 'short'));
  k := c.Open('/t.T/Echo');
  for i := 1 to 4 do
  begin
    k.Compress := Compress and (i <> 2);
    if i = 3 then
      s := 'plain ' + long
    else
      s := long;
    k.Send(s);
  end;
  k.CloseSend;
  i := 0;
  while k.Receive(s) do
    if (s = long) or (s = 'plain ' + long) then
      i := i + 1;
  Writeln('stream ', Compress, ': ', i, ' of 4');
  k.Free;
  { over the limit once it is expanded, there and here }
  long := StringReplace(Copy(long, 1, 50000), ' ', '  ', [rfReplaceAll]);
  while Length(long) < 5000000 do
    long := long + long;
  try
    c.Call('/t.T/Echo', long);
  except
    on E: EGrpcError do Writeln(GrpcStatusName(E.Code), ' ', E.Message);
  end;
  c.MaxReceiveBytes := 1000;
  try
    c.Call('/t.T/Echo', Copy(long, 1, 2000));
  except
    on E: EGrpcError do Writeln(GrpcStatusName(E.Code), ' ', E.Message);
  end;
  c.Free;
end;

var
  l: TSocket;
  zeros, z: string;
  i: Integer;
begin
  Server := TGrpcServer.Create;
  Server.Compress := true;
  Server.Add('/t.T/Echo', @Echo);
  l := NetListen(0, 20, false);
  Port := NetBoundPort(l);
  detached Server.Serve(l);
  Calls(false);
  Calls(true);
  zeros := '';
  SetLength(zeros, 3000000);
  for i := 1 to Length(zeros) do
    zeros[i] := #0;
  z := GzipCompress(Copy(zeros, 1, 1000));
  Raw('gzip both ways', 'gzip', 'identity, gzip', Framed(#1, z));
  Raw('only there', 'gzip', '', Framed(#1, z));
  Raw('only back', '', 'deflate,GZIP', Framed(#0, Copy(zeros, 1, 1000)));
  Raw('not for x-gzip', '', 'x-gzip,gzipped', Framed(#0, Copy(zeros, 1, 1000)));
  Raw('a short one', 'gzip', 'gzip', Framed(#0, 'abc'));
  Raw('stated, not used', 'snappy', '', Framed(#0, 'abc'));
  Raw('snappy', 'snappy', 'gzip', Framed(#1, 'abc'));
  Raw('no encoding', '', '', Framed(#1, z));
  Raw('identity', 'identity', '', Framed(#1, z));
  Raw('flag 2', 'gzip', '', Framed(#2, z));
  Raw('not gzip', 'gzip', '', Framed(#1, 'abc'));
  Raw('damaged', 'gzip', '', Framed(#1, Copy(z, 1, Length(z) - 5) + 'abcde'));
  { 6 MB, in 6 KB }
  Raw('a bomb', 'gzip', '', Framed(#1, GzipCompress(zeros) + GzipCompress(zeros)));
end.
