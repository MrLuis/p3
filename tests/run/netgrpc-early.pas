(* netgrpc: a server, or a proxy before it, that answers a call and ends it
   without reading the request. What it said is what the caller gets, also
   when the client had not sent the request yet, and when it has read the
   answer's headers before its messages. (A server that ends the stream like this resets it
   with NO_ERROR: RFC 9113, 8.1, says to keep the answer.)
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/netgrpc-early.expected
*)
{$H+}
program netgrpc_early;
uses sysutils, threading, netasync, nethttp2, netgrpc;

type
  TCount = specialize TAtomic<Integer>;

const
  { the last two are not answers }
  Paths: array[1..6] of string = ('/http/504', '/http/200', '/status/7', '/trailers/8',
                                  '/reset/2', '/reset/0');

var
  Answered: TCount;                { the server is done with so many }
  Started: Integer;

function H(const Name, Value: string): THttp2Header;
begin
  Result := Http2Header(Name, Value);
end;

procedure Serve(S: THttp2Stream);
begin
  case S.Header(':path') of
    '/http/504':
      begin
        S.SendHeaders(504, [H('content-type', 'text/html')]);
        S.Write('<html>', true);
      end;
    '/http/200':
      begin
        S.SendHeaders(200, [H('content-type', 'text/html')]);
        S.Write('<html>', true);
      end;
    '/status/7':
      S.SendHeaders(200, [H('content-type', 'application/grpc'), H('grpc-status', '7'),
                          H('grpc-message', 'no')], true);
    '/trailers/8':
      begin
        S.SendHeaders(200, [H('content-type', 'application/grpc')]);
        S.SendTrailers([H('grpc-status', '8'), H('grpc-message', 'full')]);
      end;
    { a proxy that has read the request: the page is not a message }
    '/read/502':
      begin
        while S.Read(1000) <> '' do ;
        S.SendHeaders(502, [H('content-type', 'text/html')]);
        S.Write('<html>', true);
      end;
    { it did not say how the call ended: the reset is all there is }
    '/reset/2':
      begin
        S.SendHeaders(200, [H('content-type', 'application/grpc')]);
        S.Cancel(2);
      end;
    '/reset/0':
      S.Cancel(0);
  end;
  Answered.Increment;
end;

{ the server has answered, and the client's connection has read it: an answer
  to a later request comes after it }
procedure Settle(C: TGrpcChannel);
begin
  while Answered.Load < Started do
    Sleep(1);
  Inc(Started);
  try
    C.Call('/status/7', '');
  except
    on EGrpcError do ;
  end;
end;

procedure Ask(C: TGrpcChannel; const Path: string; Early, Headers: Boolean);
var
  call: TGrpcClientCall owned;
begin
  Inc(Started);
  call := C.Open(Path);
  Write(Path);
  if Early then
    Write(', answered before it was sent');
  if Headers then
    Write(', its headers read before');
  Write(': ');
  try
    if Early then
      Settle(C);
    if Early and Headers then
      Write('(', call.Header('x-none'), ') ');
    call.Send('hello');
    call.CloseSend;
    if Headers then
      Write('(', call.Header('x-none'), ') ');
    Writeln(Length(call.ReceiveOnly), ' bytes');
  except
    on E: EGrpcError do
      Writeln(GrpcStatusName(E.Code), ' "', E.Message, '"');
  end;
end;

var
  l: TSocket;
  c: TGrpcChannel;
  i: Integer;
begin
  Answered := TCount.Create(0);
  l := NetListen(0, 16, false);
  detached Http2ServeAsync(l, @Serve);
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  for i := 1 to 6 do
    Ask(c, Paths[i], true, false);
  for i := 1 to 4 do
    Ask(c, Paths[i], true, true);
  Ask(c, '/read/502', false, false);
  Ask(c, '/read/502', false, true);
  c.Free;
  { the channel is as good as before, and the server too }
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  Ask(c, '/http/504', false, false);
  c.Free;
end.
