{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* netws - WebSockets (RFC 6455) for p3's servers and clients, on nethttp's
   two engines. Needs --mode=objfpc.

   A server: a handler that accepts the upgrade.

     async engine (HttpServeAsync): the session runs in the connection's
     task, and Receive parks it until a message comes:

       r.Get('/echo', procedure(C: THttpContext; R: TRouteContext) =>
         WsAccept(C, procedure(Ws: TWebSocket) => begin
           var M: TWsMessage;
           while Ws.Receive(M) do
             Ws.Send(M);
         end));

     loop engine (HttpServeLoop): callbacks on the loop's thread:

       var E: TWsEvents;
       E.OnMessage := procedure(Ws: TWebSocket; const M: TWsMessage) => Ws.Send(M);
       r.Get('/echo', procedure(C: THttpContext; R: TRouteContext) => WsAcceptLoop(C, E));

   WsAccept / WsAcceptLoop check the handshake: a request that is not a
   WebSocket one gets 400 (426 for another protocol version) and False.
   Protocols: the subprotocols the server speaks, comma-separated, in its
   order of preference: the first the client offers is chosen
   (Ws.Subprotocol), none if the client offers none of them.

   A client (in a task: await WsConnect(...); elsewhere, Wait):

       Ws := Wait(WsConnect('ws://127.0.0.1:8080/echo'));
       Ws.SendText('hello');
       if Ws.Receive(M) then WriteLn(M.Data);
       Ws.Close;
       Ws.Free;

   Messages are whole: fragments are joined, and a text message is valid
   UTF-8 (or the connection closes with 1007). Pings are answered with
   pongs. Close(Code, Reason) starts the closing handshake: Receive returns
   False once the peer has answered (CloseCode, CloseReason: what the peer
   sent, 1006 if the connection ended without a close frame). Protocol
   errors close with their code (1002, 1007, 1009). Limits: WsLimits.

   Sending: on the async engine from any task (one sender at a time: a
   message is never cut by another); on the loop engine from the loop's own
   thread (its callbacks and timers). Sending after Close does nothing.

   Not here: extensions (permessage-deflate). *)
unit netws;

{$H+}
{$modeswitch advancedrecords}

interface

{$IFNDEF P3_OBJFPC}
uses netws_needs_mode_objfpc;
{$ELSE}
uses sysutils, threading, netasync, netloop, nettls, nethttp, hashes;

const
  { close codes (RFC 6455, section 7.4.1) }
  WsNormal = 1000;
  WsGoingAway = 1001;
  WsProtocolError = 1002;
  WsUnsupportedData = 1003;
  WsNoStatus = 1005;       { (received: a close frame without a code) }
  WsAbnormal = 1006;       { (received: the connection ended without one) }
  WsInvalidData = 1007;
  WsPolicyViolation = 1008;
  WsTooBig = 1009;
  WsInternalError = 1011;

type
  EWsError = class(Exception);

  TWsLimits = record
    MaxMessageBytes: Integer;  { a message (all its fragments) larger closes with 1009 }
  end;

  TWsMessage = record
    Binary: Boolean;
    Data: string;
  end;

  TWebSocket = class;
  TWsSession = reference to procedure(Ws: TWebSocket);
  TWsMessageProc = reference to procedure(Ws: TWebSocket; const Msg: TWsMessage);
  TWsCloseProc = reference to procedure(Ws: TWebSocket; Code: Integer; const Reason: string);

  { the loop engine's callbacks (any may be nil) }
  TWsEvents = record
    OnOpen: TWsSession;
    OnMessage: TWsMessageProc;
    { the connection is closing or closed: Code and Reason are the peer's
      close frame, or the error's (1002, 1007, 1009), or 1006 }
    OnClose: TWsCloseProc;
  end;

  TWsEventKind = (weNone, weMessage, wePing, wePong, weClose, weError);

  { What the frames in a buffer say, one frame at a time: the protocol for
    both engines and both ends. }
  TWsReader = record
    Server: Boolean;           { frames must come masked (a client's) }
    InMessage: Boolean;
    MsgBinary: Boolean;
    Msg: string;
    { a reader with no message started; AsServer: frames must come masked }
    procedure Init(AsServer: Boolean);
    { one frame from P[0..Len): False when it is not all there yet. Used:
      its bytes. Kind: what it completed (weNone for a fragment) and Data
      (a message's or ping's bytes, a close's reason), Code (close, error). }
    function Next(P: PAnsiChar; Len: Integer; out Used: Integer; out Kind: TWsEventKind;
                  out Data: string; out Code: Integer): Boolean;
  end;

  { One WebSocket connection. }
  TWebSocket = class
  private
    FClient: Boolean;
    FCloseSent, FCloseReceived: Boolean;
    FCloseCode: Integer;
    FCloseReason: string;
    FSubprotocol: string;
    FMasks: string;
    FMaskPos: Integer;
    function NextMask: string;
    procedure SendFrame(Opcode: Integer; const Payload: string);
  protected
    FReader: TWsReader;
    { the bytes of whole frames, sent as one piece }
    procedure Transmit(const Bytes: string); virtual; abstract;
  public
    { the program's: anything to keep with the connection (not freed) }
    Data: TObject;
    procedure SendText(const S: string);
    procedure SendBinary(const S: string);
    procedure Send(const Msg: TWsMessage);
    procedure Ping(const Payload: string = '');
    { starts the closing handshake (once) }
    procedure Close(Code: Integer = WsNormal; const Reason: string = '');
    { (async engine) the next message; False once the connection is
      closing or closed (CloseCode / CloseReason). Pings are answered
      meanwhile. On the loop engine: EWsError (use OnMessage). }
    function Receive(out Msg: TWsMessage): Boolean; virtual;
    property IsClient: Boolean read FClient;
    property Subprotocol: string read FSubprotocol;
    property CloseCode: Integer read FCloseCode;
    property CloseReason: string read FCloseReason;
    property Closing: Boolean read FCloseSent;
  end;

var
  WsLimits: TWsLimits;

{ Is this request asking for a WebSocket (a GET with Upgrade: websocket)? }
function WsIsUpgrade(C: THttpContext): Boolean;
{ (async engine) accepts the upgrade and runs Session on the connection's
  task once the 101 is sent; the connection closes when Session returns.
  False (and an error answer set) when the request is not a valid
  WebSocket handshake. }
function WsAccept(C: THttpContext; const Session: TWsSession;
                  const Protocols: string = ''): Boolean;
{ (loop engine) accepts the upgrade; Events get the connection's
  messages, on the loop's thread. }
function WsAcceptLoop(C: THttpContext; const Events: TWsEvents;
                      const Protocols: string = ''): Boolean;
{ A client connection (ws:// or wss://host[:port][/path]): the handshake
  done, or EWsError (ENetError / ETlsError for the connection itself).
  Async, as NetConnect is: `await WsConnect(...)` in a task,
  `Wait(WsConnect(...))` elsewhere. Free it when done (that closes the
  socket; Close first for a clean end). }
function WsConnect(const Url: string; const Protocols: string = '';
                   TlsConfig: TTlsClientConfig = nil): async TWebSocket;

{ Sec-WebSocket-Accept for Key: base64(SHA-1(Key + the RFC's GUID)) }
function WsAcceptKey(const Key: string): string;
{ Is S valid UTF-8 (no overlong forms, no surrogates, up to U+10FFFF)? }
function WsValidUtf8(const S: string): Boolean;
{ A frame (RFC 6455, section 5.2): FIN set, masked with Mask (4 bytes)
  unless Mask is ''. }
function WsFrame(Opcode: Integer; const Payload, Mask: string): string;
{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

const
  WsGuid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
  OpCont = 0;
  OpText = 1;
  OpBinary = 2;
  OpClose = 8;
  OpPing = 9;
  OpPong = 10;

function atomic_cas32(p: Pointer; expected, v: LongInt): LongInt; cdecl; external name '__pas_atomic_cas32';
procedure atomic_store32(p: Pointer; v: LongInt); cdecl; external name '__pas_atomic_store32';

{ ---- helpers ---- }

function WsAcceptKey(const Key: string): string;
begin
  Result := Base64Encode(BytesToStr(Sha1(Key + WsGuid)));
end;

function WsValidUtf8(const S: string): Boolean;
var
  i, n, need, first: Integer;
  c: Byte;
  cp, lo: Cardinal;
begin
  Result := false;
  n := Length(S);
  i := 0; { how many bytes were read }
  while i < n do
  begin
    invariant (i >= 0) and (i <= n);
    decreases n - i;
    i := i + 1;
    first := i;
    c := Ord(S[i]);
    if c < $80 then
      continue;
    if (c >= $C2) and (c <= $DF) then begin need := 1; cp := c and $1F; lo := $80; end
    else if (c >= $E0) and (c <= $EF) then begin need := 2; cp := c and $0F; lo := $800; end
    else if (c >= $F0) and (c <= $F4) then begin need := 3; cp := c and $07; lo := $10000; end
    else
      exit;
    if need > n - i then
      exit;
    while need > 0 do
    begin
      invariant (need >= 0) and (need <= 3) and (i >= first) and (need <= n - i);
      invariant ((need = 3) implies (cp < 8)) and ((need = 2) implies (cp < $200)) and
        ((need = 1) implies (cp < $8000));
      decreases need;
      i := i + 1;
      c := Ord(S[i]);
      if (c and $C0) <> $80 then
        exit;
      cp := (cp shl 6) or (c and $3F);
      need := need - 1;
    end;
    if (cp < lo) or (cp > $10FFFF) or ((cp >= $D800) and (cp <= $DFFF)) then
      exit;
  end;
  Result := true;
end;

function WsFrame(Opcode: Integer; const Payload, Mask: string): string;
var
  n, h, i: Integer;
  len: Int64;
  r: string;
begin
  len := Length(Payload);
  if len < 126 then h := 2
  else if len < 65536 then h := 4
  else h := 10;
  if Mask <> '' then
    h := h + 4;
  SetLength(r, h + len);
  r[1] := Chr($80 or (Opcode and $0F));
  if len < 126 then
  begin
    r[2] := Chr(len);
    n := 3;
  end
  else if len < 65536 then
  begin
    r[2] := Chr(126);
    r[3] := Chr((len shr 8) and $FF);
    r[4] := Chr(len and $FF);
    n := 5;
  end
  else
  begin
    r[2] := Chr(127);
    for i := 0 to 7 do
      r[3 + i] := Chr((len shr (56 - 8 * i)) and $FF);
    n := 11;
  end;
  if Mask <> '' then
  begin
    r[2] := Chr(Ord(r[2]) or $80);
    for i := 0 to 3 do
      r[n + i] := Mask[i + 1];
    n := n + 4;
    for i := 0 to len - 1 do
      r[n + i] := Chr(Ord(Payload[i + 1]) xor Ord(Mask[(i mod 4) + 1]));
  end
  else if len > 0 then
    Move(Payload[1], r[n], len);
  Result := r;
end;

{ ---- the reader ---- }

function ValidCloseCode(Code: Integer): Boolean;
begin
  Result := ((Code >= 1000) and (Code <= 1003)) or ((Code >= 1007) and (Code <= 1014)) or
            ((Code >= 3000) and (Code <= 4999));
end;

procedure TWsReader.Init(AsServer: Boolean);
begin
  Server := AsServer;
  InMessage := false;
  MsgBinary := false;
  Msg := '';
end;

function TWsReader.Next(P: PAnsiChar; Len: Integer; out Used: Integer; out Kind: TWsEventKind;
                        out Data: string; out Code: Integer): Boolean;
var
  b0, b1: Byte;
  fin, masked: Boolean;
  op, h, i: Integer;
  plen: Int64;
  mask: array[0..3] of Byte;
  payload: string;

  procedure Fail(C: Integer; const Why: string);
  begin
    Kind := weError;
    Code := C;
    Data := Why;
    Used := Len;
  end;

begin
  Used := 0;
  Kind := weNone;
  Data := '';
  Code := 0;
  Result := false;
  if Len < 2 then
    exit;
  unsafe
    b0 := Byte(P[0]);
    b1 := Byte(P[1]);
    fin := (b0 and $80) <> 0;
    op := b0 and $0F;
    masked := (b1 and $80) <> 0;
    plen := b1 and $7F;
    h := 2;
    if plen = 126 then
    begin
      if Len < 4 then exit;
      plen := (Int64(Byte(P[2])) shl 8) or Byte(P[3]);
      h := 4;
    end
    else if plen = 127 then
    begin
      if Len < 10 then exit;
      if (Byte(P[2]) and $80) <> 0 then
      begin
        Result := true;
        Fail(WsProtocolError, 'a frame length with its top bit set');
        exit;
      end;
      plen := 0;
      for i := 2 to 9 do
        plen := (plen shl 8) or Byte(P[i]);
      h := 10;
    end;
    { what can be refused before the payload is here }
    Result := true;
    if (b0 and $70) <> 0 then
    begin
      Fail(WsProtocolError, 'reserved bits set (no extension was agreed)');
      exit;
    end;
    if not (op in [OpCont, OpText, OpBinary, OpClose, OpPing, OpPong]) then
    begin
      Fail(WsProtocolError, 'unknown opcode ' + IntToStr(op));
      exit;
    end;
    if masked <> Server then
    begin
      if Server then
        Fail(WsProtocolError, 'a client frame that is not masked')
      else
        Fail(WsProtocolError, 'a server frame that is masked');
      exit;
    end;
    if (op >= 8) and (not fin or (plen > 125)) then
    begin
      Fail(WsProtocolError, 'a control frame that is fragmented or longer than 125 bytes');
      exit;
    end;
    if (op < 8) and (plen + Length(Msg) > WsLimits.MaxMessageBytes) then
    begin
      Fail(WsTooBig, 'a message larger than ' + IntToStr(WsLimits.MaxMessageBytes) + ' bytes');
      exit;
    end;
    if (op = OpCont) and not InMessage then
    begin
      Fail(WsProtocolError, 'a continuation frame without a message');
      exit;
    end;
    if (op in [OpText, OpBinary]) and InMessage then
    begin
      Fail(WsProtocolError, 'a new message before the last one ended');
      exit;
    end;
    if masked then
    begin
      if Len < h + 4 then
      begin
        Result := false;
        exit;
      end;
      for i := 0 to 3 do
        mask[i] := Byte(P[h + i]);
      h := h + 4;
    end;
    if Len - h < plen then
    begin
      Result := false;               { the payload is not all here yet }
      exit;
    end;
    SetLength(payload, plen);
    if plen > 0 then
    begin
      Move((P + h)^, payload[1], plen);
      if masked then
        for i := 0 to plen - 1 do
          payload[i + 1] := Chr(Ord(payload[i + 1]) xor mask[i mod 4]);
    end;
  end;
  Used := h + Integer(plen);

  case op of
    OpPing:
      begin
        Kind := wePing;
        Data := payload;
      end;
    OpPong:
      begin
        Kind := wePong;
        Data := payload;
      end;
    OpClose:
      begin
        if plen = 1 then
        begin
          Fail(WsProtocolError, 'a close frame of 1 byte');
          exit;
        end;
        Kind := weClose;
        if plen = 0 then
          Code := WsNoStatus
        else
        begin
          Code := (Ord(payload[1]) shl 8) or Ord(payload[2]);
          Data := Copy(payload, 3, MaxInt);
          if not ValidCloseCode(Code) then
          begin
            Fail(WsProtocolError, 'close code ' + IntToStr(Code) + ' is not one to send');
            exit;
          end;
          if not WsValidUtf8(Data) then
          begin
            Fail(WsInvalidData, 'a close reason that is not UTF-8');
            exit;
          end;
        end;
      end;
  else
    { text, binary, continuation }
    if op <> OpCont then
    begin
      InMessage := true;
      MsgBinary := op = OpBinary;
      Msg := payload;
    end
    else
      Msg := Msg + payload;
    if fin then
    begin
      InMessage := false;
      Data := Msg;
      Msg := '';
      if not MsgBinary and not WsValidUtf8(Data) then
      begin
        Fail(WsInvalidData, 'a text message that is not UTF-8');
        exit;
      end;
      Kind := weMessage;
    end;
  end;
end;

{ ---- TWebSocket ---- }

function TWebSocket.NextMask: string;
var
  g: TGUID;
begin
  if FMaskPos + 4 > Length(FMasks) then
  begin
    if CreateGUID(g) <> 0 then
      raise EWsError.Create('netws: no random bytes for a mask');
    SetLength(FMasks, 16);
    unsafe
    Move(g, FMasks[1], 16);
    end;
    FMaskPos := 0;
  end;
  Result := Copy(FMasks, FMaskPos + 1, 4);
  FMaskPos := FMaskPos + 4;
end;

procedure TWebSocket.SendFrame(Opcode: Integer; const Payload: string);
begin
  if FClient then
    Transmit(WsFrame(Opcode, Payload, NextMask))
  else
    Transmit(WsFrame(Opcode, Payload, ''));
end;

procedure TWebSocket.SendText(const S: string);
begin
  if not FCloseSent then
    SendFrame(OpText, S);
end;

procedure TWebSocket.SendBinary(const S: string);
begin
  if not FCloseSent then
    SendFrame(OpBinary, S);
end;

procedure TWebSocket.Send(const Msg: TWsMessage);
begin
  if Msg.Binary then SendBinary(Msg.Data) else SendText(Msg.Data);
end;

procedure TWebSocket.Ping(const Payload: string);
begin
  if not FCloseSent then
    SendFrame(OpPing, Copy(Payload, 1, 125));
end;

procedure TWebSocket.Close(Code: Integer; const Reason: string);
begin
  if FCloseSent then
    exit;
  FCloseSent := true;
  if Code = WsNoStatus then
    SendFrame(OpClose, '')
  else
    SendFrame(OpClose, Chr((Code shr 8) and $FF) + Chr(Code and $FF) + Copy(Reason, 1, 123));
end;

function TWebSocket.Receive(out Msg: TWsMessage): Boolean;
begin
  Msg.Binary := false;
  Msg.Data := '';
  Result := false;
  raise EWsError.Create('netws: Receive is for the async engine (use TWsEvents.OnMessage)');
end;

{ ---- the async engine ---- }

function pas_in_task: LongInt; cdecl; external name '__pas_in_task';

{ In a task (a server's session, a client in a task), the Direct calls
  park it. Outside one (a client on the main thread) they would block the
  thread, and its other tasks (a server in the same program, say) with it:
  Wait runs them meanwhile. (Wait inside a task would instead hold a pool
  thread while the call's own task needs one.) }
function SockRecv(S: TSocket; Buf: Pointer; Max: Integer): LongInt;
begin
  if pas_in_task <> 0 then
    Result := NetReadIntoDirect(S, Buf, Max)
  else
    Result := Wait(NetReadInto(S, Buf, Max));
end;

procedure SockSend(S: TSocket; Buf: Pointer; Len: Integer);
begin
  if pas_in_task <> 0 then
    NetSendPtrDirect(S, Buf, Len)
  else
    Wait(NetSendPtr(S, Buf, Len));
end;

type
  TWsAsync = class(TWebSocket)
  private
    FSock: TSocket;
    FTls: TTlsStream;
    FOwnsSocket: Boolean;
    FOwnsTls: Boolean;
    FIn: string;
    FHead: Integer;          { the first byte of FIn not read yet }
    FSendLock: LongInt;      { 1 while a task sends (atomic) }
    function Fill: Boolean;
  protected
    procedure Transmit(const Bytes: string); override;
  public
    constructor Create(Sock: TSocket; const Pending: string; Client, OwnsSocket: Boolean);
    destructor Destroy; override;
    function Receive(out Msg: TWsMessage): Boolean; override;
  end;

constructor TWsAsync.Create(Sock: TSocket; const Pending: string; Client, OwnsSocket: Boolean);
begin
  inherited Create;
  FSock := Sock;
  FTls := nil;
  FIn := Pending;
  FHead := 0;
  FClient := Client;
  FOwnsSocket := OwnsSocket;
  FOwnsTls := false;
  FReader.Init(not Client);
  FCloseCode := WsAbnormal;
  FSendLock := 0;
end;

destructor TWsAsync.Destroy;
begin
  if FOwnsTls and (FTls <> nil) then
  begin
    try
      FTls.CloseNotify;
    except
    end;
    FTls.Free;
  end
  else if FOwnsSocket then
    NetClose(FSock);
  inherited Destroy;
end;

procedure TWsAsync.Transmit(const Bytes: string);
begin
  { one sender at a time; a task waiting for its turn parks (Sleep) }
  unsafe
  while atomic_cas32(@FSendLock, 0, 1) = 0 do
    Sleep(1);
  end;
  try
    try
      if Length(Bytes) > 0 then
        if FTls <> nil then
          FTls.WritePtr(@Bytes[1], Length(Bytes))
        else
          SockSend(FSock, @Bytes[1], Length(Bytes));
    except
      on ENetError do ;      { the peer is gone: Receive will say so }
    end;
  finally
    unsafe
    atomic_store32(@FSendLock, 0);
    end;
  end;
end;

{ more bytes into FIn; False at the end of the connection }
function TWsAsync.Fill: Boolean;
var
  buf: array[0..65535] of AnsiChar;
  n: LongInt;
begin
  if FHead > 0 then
  begin
    Delete(FIn, 1, FHead);
    FHead := 0;
  end;
  try
    if FTls <> nil then
      n := FTls.ReadInto(@buf[0], SizeOf(buf))
    else
      n := SockRecv(FSock, @buf[0], SizeOf(buf));
  except
    on ENetError do
      n := 0;
  end;
  if n <= 0 then
    exit(false);
  SetLength(FIn, Length(FIn) + n);
  Move(buf[0], FIn[Length(FIn) - n + 1], n);
  Result := true;
end;

function TWsAsync.Receive(out Msg: TWsMessage): Boolean;
var
  used, code: Integer;
  kind: TWsEventKind;
  data: string;
  p: PAnsiChar;
begin
  Msg.Binary := false;
  Msg.Data := '';
  Result := false;
  if FCloseReceived then
    exit;
  while true do
  begin
    p := nil;
    if Length(FIn) > FHead then
    begin
      unsafe
      p := PAnsiChar(FIn) + FHead;
      end;
    end;
    if (p = nil) or not FReader.Next(p, Length(FIn) - FHead, used, kind, data, code) then
    begin
      if not Fill then
      begin
        FCloseReceived := true;   { ended without a close frame: 1006 }
        exit;
      end;
      continue;
    end;
    FHead := FHead + used;
    case kind of
      weMessage:
        begin
          if FCloseSent then
            continue;              { (after our close: dropped) }
          Msg.Binary := FReader.MsgBinary;
          Msg.Data := data;
          exit(true);
        end;
      wePing:
        if not FCloseSent then
          SendFrame(OpPong, data);
      weClose:
        begin
          FCloseReceived := true;
          FCloseCode := code;
          FCloseReason := data;
          if not FCloseSent then
          begin
            if code = WsNoStatus then Close(WsNoStatus) else Close(code);
          end;
          exit;
        end;
      weError:
        begin
          FCloseReceived := true;
          FCloseCode := code;
          FCloseReason := data;
          Close(code, data);
          exit;
        end;
    end;
  end;
end;

{ ---- the loop engine ---- }

type
  TWsLoopSocket = class(TWebSocket)
  private
    FConn: TLoopConn;
  protected
    procedure Transmit(const Bytes: string); override;
  end;

  TWsTakeover = class(THttpTakeover)
  private
    FWs: TWsLoopSocket;
    FEvents: TWsEvents;
    FReported: Boolean;
    procedure Report(Code: Integer; const Reason: string);
  public
    destructor Destroy; override;
    procedure Data(C: TLoopConn); override;
    procedure Closed(C: TLoopConn); override;
  end;

procedure TWsLoopSocket.Transmit(const Bytes: string);
begin
  if (FConn <> nil) and not FConn.Closing then
    FConn.Write(Bytes);
end;

destructor TWsTakeover.Destroy;
begin
  FWs.Free;
  inherited Destroy;
end;

procedure TWsTakeover.Report(Code: Integer; const Reason: string);
begin
  if FReported then
    exit;
  FReported := true;
  FWs.FCloseCode := Code;
  FWs.FCloseReason := Reason;
  if Assigned(FEvents.OnClose) then
    FEvents.OnClose(FWs, Code, Reason);
end;

procedure TWsTakeover.Data(C: TLoopConn);
var
  used, code: Integer;
  kind: TWsEventKind;
  data: string;
  msg: TWsMessage;
begin
  while (C.InCount > 0) and not FWs.FCloseReceived and not C.Closing do
  begin
    if not FWs.FReader.Next(C.InPtr, C.InCount, used, kind, data, code) then
      break;
    C.Consume(used);
    case kind of
      weMessage:
        if not FWs.FCloseSent and Assigned(FEvents.OnMessage) then
        begin
          msg.Binary := FWs.FReader.MsgBinary;
          msg.Data := data;
          FEvents.OnMessage(FWs, msg);
        end;
      wePing:
        if not FWs.FCloseSent then
          FWs.SendFrame(OpPong, data);
      weClose:
        begin
          FWs.FCloseReceived := true;
          if not FWs.FCloseSent then
            FWs.Close(code);
          Report(code, data);
          C.Close;               { (after what is queued: our close) }
        end;
      weError:
        begin
          FWs.FCloseReceived := true;
          FWs.Close(code, data);
          Report(code, data);
          C.Close;
        end;
    end;
  end;
  if C.Closing then
    C.Consume(C.InCount);
end;

procedure TWsTakeover.Closed(C: TLoopConn);
  requires FWs <> nil;
begin
  FWs.FConn := nil;
  Report(WsAbnormal, '');
end;

{ ---- the server's handshake ---- }

function HasToken(const Value, Token: string): Boolean;
var
  v, t: string;
  i, start: Integer;
begin
  v := LowerCase(Value) + ',';
  start := 0; { the last ',' }
  for i := 1 to Length(v) do
  begin
    invariant (start >= 0) and (start < i);
    if v[i] = ',' then
    begin
      t := Trim(Copy(v, start + 1, i - start - 1));
      if t = Token then
        exit(true);
      start := i;
    end;
  end;
  Result := false;
end;

function WsIsUpgrade(C: THttpContext): Boolean;
begin
  Result := (C.Method = 'GET') and HasToken(C.Header('Upgrade'), 'websocket');
end;

{ checks the request and sets the 101 (or the error answer) }
{ the I-th (0-based) comma-separated item of S, trimmed; '' past the end }
function Item(const S: string; I: Integer): string;
  requires Length(S) < MaxInt;
var
  k, start, n: Integer;
begin
  n := 0;
  start := 0; { the last ',' }
  for k := 1 to Length(S) + 1 do
  begin
    invariant (start >= 0) and (start < k) and (n >= 0) and (n < k);
    if (k > Length(S)) or (S[k] = ',') then
    begin
      if n = I then
        exit(Trim(Copy(S, start + 1, k - start - 1)));
      n := n + 1;
      start := k;
    end;
  end;
  Result := '';
end;

function ItemCount(const S: string): Integer;
  requires Length(S) < MaxInt;
  ensures (Result >= 1) and (Result <= Length(S) + 1);
  modifies nothing;
var
  k: Integer;
begin
  Result := 1;
  for k := 1 to Length(S) do
  begin
    invariant (Result >= 1) and (Result <= k);
    if S[k] = ',' then
      Result := Result + 1;
  end;
end;

function Handshake(C: THttpContext; const Protocols: string; out Chosen: string): Boolean;
var
  key, raw, offered: string;
  i, j: Integer;
begin
  Result := false;
  Chosen := '';
  if (C.Method <> 'GET') or not HasToken(C.Header('Upgrade'), 'websocket') or
     not HasToken(C.Header('Connection'), 'upgrade') or (C.Version = 'HTTP/1.0') then
  begin
    C.Text(400, 'not a WebSocket handshake' + #10);
    exit;
  end;
  if Trim(C.Header('Sec-WebSocket-Version')) <> '13' then
  begin
    C.SetHeader('Sec-WebSocket-Version', '13');
    C.Text(426, 'WebSocket version 13 only' + #10);
    exit;
  end;
  key := Trim(C.Header('Sec-WebSocket-Key'));
  if not Base64Decode(key, raw) or (Length(raw) <> 16) then
  begin
    C.Text(400, 'a Sec-WebSocket-Key that is not 16 bytes in base64' + #10);
    exit;
  end;
  if (Protocols <> '') and C.HasHeader('Sec-WebSocket-Protocol') then
  begin
    offered := C.Header('Sec-WebSocket-Protocol');
    for i := 0 to ItemCount(Protocols) - 1 do
    begin
      for j := 0 to ItemCount(offered) - 1 do
        if (Item(Protocols, i) <> '') and (Item(Protocols, i) = Item(offered, j)) then
        begin
          Chosen := Item(Protocols, i);
          break;
        end;
      if Chosen <> '' then
        break;
    end;
  end;
  C.Status := 101;
  C.SetHeader('Upgrade', 'websocket');
  C.SetHeader('Sec-WebSocket-Accept', WsAcceptKey(key));
  if Chosen <> '' then
    C.SetHeader('Sec-WebSocket-Protocol', Chosen);
  Result := true;
end;

{ (a closure that captured a closure and passed it on would call it:
  p3 bug, see nethttp's THttpLoopBinding; the session is kept in an object) }
type
  TWsAsyncStart = class
    Session: TWsSession;
    Chosen: string;
    procedure Run(C: THttpContext);
  end;

  TWsLoopStart = class
    Events: TWsEvents;
    Chosen: string;
    procedure Run(C: THttpContext);
  end;

procedure TWsAsyncStart.Run(C: THttpContext);
var
  ws: TWsAsync;
begin
  ws := TWsAsync.Create(C.Socket, C.UpgradePending, false, false);
  ws.FTls := C.Tls;
  ws.FSubprotocol := Chosen;
  try
    Session(ws);
  finally
    ws.Free;
    Free;
  end;
end;

procedure TWsLoopStart.Run(C: THttpContext);
var
  t: TWsTakeover;
begin
  t := TWsTakeover.Create;
  t.FEvents := Events;
  t.FWs := TWsLoopSocket.Create;
  t.FWs.FConn := C.Conn;
  t.FWs.FClient := false;
  t.FWs.FReader.Init(true);
  t.FWs.FCloseCode := WsAbnormal;
  t.FWs.FSubprotocol := Chosen;
  C.Conn.Obj := t;
  Free;
  if Assigned(t.FEvents.OnOpen) then
    t.FEvents.OnOpen(t.FWs);
end;

function WsAccept(C: THttpContext; const Session: TWsSession; const Protocols: string): Boolean;
var
  chosen: string;
  s: TWsAsyncStart;
begin
  if C.Conn <> nil then
    raise EWsError.Create('netws: WsAccept is for the async engine (use WsAcceptLoop)');
  Result := Handshake(C, Protocols, chosen);
  if not Result then
    exit;
  s := TWsAsyncStart.Create;
  s.Session := Session;
  s.Chosen := chosen;
  C.Upgrade(procedure(X: THttpContext) => s.Run(X));
end;

function WsAcceptLoop(C: THttpContext; const Events: TWsEvents; const Protocols: string): Boolean;
var
  chosen: string;
  s: TWsLoopStart;
begin
  if C.Conn = nil then
    raise EWsError.Create('netws: WsAcceptLoop is for the loop engine (use WsAccept)');
  Result := Handshake(C, Protocols, chosen);
  if not Result then
    exit;
  s := TWsLoopStart.Create;
  s.Events := Events;
  s.Chosen := chosen;
  C.Upgrade(procedure(X: THttpContext) => s.Run(X));
end;

{ ---- the client ---- }

procedure ParseUrl(const Url: string; out IsTls: Boolean;
                   out Host: string; out Port: Integer; out Path: string);
var
  rest, hostPort: string;
  i: Integer;
begin
  if LowerCase(Copy(Url, 1, 6)) = 'wss://' then
  begin
    IsTls := true;
    Port := 443;
    rest := Copy(Url, 7, MaxInt);
  end
  else if LowerCase(Copy(Url, 1, 5)) = 'ws://' then
  begin
    IsTls := false;
    Port := 80;
    rest := Copy(Url, 6, MaxInt);
  end
  else
    raise EWsError.Create('netws: not a ws:// or wss:// URL: ' + Url);
  i := Pos('/', rest);
  if i = 0 then
  begin
    hostPort := rest;
    Path := '/';
  end
  else
  begin
    hostPort := Copy(rest, 1, i - 1);
    Path := Copy(rest, i, MaxInt);
  end;
  i := Pos(':', hostPort);
  if i > 0 then
  begin
    Host := Copy(hostPort, 1, i - 1);
    Port := StrToIntDef(Copy(hostPort, i + 1, MaxInt), -1);
    if (Port <= 0) or (Port > 65535) then
      raise EWsError.Create('netws: a bad port in ' + Url);
  end
  else
    Host := hostPort;
  if Host = '' then
    raise EWsError.Create('netws: no host in ' + Url);
end;

{ a header's value in an answer's head ('' if absent) }
function HeaderOf(const Head, Name: string): string;
var
  rest, line: string;
  e, c: Integer;
begin
  Result := '';
  rest := Head;
  e := Pos(#13#10, rest);
  if e = 0 then
    exit;
  Delete(rest, 1, e + 1);                  { (past the status line) }
  while rest <> '' do
  begin
    e := Pos(#13#10, rest);
    if e = 0 then
    begin
      line := rest;
      rest := '';
    end
    else
    begin
      line := Copy(rest, 1, e - 1);
      Delete(rest, 1, e + 1);
    end;
    c := Pos(':', line);
    if (c > 0) and SameText(Trim(Copy(line, 1, c - 1)), Name) then
    begin
      Delete(line, 1, c);
      exit(Trim(line));
    end;
  end;
end;

function WsConnect(const Url: string; const Protocols: string;
                   TlsConfig: TTlsClientConfig): async TWebSocket;
var
  isTls: Boolean;
  host, path, hostHdr, key, req, head, status: string;
  port, n, e: Integer;
  sock: TSocket;
  tls: TTlsStream;
  g: TGUID;
  raw: string;
  buf: array[0..4095] of AnsiChar;
  ws: TWsAsync;
begin
  ParseUrl(Url, isTls, host, port, path);
  if CreateGUID(g) <> 0 then
    raise EWsError.Create('netws: no random bytes for a key');
  SetLength(raw, 16);
  unsafe
  Move(g, raw[1], 16);
  end;
  key := Base64Encode(raw);
  sock := InvalidSocket;
  tls := nil;
  if isTls then
  begin
    tls := await TlsConnect(host, port, TlsConfig);
    sock := tls.Socket;
  end
  else
    sock := await NetConnect(host, port);
  try
    if (isTls and (port = 443)) or ((not isTls) and (port = 80)) then
      hostHdr := host
    else
      hostHdr := host + ':' + IntToStr(port);
    req := 'GET ' + path + ' HTTP/1.1'#13#10 +
           'Host: ' + hostHdr + #13#10 +
           'Upgrade: websocket'#13#10 +
           'Connection: Upgrade'#13#10 +
           'Sec-WebSocket-Key: ' + key + #13#10 +
           'Sec-WebSocket-Version: 13'#13#10;
    if Protocols <> '' then
      req := req + 'Sec-WebSocket-Protocol: ' + Protocols + #13#10;
    req := req + #13#10;
    if tls <> nil then
      tls.WritePtr(@req[1], Length(req))
    else
      SockSend(sock, @req[1], Length(req));
    head := '';
    e := 0;
    while e = 0 do
    begin
      if tls <> nil then
        n := tls.ReadInto(@buf[0], SizeOf(buf))
      else
        n := SockRecv(sock, @buf[0], SizeOf(buf));
      if n <= 0 then
        raise EWsError.Create('netws: the server closed during the handshake');
      SetLength(head, Length(head) + n);
      Move(buf[0], head[Length(head) - n + 1], n);
      e := Pos(#13#10#13#10, head);
      if (e = 0) and (Length(head) > 65536) then
        raise EWsError.Create('netws: a handshake answer that does not end');
    end;
    status := Copy(head, 1, Pos(#13#10, head) - 1);
    if Copy(status, 10, 3) <> '101' then
      raise EWsError.Create('netws: the server answered ' + status);
    if not HasToken(HeaderOf(Copy(head, 1, e), 'Upgrade'), 'websocket') or
       not HasToken(HeaderOf(Copy(head, 1, e), 'Connection'), 'upgrade') then
      raise EWsError.Create('netws: a 101 that is not an upgrade to websocket');
    if HeaderOf(Copy(head, 1, e), 'Sec-WebSocket-Accept') <> WsAcceptKey(key) then
      raise EWsError.Create('netws: the server''s Sec-WebSocket-Accept is wrong');
  except
    if tls <> nil then
      tls.Free
    else
      NetClose(sock);
    raise;
  end;
  ws := TWsAsync.Create(sock, Copy(head, e + 4, MaxInt), true, tls = nil);
  ws.FTls := tls;
  ws.FOwnsTls := tls <> nil;
  ws.FSubprotocol := HeaderOf(Copy(head, 1, e), 'Sec-WebSocket-Protocol');
  Result := ws;
end;

initialization
  WsLimits.MaxMessageBytes := 16 * 1024 * 1024;
{$ENDIF}
end.
