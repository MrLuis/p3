(* gRPC against random input, from a fixed seed (an argument: another; a second
   one: how many rounds). Messages with maps, oneofs and messages in messages
   survive their encoding; changed bytes are refused with EProtoError or
   decoded to something that survives it too. A server that is sent changed
   messages, prefixes and compressed data, in pieces of any size, ends each
   call with a status and goes on; a client that is answered with them gets
   EGrpcError, or messages. No other exception comes out, anywhere.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/netgrpc-fuzz.expected
*)
{$H+}
{$heapstats on}
program netgrpc_fuzz;
uses sysutils, threading, netasync, nethttp2, protobuf, gzip, netgrpc,
  google_protobuf_struct_pb, google_protobuf_any_pb, google_rpc_status_pb;

type
  TCount = specialize TAtomic<Integer>;

var
  Seed: QWord = 20261231;
  Rounds: Integer = 300;
  Others: TCount;                   { exceptions that should not be }

function Rnd(N: Integer): Integer;
begin
  { xorshift }
  Seed := Seed xor (Seed shl 13);
  Seed := Seed xor (Seed shr 7);
  Seed := Seed xor (Seed shl 17);
  Result := Integer((Seed shr 11) mod QWord(N));
end;

function RndBytes(Max: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, Rnd(Max + 1));
  for i := 1 to Length(Result) do
    Result[i] := Chr(Rnd(256));
end;

function RndText(Max: Integer): string;
var
  i: Integer;
begin
  Result := '';
  for i := 1 to Rnd(Max + 1) do
    if Rnd(8) = 0 then
      Result := Result + 'ñ'
    else
      Result := Result + Chr(32 + Rnd(95));
end;

procedure Fill(V: TValue; Depth: Integer);
var
  i: Integer;
begin
  case Rnd(if Depth > 0 then 6 else 4) of
    0: V.NullValue := 0;
    1: V.NumberValue := (Rnd(2000000) - 1000000) / 64;
    2: V.StringValue := RndText(30);
    3: V.BoolValue := Rnd(2) = 0;
    4:
      begin
        V.StructValue := TStruct.Create;
        SetLength(V.StructValue.Fields, Rnd(4));
        for i := 0 to High(V.StructValue.Fields) do
        begin
          V.StructValue.Fields[i] := TStruct_FieldsEntry.Create;
          V.StructValue.Fields[i].Key := IntToStr(i) + RndText(5);
          V.StructValue.Fields[i].Value := TValue.Create;
          Fill(V.StructValue.Fields[i].Value, Depth - 1);
        end;
      end;
    5:
      begin
        V.ListValue := TListValue.Create;
        SetLength(V.ListValue.Values, Rnd(5));
        for i := 0 to High(V.ListValue.Values) do
        begin
          V.ListValue.Values[i] := TValue.Create;
          Fill(V.ListValue.Values[i], Depth - 1);
        end;
      end;
  end;
end;

function RndMessage: string;
var
  v: TValue owned;
begin
  v := TValue.Create;
  Fill(v, 5);
  Result := v.ToBytes;
end;

{ some bytes changed, taken away or put in }
function Changed(const S: string): string;
var
  i, p: Integer;
begin
  Result := S;
  for i := 0 to Rnd(4) do
  begin
    if Result = '' then
      exit(RndBytes(20));
    p := 1 + Rnd(Length(Result));
    case Rnd(6) of
      0, 1: Result[p] := Chr(Rnd(256));
      2: Result[p] := Chr(Ord(Result[p]) xor (1 shl Rnd(8)));
      3: Delete(Result, p, 1 + Rnd(5));
      4: Insert(RndBytes(6), Result, p);
      5: SetLength(Result, p - 1);
    end;
  end;
end;

procedure Messages;
var
  a, b: TValue owned;
  st: TStatus owned;
  s, t, u: string;
  i, same, fine, refused, stable: Integer;
begin
  same := 0;
  fine := 0;
  refused := 0;
  stable := 0;
  a := TValue.Create;
  b := TValue.Create;
  st := TStatus.Create;
  for i := 1 to Rounds * 20 do
  begin
    s := RndMessage;
    a.FromBytes(s);
    if a.ToBytes = s then
      same := same + 1;
    t := if Rnd(20) = 0 then RndBytes(60) else Changed(s);
    try
      if Rnd(5) = 0 then
        st.FromBytes(t)
      else
      begin
        a.FromBytes(t);
        u := a.ToBytes;
        b.FromBytes(u);
        if b.ToBytes = u then
          stable := stable + 1;
        fine := fine + 1;
      end;
    except
      on E: EProtoError do
        refused := refused + 1;
      on E: Exception do
        begin
          Others.Increment;
          Writeln(E.ClassName, ' ', E.Message);
        end;
    end;
  end;
  Writeln('messages: survived ', same = Rounds * 20, ', changed ones: some fine ', fine > 0,
          ', some refused ', refused > 0, ', stable ', stable = fine);
end;

{ messages as they are sent, and what is not quite that }
function Conversation(out Valid: Boolean): string;
var
  i, n: Integer;
  m, one: string;
  flag: Char;
begin
  Result := '';
  Valid := Rnd(4) = 0;
  for i := 1 to Rnd(4) do
  begin
    m := RndMessage;
    flag := #0;
    if Rnd(3) = 0 then
    begin
      m := GzipCompress(m, 1 + Rnd(9));
      flag := #1;
    end;
    if not Valid and (Rnd(3) = 0) then
      m := Changed(m);
    n := Length(m);
    one := flag + Chr(n shr 24) + Chr(n shr 16 and 255) + Chr(n shr 8 and 255) +
           Chr(n and 255) + m;
    if not Valid and (Rnd(4) = 0) then
      one := Changed(one);
    Result := Result + one;
  end;
  if not Valid and (Rnd(10) = 0) then
    Result := RndBytes(50);
end;

{ in pieces of any size }
procedure WriteAll(S: THttp2Stream; const Bytes: string; Last: Boolean);
var
  p, n: Integer;
begin
  p := 1;
  while p <= Length(Bytes) do
  begin
    n := 1 + Rnd(if Rnd(3) = 0 then 8 else 300);
    S.Write(Copy(Bytes, p, n), false);
    p := p + n;
  end;
  if Last then
    S.Write('', true);
end;

procedure Echo(Call: TGrpcServerCall);
var
  v: TValue owned;
begin
  v := TValue.Create;
  while Call.Receive(v) do
    Call.Send(v);
end;

procedure Report(Call: TGrpcServerCall; E: Exception);
begin
  Others.Increment;
  Writeln('the server: ', E.ClassName, ' ', E.Message);
end;

procedure Servers;
var
  server: TGrpcServer;
  l: TSocket;
  c: THttp2Client;
  s: THttp2Stream;
  t: THttp2Headers;
  bytes, status: string;
  i, ended, well, badly, wrong: Integer;
  valid: Boolean;
begin
  server := TGrpcServer.Create;
  server.OnError := @Report;
  server.MaxReceiveBytes := 20000;
  server.Add('/f.F/Echo', @Echo);
  l := NetListen(0, 20, false);
  detached server.Serve(l);
  c := Wait(Http2Connect('127.0.0.1', NetBoundPort(l)));
  ended := 0;
  well := 0;
  badly := 0;
  wrong := 0;
  for i := 1 to Rounds do
  begin
    bytes := Conversation(valid);
    s := c.Open('POST', '/f.F/Echo', [Http2Header('content-type', 'application/grpc'),
                Http2Header('te', 'trailers'), Http2Header('grpc-encoding', 'gzip')], false);
    try
      { (it may end the call before it has everything) }
      try
        WriteAll(s, bytes, true);
      except
        on E: EHttp2StreamError do ;
      end;
      while s.Read <> '' do ;
    except
      on E: EHttp2StreamError do ;
    end;
    t := s.Trailers;
    if Length(t) = 0 then
      t := s.Headers;
    status := Http2Value(t, 'grpc-status');
    if status <> '' then
      ended := ended + 1;
    if status = '0' then
      well := well + 1
    else
      badly := badly + 1;
    if valid and (status <> '0') then
      wrong := wrong + 1;
    s.Free;
  end;
  Writeln('server: each call has a status ', ended = Rounds, ', some well ', well > 0,
          ', some not ', badly > 0, ', valid ones that failed: ', wrong);
  c.Free;
end;

{ answers with a conversation, whatever it is asked }
procedure Babble(S: THttp2Stream);
var
  bytes: string;
  valid: Boolean;
  h: THttp2Headers;
begin
  while S.Read <> '' do ;
  bytes := Conversation(valid);
  S.SendHeaders(if valid or (Rnd(10) > 0) then 200 else 100 * (2 + Rnd(4)) + Rnd(30),
                [Http2Header('content-type', if valid or (Rnd(10) > 0) then 'application/grpc' else 'text/html'),
                 Http2Header('grpc-encoding', if valid or (Rnd(10) > 0) then 'gzip' else 'br'),
                 Http2Header('x-valid', if valid then '1' else '0')]);
  WriteAll(S, bytes, false);
  if valid or (Rnd(5) > 0) then
  begin
    SetLength(h, 2);
    h[0] := Http2Header('grpc-status', if valid or (Rnd(2) = 0) then '0' else RndText(3));
    h[1] := Http2Header('grpc-message', if valid or (Rnd(2) = 0) then '%' else RndText(10));
    try
      S.SendTrailers(h);
    except
      { (a value that no header may have: it starts with a space) }
      on E: EHttp2Error do
        S.Cancel;
    end;
  end
  else if Rnd(2) = 0 then
    S.Cancel
  else
    S.Write('', true);
end;

procedure Clients;
var
  l: TSocket;
  c: TGrpcChannel;
  k: TGrpcClientCall;
  v: TValue owned;
  i, well, badly, wrong: Integer;
begin
  l := NetListen(0, 20, false);
  detached Http2ServeAsync(l, @Babble);
  c := TGrpcChannel.Create('127.0.0.1', NetBoundPort(l));
  c.MaxReceiveBytes := 20000;
  v := TValue.Create;
  well := 0;
  badly := 0;
  wrong := 0;
  for i := 1 to Rounds do
  begin
    k := c.Open('/f.F/Any');
    try
      k.CloseSend;
      while k.Receive(v) do ;
      well := well + 1;
    except
      on E: EGrpcError do
      begin
        badly := badly + 1;
        try
          if k.Header('x-valid') = '1' then
          begin
            wrong := wrong + 1;
            Writeln(E.Message);
          end;
        except
          on E: EGrpcError do ;
          on E: EHttp2Error do ;
        end;
      end;
      on E: Exception do
      begin
        Others.Increment;
        Writeln('the client: ', E.ClassName, ' ', E.Message);
      end;
    end;
    k.Free;
  end;
  Writeln('client: some well ', well > 0, ', some not ', badly > 0,
          ', valid ones that failed: ', wrong);
  c.Free;
end;

begin
  if ParamCount > 0 then
    Seed := QWord(StrToInt64(ParamStr(1))) * 2654435761 + 1;
  if ParamCount > 1 then
    Rounds := StrToInt(ParamStr(2));
  Others := TCount.Create(0);
  Messages;
  Servers;
  Clients;
  Writeln('other exceptions: ', Others.Load);
end.
