{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* nethttp2 - HTTP/2 (RFC 9113) and its header compression, HPACK (RFC 7541).
   Needs --mode=objfpc.

   The engine. One THttp2Engine is one end of a connection, without the
   connection: the bytes that came go in, what they mean comes out as events,
   and what is to be sent is taken from it.

     Srv := THttp2Engine.Create(true, Http2DefaultSettings);
     Srv.Receive(Bytes);
     while Srv.NextEvent(E) do
       case E.Kind of
         heHeaders: ...   { a request: E.StreamId, E.Headers }
         heData: ...      { some of its body; when used: Srv.Consumed(...) }
         ...
       end;
     Srv.SendHeaders(Id, [Http2Header(':status', '200')], false);
     Sent := Srv.SendData(Id, Body, 1, true);  { what the peer has room for }
     Send(Srv.TakeOutput);

   It keeps the protocol's rules for both ends: what is not valid never
   becomes an event, and what the program must not send raises EHttp2Error.
   Not here: server push (refused), priorities (read and not used), and
   HTTP/2 by "Upgrade: h2c".

   HPACK. One THpackEncoder and one THpackDecoder per direction of a
   connection: both keep a table of the headers seen before, so blocks are
   encoded and decoded in the order they are sent.

     Block := Enc.Encode(Headers);
     case Dec.Decode(Block, Headers) of
       hrOk: ...
       hrTooLarge: ...  { more than Dec.MaxListSize: refuse the request; the
                          connection can go on }
       hrBad: ...       { Dec.Error; the connection cannot go on }
     end;

   A header is a name (lower case in HTTP/2), a value, and Sensitive: true
   for one that no table may keep, here or in a proxy (RFC 7541, 7.1.3).
   authorization, proxy-authorization and short cookies are treated so
   whatever it says. *)
unit nethttp2;

{$H+}
{$modeswitch advancedrecords}

interface

{$IFNDEF P3_OBJFPC}
uses nethttp2_needs_mode_objfpc;
{$ELSE}

uses sysutils;

const
  { the size of a header table before any SETTINGS says otherwise }
  HpackDefaultTableSize = 4096;

type
  THttp2Header = record
    Name, Value: string;
    Sensitive: Boolean;        { in no table (decoded: it was sent so) }
  end;
  THttp2Headers = array of THttp2Header;

  { bytes put together: a string grown by doubling }
  THttp2Buffer = record
  private
    FData: string;
    FLen: Integer;
  public
    procedure Clear;
    procedure AddByte(B: Integer);
    procedure Add(const S: string);
    { the bytes so far, and the buffer is empty again }
    function Take: string;
    property Count: Integer read FLen;
  end;

  THpackResult = (hrOk, hrTooLarge, hrBad);

  { The dynamic table: the last headers sent, the newest first, as many as
    fit in MaxSize (each counts its bytes and 32 more). }
  THpackTable = class
  private
    FNames, FValues: array of string;   { a ring }
    FNewest: Integer;                   { the newest one's place in it }
    FCount, FSize, FMaxSize: Integer;
    procedure Evict(Limit: Integer);
    function Place(I: Integer): Integer;
  public
    constructor Create(AMaxSize: Integer);
    procedure SetMaxSize(N: Integer);
    procedure Add(const Name, Value: string);
    { the I-th newest, from 1; False past the end }
    function Get(I: Integer; out Name, Value: string): Boolean;
    { the newest entry with this name and value (Exact), or else with this
      name; 0 if none }
    function Find(const Name, Value: string; out Exact: Boolean): Integer;
    property Count: Integer read FCount;
    property Size: Integer read FSize;
    property MaxSize: Integer read FMaxSize;
  end;

  THpackEncoder = class
  private
    FTable: THpackTable;
    FPending: Boolean;                  { a new table size to announce }
    FPendingLow, FPendingSize: Integer; { the smallest since, and the last }
  public
    constructor Create;
    destructor Destroy; override;
    { the peer's SETTINGS_HEADER_TABLE_SIZE (we use HpackDefaultTableSize of
      it at most) }
    procedure SetPeerTableSize(N: Int64);
    function Encode(const Headers: array of THttp2Header): string;
    property Table: THpackTable read FTable;
  end;

  THpackDecoder = class
  private
    FTable: THpackTable;
    FLimit: Integer;                    { the size we allow (our SETTINGS) }
    FMustShrink: Boolean;               { the peer has to say it does }
    FError: string;
    function Bad(const Why: string): THpackResult;
  public
    { the most a list may take decoded (its bytes, and 32 a header) }
    MaxListSize: Integer;
    constructor Create(AMaxListSize: Integer = 65536);
    destructor Destroy; override;
    { our SETTINGS_HEADER_TABLE_SIZE, once the peer has acknowledged it }
    procedure SetTableSize(N: Integer);
    { one whole header block. A list over MaxListSize is not kept, but the
      table is right for the next block. }
    function Decode(const Block: string; out Headers: THttp2Headers): THpackResult;
    property Error: string read FError;
    property Table: THpackTable read FTable;
  end;

function Http2Header(const Name, Value: string; Sensitive: Boolean = false): THttp2Header;

{ The integer at S[P] whose first byte gives it Bits bits (RFC 7541, 5.1);
  P moves past it. False if it does not end in S or has more than four bytes
  after the first (it could pass 2^28, more than anything here may be). }
function HpackReadInt(const S: string; var P: Integer; Bits: Integer;
                      out V: Integer): Boolean;
{ First: the bits of the first byte above the integer's }
procedure HpackWriteInt(var B: THttp2Buffer; First, Bits, V: Integer);
{ S in HPACK's Huffman code; Len bytes at S[From] decoded, False if they are
  not valid }
function HpackHuffmanEncode(const S: string): string;
function HpackHuffmanDecode(const S: string; From, Len: Integer; out R: string): Boolean;

{ ---- the connection engine ---- }

const
  { error codes (RFC 9113, section 7) }
  H2NoError = 0;
  H2ProtocolError = 1;
  H2InternalError = 2;
  H2FlowControlError = 3;
  H2SettingsTimeout = 4;
  H2StreamClosed = 5;
  H2FrameSizeError = 6;
  H2RefusedStream = 7;
  H2Cancel = 8;
  H2CompressionError = 9;
  H2ConnectError = 10;
  H2EnhanceYourCalm = 11;
  H2InadequateSecurity = 12;
  H2Http11Required = 13;

  { what a client sends first (RFC 9113, 3.4) }
  Http2Preface = 'PRI * HTTP/2.0'#13#10#13#10'SM'#13#10#13#10;

type
  EHttp2Error = class(Exception);

  { What this end asks of its peer, and allows it. }
  THttp2Settings = record
    MaxConcurrentStreams: Integer;  { a server's: streams open at once }
    StreamWindow: Integer;          { bytes a stream may send before they are consumed (at least 65535) }
    ConnectionWindow: Integer;      { bytes on their way, on all of them (at least 65535) }
    MaxFrameSize: Integer;          { 16384 to 16777215 }
    MaxHeaderListSize: Integer;     { a header list, decoded: larger is refused (a server answers 431) }
    { in 30 seconds: streams the peer cancels, or that are refused or not
      valid, beyond those that end well; and frames that say nothing (empty
      DATA, PING, SETTINGS, PRIORITY). More ends the connection. }
    MaxResets: Integer;
    MaxIdleFrames: Integer;
  end;

  THttp2EventKind = (
    { a header list: a request, an answer (also an interim one, 1xx), or
      trailers (Trailers) }
    heHeaders,
    { bytes of a body; call Consumed when they have been used }
    heData,
    { the stream is over: the peer cancelled it, refused it (with
      H2RefusedStream it did nothing of it: it may be sent again), or broke
      the protocol on it (ErrorCode; ByPeer false) }
    heReset,
    { there is more room to send on StreamId (0: perhaps on every stream) }
    heWindow,
    { the peer takes no more streams; those over StreamId were reset as
      refused. Data: what it says about it }
    heGoAway,
    { the answer to Ping: Data }
    hePong,
    { the connection is over: this end found an error (ErrorCode, Data).
      Send what Output has, then close }
    heFailed);

  THttp2Event = record
    Kind: THttp2EventKind;
    StreamId: Integer;
    Headers: THttp2Headers;
    Trailers: Boolean;
    EndStream: Boolean;             { nothing more comes on this stream }
    Data: string;
    ErrorCode: Cardinal;
    ByPeer: Boolean;
  end;

  THttp2EngineStream = class
  private
    FId: Integer;
    FNext: THttp2EngineStream;            { in its bucket }
    FSendWindow, FRecvWindow: Int64;
    FUnreturned: Integer;           { consumed, not yet given back }
    FLocalDone, FRemoteDone: Boolean;
    FGotHeaders, FSentHeaders: Boolean; { (the final ones) }
    FLength, FReceived: Int64;      { content-length (-1: none), and so far }
    FNoBody: Boolean;               { (client) the answer to a HEAD }
  end;

  { One end of an HTTP/2 connection, without the connection: bytes that came
    go in (Receive), what they mean comes out (NextEvent), and what is to be
    sent is taken with TakeOutput. Not for several threads at once. }
  THttp2Engine = class
  private
    FServer: Boolean;
    FLocal: THttp2Settings;
    FEnc: THpackEncoder;
    FDec: THpackDecoder;
    FIn: string;
    FPrefaceLeft: Integer;          { (server) of the client's preface }
    FGotSettings: Boolean;
    FOut: THttp2Buffer;
    FReplies: Integer;              { frames that answer the peer's, in FOut }
    FEvents: array of THttp2Event;
    FEventHead, FEventCount: Integer;
    FStreams: array[0..63] of THttp2EngineStream;
    FActive: Integer;
    FNextId: Integer;               { (client) the next stream's }
    FLastPeerId: Integer;           { (server) the last stream the client opened }
    { the last streams that ended, and whether this end reset them }
    FEnded: array[0..255] of Integer;
    FEndedCount: Integer;
    FSendWindow, FRecvWindow: Int64;
    FUnreturned: Integer;
    { the peer's settings }
    FPeerStreams, FPeerWindow, FPeerFrame: Int64;
    { a header block that goes on in CONTINUATION frames }
    FBlockId: Integer;
    FBlock: string;
    FBlockEnd, FBlockSelf: Boolean;
    FBlockFrames: Integer;
    FGoAwaySent, FGoAwayGot, FFailed: Boolean;
    FGoAwayLast: Integer;           { (sent) peer streams above it are ignored }
    FErrorCode: Cardinal;
    FErrorText: string;
    FSpanStart: Int64;
    FResets, FIdleFrames: Integer;
    function Find(Id: Integer): THttp2EngineStream;
    function NewStream(Id: Integer): THttp2EngineStream;
    procedure EndStream(S: THttp2EngineStream; ByUs: Boolean);
    function HowEnded(Id: Integer): Integer;
    function Idle(Id: Integer): Boolean;
    procedure CloseIfDone(S: THttp2EngineStream);
    procedure AddEvent(const E: THttp2Event);
    procedure Frame(Kind, Flags, Id: Integer; const Payload: string);
    procedure Reply(Kind, Flags, Id: Integer; const Payload: string);
    procedure Fail(Code: Cardinal; const Why: string);
    procedure ResetStream(Id: Integer; Code: Cardinal);
    procedure StreamError(Id: Integer; Code: Cardinal);
    function Span30: Boolean;
    procedure CountReset;
    procedure CountIdle;
    procedure OnFrame(Kind, Flags, Id: Integer; const P: string);
    procedure OnData(Flags, Id: Integer; const P: string);
    procedure OnHeaders(Flags, Id: Integer; const P: string);
    procedure OnBlock;
    procedure OnSettings(Flags: Integer; const P: string);
    procedure OnWindowUpdate(Id: Integer; const P: string);
    procedure OnGoAway(const P: string);
    procedure Arrived(N: Integer);
    procedure SendBlock(Id: Integer; const Headers: array of THttp2Header; EndStream: Boolean);
    function GetOutputSize: Integer;
  public
    constructor Create(IsServer: Boolean; const Settings: THttp2Settings);
    destructor Destroy; override;
    { ---- in ---- }
    procedure Receive(const Bytes: string);
    { the next thing that happened; False when there is none (yet) }
    function NextEvent(out E: THttp2Event): Boolean;
    { ---- out ---- }
    function TakeOutput: string;
    property OutputSize: Integer read GetOutputSize;
    { ---- streams ---- }
    { (client) a request: its stream, or 0 when there is no room for one now
      (CanOpen). Headers: :method, :scheme, :authority and :path first }
    function Open(const Headers: array of THttp2Header; EndStream: Boolean): Integer;
    function CanOpen: Boolean;
    { an answer's headers (:status first), or trailers (EndStream, after the
      headers). False if the stream is over. }
    function SendHeaders(Id: Integer; const Headers: array of THttp2Header;
                         EndStream: Boolean): Boolean;
    { sends the bytes of Data from the 1-based From on, as many as the peer
      has room for: how many, or -1 if the stream is over. EndStream goes
      with the last of them. When fewer were taken, heWindow says there may
      be room again. Max: no more than these, now. }
    function SendData(Id: Integer; const Data: string; From: Integer;
                      EndStream: Boolean; Max: Integer = MaxInt): Integer;
    { cancels it }
    procedure Reset(Id: Integer; Code: Cardinal);
    { N bytes of heData events of this stream have been used: the peer may
      send as many more on it. (What the program has not used yet is at most
      StreamWindow for each stream.) }
    procedure Consumed(Id, N: Integer);
    { ---- the connection ---- }
    { takes no new streams of the peer's; those that came go on }
    procedure GoAway(Code: Cardinal; const Why: string = '');
    { Data: 8 bytes }
    procedure Ping(const Data: string);
    function IsOpen(Id: Integer): Boolean;
    { the bytes that could be sent on it now }
    function Room(Id: Integer): Int64;
    property Active: Integer read FActive;
    property Failed: Boolean read FFailed;
    property ErrorCode: Cardinal read FErrorCode;
    property ErrorText: string read FErrorText;
    property GoAwaySent: Boolean read FGoAwaySent;
    property GoAwayReceived: Boolean read FGoAwayGot;
    { the most streams the peer allows at once }
    property PeerMaxStreams: Int64 read FPeerStreams;
  end;

function Http2DefaultSettings: THttp2Settings;
function Http2ErrorName(Code: Cardinal): string;
{ the value of a header ('' if absent) }
function Http2Value(const Headers: THttp2Headers; const Name: string): string;
{ '' if Headers are a valid request (or answer, or trailers; RFC 9113, 8.2
  and 8.3), or what is wrong with them }
type
  THttp2Message = (hmRequest, hmResponse, hmTrailers);
function Http2CheckHeaders(const Headers: array of THttp2Header; Kind: THttp2Message): string;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

function Http2Header(const Name, Value: string; Sensitive: Boolean): THttp2Header;
begin
  Result.Name := Name;
  Result.Value := Value;
  Result.Sensitive := Sensitive;
end;

{ ---- THttp2Buffer ---- }

procedure THttp2Buffer.Clear;
begin
  FData := '';
  FLen := 0;
end;

{ Room for N more bytes. Past 2 GB: EIntOverflow (nothing may wrap here). }
procedure GrowTo(var Data: string; Len, N: Integer);
  requires (Len >= 0) and (N >= 0);
  ensures Length(Data) - Len >= N;
  modifies nothing;
var
  need, cap: Integer;
begin
  {$push}{$Q+}
  need := Len + N;
  {$pop}
  cap := Length(Data);
  if need <= cap then
    exit;
  if cap <= MaxInt div 2 then
    cap := cap * 2
  else
    cap := MaxInt;
  if cap < 64 then
    cap := 64;
  if cap < need then
    cap := need;
  SetLength(Data, cap);
end;

procedure THttp2Buffer.AddByte(B: Integer);
begin
  if FLen >= Length(FData) then
    GrowTo(FData, FLen, 1);
  FLen := FLen + 1;
  FData[FLen] := Chr(B and 255);
end;

procedure THttp2Buffer.Add(const S: string);
var
  n: Integer;
begin
  n := Length(S);
  if n = 0 then
    exit;
  GrowTo(FData, FLen, n);
  Move(S[1], FData[FLen + 1], n);
  FLen := FLen + n;
end;

function THttp2Buffer.Take: string;
begin
  SetLength(FData, FLen);
  Result := FData;
  FData := '';
  FLen := 0;
end;

{ ---- the static table (RFC 7541, appendix A) ---- }

const
  StaticCount = 61;

type
  TStaticEntry = record
    Name, Value: string;
  end;

const
  StaticTable: array[1..StaticCount] of TStaticEntry = (
    (Name: ':authority'; Value: ''),
    (Name: ':method'; Value: 'GET'),
    (Name: ':method'; Value: 'POST'),
    (Name: ':path'; Value: '/'),
    (Name: ':path'; Value: '/index.html'),
    (Name: ':scheme'; Value: 'http'),
    (Name: ':scheme'; Value: 'https'),
    (Name: ':status'; Value: '200'),
    (Name: ':status'; Value: '204'),
    (Name: ':status'; Value: '206'),
    (Name: ':status'; Value: '304'),
    (Name: ':status'; Value: '400'),
    (Name: ':status'; Value: '404'),
    (Name: ':status'; Value: '500'),
    (Name: 'accept-charset'; Value: ''),
    (Name: 'accept-encoding'; Value: 'gzip, deflate'),
    (Name: 'accept-language'; Value: ''),
    (Name: 'accept-ranges'; Value: ''),
    (Name: 'accept'; Value: ''),
    (Name: 'access-control-allow-origin'; Value: ''),
    (Name: 'age'; Value: ''),
    (Name: 'allow'; Value: ''),
    (Name: 'authorization'; Value: ''),
    (Name: 'cache-control'; Value: ''),
    (Name: 'content-disposition'; Value: ''),
    (Name: 'content-encoding'; Value: ''),
    (Name: 'content-language'; Value: ''),
    (Name: 'content-length'; Value: ''),
    (Name: 'content-location'; Value: ''),
    (Name: 'content-range'; Value: ''),
    (Name: 'content-type'; Value: ''),
    (Name: 'cookie'; Value: ''),
    (Name: 'date'; Value: ''),
    (Name: 'etag'; Value: ''),
    (Name: 'expect'; Value: ''),
    (Name: 'expires'; Value: ''),
    (Name: 'from'; Value: ''),
    (Name: 'host'; Value: ''),
    (Name: 'if-match'; Value: ''),
    (Name: 'if-modified-since'; Value: ''),
    (Name: 'if-none-match'; Value: ''),
    (Name: 'if-range'; Value: ''),
    (Name: 'if-unmodified-since'; Value: ''),
    (Name: 'last-modified'; Value: ''),
    (Name: 'link'; Value: ''),
    (Name: 'location'; Value: ''),
    (Name: 'max-forwards'; Value: ''),
    (Name: 'proxy-authenticate'; Value: ''),
    (Name: 'proxy-authorization'; Value: ''),
    (Name: 'range'; Value: ''),
    (Name: 'referer'; Value: ''),
    (Name: 'refresh'; Value: ''),
    (Name: 'retry-after'; Value: ''),
    (Name: 'server'; Value: ''),
    (Name: 'set-cookie'; Value: ''),
    (Name: 'strict-transport-security'; Value: ''),
    (Name: 'transfer-encoding'; Value: ''),
    (Name: 'user-agent'; Value: ''),
    (Name: 'vary'; Value: ''),
    (Name: 'via'; Value: ''),
    (Name: 'www-authenticate'; Value: '')
  );

{ the first static entry with this name and value (Exact), or this name }
function FindStatic(const Name, Value: string; out Exact: Boolean): Integer;
var
  i: Integer;
begin
  Result := 0;
  Exact := false;
  for i := 1 to StaticCount do
    if StaticTable[i].Name = Name then
    begin
      if StaticTable[i].Value = Value then
      begin
        Exact := true;
        exit(i);
      end;
      if Result = 0 then
        Result := i;
    end
    else if Result <> 0 then
      exit;                    { (entries of one name are together) }
end;

{ ---- the dynamic table ---- }

const
  EntryOverhead = 32;

constructor THpackTable.Create(AMaxSize: Integer);
begin
  inherited Create;
  FMaxSize := AMaxSize;
end;

function THpackTable.Place(I: Integer): Integer;
begin
  Result := FNewest - (I - 1);
  if Result < 0 then
    Result := Result + Length(FNames);
end;

{ drops the oldest entries until they take Limit at most }
procedure THpackTable.Evict(Limit: Integer);
var
  k: Integer;
begin
  while (FSize > Limit) and (FCount > 0) do
  begin
    k := Place(FCount);
    FSize := FSize - Length(FNames[k]) - Length(FValues[k]) - EntryOverhead;
    FNames[k] := '';
    FValues[k] := '';
    FCount := FCount - 1;
  end;
end;

procedure THpackTable.SetMaxSize(N: Integer);
begin
  FMaxSize := N;
  Evict(N);
end;

procedure THpackTable.Add(const Name, Value: string);
var
  need: Int64;
  names, values: array of string;
  i, k, cap: Integer;
begin
  need := Int64(Length(Name)) + Length(Value) + EntryOverhead;
  if need > FMaxSize then
  begin
    Evict(0);                  { (RFC 7541, 4.4: not an error) }
    exit;
  end;
  Evict(FMaxSize - Integer(need));
  if FCount = Length(FNames) then
  begin
    cap := FCount * 2;
    if cap = 0 then
      cap := 8;
    SetLength(names, cap);
    SetLength(values, cap);
    for i := 1 to FCount do    { the oldest at 0 }
    begin
      k := Place(FCount + 1 - i);
      names[i - 1] := FNames[k];
      values[i - 1] := FValues[k];
    end;
    FNames := names;
    FValues := values;
    FNewest := FCount - 1;
  end;
  FNewest := FNewest + 1;
  if FNewest >= Length(FNames) then
    FNewest := 0;
  FNames[FNewest] := Name;
  FValues[FNewest] := Value;
  FCount := FCount + 1;
  FSize := FSize + Integer(need);
end;

function THpackTable.Get(I: Integer; out Name, Value: string): Boolean;
var
  k: Integer;
begin
  if (I < 1) or (I > FCount) then
    exit(false);
  k := Place(I);
  Name := FNames[k];
  Value := FValues[k];
  Result := true;
end;

function THpackTable.Find(const Name, Value: string; out Exact: Boolean): Integer;
var
  i, k: Integer;
begin
  Result := 0;
  Exact := false;
  for i := 1 to FCount do
  begin
    k := Place(i);
    if FNames[k] = Name then
    begin
      if FValues[k] = Value then
      begin
        Exact := true;
        exit(i);
      end;
      if Result = 0 then
        Result := i;
    end;
  end;
end;

{ ---- integers ---- }

function HpackReadInt(const S: string; var P: Integer; Bits: Integer;
                      out V: Integer): Boolean;
  requires (P >= 1) and (Bits >= 1) and (Bits <= 8) and (Length(S) < MaxInt);
  ensures (V >= 0) and (P >= old(P));
  ensures Result implies ((P > old(P)) and (P <= Length(S) + 1));
  modifies nothing;
var
  top, b, k, scale: Integer;
begin
  Result := false;
  V := 0;
  if P > Length(S) then
    exit;
  case Bits of
    1: top := 1;
    2: top := 3;
    3: top := 7;
    4: top := 15;
    5: top := 31;
    6: top := 63;
    7: top := 127;
  else
    top := 255;
  end;
  V := Ord(S[P]) mod (top + 1);
  P := P + 1;
  if V < top then
    exit(true);
  scale := 1;
  for k := 1 to 4 do
  begin
    invariant (P >= 2) and (P > old(P)) and (P <= Length(S) + 1);
    invariant ((k = 1) implies ((scale = 1) and (V >= 0) and (V <= 255))) and
      ((k = 2) implies ((scale = 128) and (V >= 0) and (V <= 255 + 127))) and
      ((k = 3) implies ((scale = 16384) and (V >= 0) and (V <= 255 + 16383))) and
      ((k = 4) implies ((scale = 2097152) and (V >= 0) and (V <= 255 + 2097151)));
    if P > Length(S) then
      exit;
    b := Ord(S[P]);
    P := P + 1;
    V := V + (b mod 128) * scale;
    if b < 128 then
      exit(true);
    if k < 4 then
      scale := scale * 128;
  end;
end;

procedure HpackWriteInt(var B: THttp2Buffer; First, Bits, V: Integer);
var
  top: Integer;
begin
  top := (1 shl Bits) - 1;
  if V < top then
  begin
    B.AddByte(First or V);
    exit;
  end;
  B.AddByte(First or top);
  V := V - top;
  while V >= 128 do
  begin
    B.AddByte((V and 127) or 128);
    V := V shr 7;
  end;
  B.AddByte(V);
end;

{ ---- Huffman (RFC 7541, appendix B) ----

  The code is canonical: codes of one length follow each other in the order
  of their symbols, and a longer one starts where the shorter ones end. So
  the lengths say it all; the other tables were made from them. }

const
  Eos = 256;
  MaxCode = 30;
  HuffLen: array[0..Eos] of Byte = (
    13, 23, 28, 28, 28, 28, 28, 28, 28, 24, 30, 28, 28, 30, 28, 28,
    28, 28, 28, 28, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 28,
     6, 10, 10, 12, 13,  6,  8, 11, 10, 10,  8, 11,  8,  6,  6,  6,
     5,  5,  5,  6,  6,  6,  6,  6,  6,  6,  7,  8, 15,  6, 12, 10,
    13,  6,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,
     7,  7,  7,  7,  7,  7,  7,  7,  8,  7,  8, 13, 19, 13, 14,  6,
    15,  5,  6,  5,  6,  5,  6,  6,  6,  5,  7,  7,  6,  6,  6,  5,
     6,  7,  6,  5,  5,  6,  7,  7,  7,  7,  7, 15, 11, 14, 13, 28,
    20, 22, 20, 20, 22, 22, 22, 23, 22, 23, 23, 23, 23, 23, 24, 23,
    24, 24, 22, 23, 24, 23, 23, 23, 23, 21, 22, 23, 22, 23, 23, 24,
    22, 21, 20, 22, 22, 23, 23, 21, 23, 22, 22, 24, 21, 22, 23, 23,
    21, 21, 22, 21, 23, 22, 23, 23, 20, 22, 22, 22, 23, 22, 22, 23,
    26, 26, 20, 19, 22, 23, 22, 25, 26, 26, 26, 27, 27, 26, 24, 25,
    19, 21, 26, 27, 27, 26, 27, 24, 21, 21, 26, 26, 28, 27, 27, 27,
    20, 24, 20, 21, 22, 21, 21, 23, 22, 22, 25, 25, 24, 24, 26, 23,
    26, 27, 26, 26, 27, 27, 27, 27, 27, 28, 27, 27, 27, 27, 27, 26,
    30
  );
  { the codes, which follow from the lengths: }
  HuffCode: array[0..Eos] of Cardinal = (
        $1ff8,   $7fffd8,  $fffffe2,  $fffffe3,  $fffffe4,  $fffffe5,  $fffffe6,  $fffffe7,
     $fffffe8,   $ffffea, $3ffffffc,  $fffffe9,  $fffffea, $3ffffffd,  $fffffeb,  $fffffec,
     $fffffed,  $fffffee,  $fffffef,  $ffffff0,  $ffffff1,  $ffffff2, $3ffffffe,  $ffffff3,
     $ffffff4,  $ffffff5,  $ffffff6,  $ffffff7,  $ffffff8,  $ffffff9,  $ffffffa,  $ffffffb,
          $14,      $3f8,      $3f9,      $ffa,     $1ff9,       $15,       $f8,      $7fa,
         $3fa,      $3fb,       $f9,      $7fb,       $fa,       $16,       $17,       $18,
           $0,        $1,        $2,       $19,       $1a,       $1b,       $1c,       $1d,
          $1e,       $1f,       $5c,       $fb,     $7ffc,       $20,      $ffb,      $3fc,
        $1ffa,       $21,       $5d,       $5e,       $5f,       $60,       $61,       $62,
          $63,       $64,       $65,       $66,       $67,       $68,       $69,       $6a,
          $6b,       $6c,       $6d,       $6e,       $6f,       $70,       $71,       $72,
          $fc,       $73,       $fd,     $1ffb,    $7fff0,     $1ffc,     $3ffc,       $22,
        $7ffd,        $3,       $23,        $4,       $24,        $5,       $25,       $26,
          $27,        $6,       $74,       $75,       $28,       $29,       $2a,        $7,
          $2b,       $76,       $2c,        $8,        $9,       $2d,       $77,       $78,
          $79,       $7a,       $7b,     $7ffe,      $7fc,     $3ffd,     $1ffd,  $ffffffc,
       $fffe6,   $3fffd2,    $fffe7,    $fffe8,   $3fffd3,   $3fffd4,   $3fffd5,   $7fffd9,
      $3fffd6,   $7fffda,   $7fffdb,   $7fffdc,   $7fffdd,   $7fffde,   $ffffeb,   $7fffdf,
      $ffffec,   $ffffed,   $3fffd7,   $7fffe0,   $ffffee,   $7fffe1,   $7fffe2,   $7fffe3,
      $7fffe4,   $1fffdc,   $3fffd8,   $7fffe5,   $3fffd9,   $7fffe6,   $7fffe7,   $ffffef,
      $3fffda,   $1fffdd,    $fffe9,   $3fffdb,   $3fffdc,   $7fffe8,   $7fffe9,   $1fffde,
      $7fffea,   $3fffdd,   $3fffde,   $fffff0,   $1fffdf,   $3fffdf,   $7fffeb,   $7fffec,
      $1fffe0,   $1fffe1,   $3fffe0,   $1fffe2,   $7fffed,   $3fffe1,   $7fffee,   $7fffef,
       $fffea,   $3fffe2,   $3fffe3,   $3fffe4,   $7ffff0,   $3fffe5,   $3fffe6,   $7ffff1,
     $3ffffe0,  $3ffffe1,    $fffeb,    $7fff1,   $3fffe7,   $7ffff2,   $3fffe8,  $1ffffec,
     $3ffffe2,  $3ffffe3,  $3ffffe4,  $7ffffde,  $7ffffdf,  $3ffffe5,   $fffff1,  $1ffffed,
       $7fff2,   $1fffe3,  $3ffffe6,  $7ffffe0,  $7ffffe1,  $3ffffe7,  $7ffffe2,   $fffff2,
      $1fffe4,   $1fffe5,  $3ffffe8,  $3ffffe9,  $ffffffd,  $7ffffe3,  $7ffffe4,  $7ffffe5,
       $fffec,   $fffff3,    $fffed,   $1fffe6,   $3fffe9,   $1fffe7,   $1fffe8,   $7ffff3,
      $3fffea,   $3fffeb,  $1ffffee,  $1ffffef,   $fffff4,   $fffff5,  $3ffffea,   $7ffff4,
     $3ffffeb,  $7ffffe6,  $3ffffec,  $3ffffed,  $7ffffe7,  $7ffffe8,  $7ffffe9,  $7ffffea,
     $7ffffeb,  $ffffffe,  $7ffffec,  $7ffffed,  $7ffffee,  $7ffffef,  $7fffff0,  $3ffffee,
    $3fffffff
  );
  { by length: its first code; how many codes; the place of the first one's
    symbol in HuffSym }
  FirstCode: array[1..MaxCode] of Cardinal = (
           $0,        $0,        $0,        $0,        $0,       $14,       $5c,       $f8,
         $1fc,      $3f8,      $7fa,      $ffa,     $1ff8,     $3ffc,     $7ffc,     $fffe,
       $1fffc,    $3fff8,    $7fff0,    $fffe6,   $1fffdc,   $3fffd2,   $7fffd8,   $ffffea,
     $1ffffec,  $3ffffe0,  $7ffffde,  $fffffe2, $1ffffffe, $3ffffffc
  );
  CodeCount: array[1..MaxCode] of Integer = (
     0,  0,  0,  0, 10, 26, 32,  6,  0,  5,  3,  2,  6,  2,  3,  0,  0,  0,  3,  8, 13, 26,
    29, 12,  4, 15, 19, 29,  0,  4
  );
  SymStart: array[1..MaxCode] of Integer = (
      0,   0,   0,   0,   0,  10,  36,  68,  74,  74,  79,  82,  84,  90,  92,  95,  95,
     95,  95,  98, 106, 119, 145, 174, 186, 190, 205, 224, 253, 253
  );
  HuffSym: array[0..Eos] of Word = (
     48,  49,  50,  97,  99, 101, 105, 111, 115, 116,  32,  37,  45,  46,  47,  51,  52,
     53,  54,  55,  56,  57,  61,  65,  95,  98, 100, 102, 103, 104, 108, 109, 110, 112,
    114, 117,  58,  66,  67,  68,  69,  70,  71,  72,  73,  74,  75,  76,  77,  78,  79,
     80,  81,  82,  83,  84,  85,  86,  87,  89, 106, 107, 113, 118, 119, 120, 121, 122,
     38,  42,  44,  59,  88,  90,  33,  34,  40,  41,  63,  39,  43, 124,  35,  62,   0,
     36,  64,  91,  93, 126,  94, 125,  60,  96, 123,  92, 195, 208, 128, 130, 131, 162,
    184, 194, 224, 226, 153, 161, 167, 172, 176, 177, 179, 209, 216, 217, 227, 229, 230,
    129, 132, 133, 134, 136, 146, 154, 156, 160, 163, 164, 169, 170, 173, 178, 181, 185,
    186, 187, 189, 190, 196, 198, 228, 232, 233,   1, 135, 137, 138, 139, 140, 141, 143,
    147, 149, 150, 151, 152, 155, 157, 158, 165, 166, 168, 174, 175, 180, 182, 183, 188,
    191, 197, 231, 239,   9, 142, 144, 145, 148, 159, 171, 206, 215, 225, 236, 237, 199,
    207, 234, 235, 192, 193, 200, 201, 202, 205, 210, 213, 218, 219, 238, 240, 242, 243,
    255, 203, 204, 211, 212, 214, 221, 222, 223, 241, 244, 245, 246, 247, 248, 250, 251,
    252, 253, 254,   2,   3,   4,   5,   6,   7,   8,  11,  12,  14,  15,  16,  17,  18,
     19,  20,  21,  23,  24,  25,  26,  27,  28,  29,  30,  31, 127, 220, 249,  10,  13,
     22, 256
  );
  { the code that starts these 8 bits, if it has 8 or fewer: its length *
    256 + its symbol; 0 for a longer one }
  Quick: array[0..255] of Word = (
    1328, 1328, 1328, 1328, 1328, 1328, 1328, 1328, 1329, 1329, 1329, 1329, 1329, 1329,
    1329, 1329, 1330, 1330, 1330, 1330, 1330, 1330, 1330, 1330, 1377, 1377, 1377, 1377,
    1377, 1377, 1377, 1377, 1379, 1379, 1379, 1379, 1379, 1379, 1379, 1379, 1381, 1381,
    1381, 1381, 1381, 1381, 1381, 1381, 1385, 1385, 1385, 1385, 1385, 1385, 1385, 1385,
    1391, 1391, 1391, 1391, 1391, 1391, 1391, 1391, 1395, 1395, 1395, 1395, 1395, 1395,
    1395, 1395, 1396, 1396, 1396, 1396, 1396, 1396, 1396, 1396, 1568, 1568, 1568, 1568,
    1573, 1573, 1573, 1573, 1581, 1581, 1581, 1581, 1582, 1582, 1582, 1582, 1583, 1583,
    1583, 1583, 1587, 1587, 1587, 1587, 1588, 1588, 1588, 1588, 1589, 1589, 1589, 1589,
    1590, 1590, 1590, 1590, 1591, 1591, 1591, 1591, 1592, 1592, 1592, 1592, 1593, 1593,
    1593, 1593, 1597, 1597, 1597, 1597, 1601, 1601, 1601, 1601, 1631, 1631, 1631, 1631,
    1634, 1634, 1634, 1634, 1636, 1636, 1636, 1636, 1638, 1638, 1638, 1638, 1639, 1639,
    1639, 1639, 1640, 1640, 1640, 1640, 1644, 1644, 1644, 1644, 1645, 1645, 1645, 1645,
    1646, 1646, 1646, 1646, 1648, 1648, 1648, 1648, 1650, 1650, 1650, 1650, 1653, 1653,
    1653, 1653, 1850, 1850, 1858, 1858, 1859, 1859, 1860, 1860, 1861, 1861, 1862, 1862,
    1863, 1863, 1864, 1864, 1865, 1865, 1866, 1866, 1867, 1867, 1868, 1868, 1869, 1869,
    1870, 1870, 1871, 1871, 1872, 1872, 1873, 1873, 1874, 1874, 1875, 1875, 1876, 1876,
    1877, 1877, 1878, 1878, 1879, 1879, 1881, 1881, 1898, 1898, 1899, 1899, 1905, 1905,
    1910, 1910, 1911, 1911, 1912, 1912, 1913, 1913, 1914, 1914, 2086, 2090, 2092, 2107,
    2136, 2138,    0,    0
  );

{ how many bytes S takes in the code }
function HuffmanSize(const S: string): Int64;
  ensures Result >= 0;
  modifies nothing;
var
  i: Integer;
begin
  Result := 7;
  for i := 1 to Length(S) do
  begin
    invariant (Result >= 7) and (Result <= 7 + (Int64(i) - 1) * 255);
    Result := Result + HuffLen[Ord(S[i])];
  end;
  Result := Result div 8;
end;

procedure HuffmanAdd(var B: THttp2Buffer; const S: string);
var
  i, have, c: Integer;
  acc: QWord;
begin
  acc := 0;                    { its low `have` bits are to be written }
  have := 0;
  for i := 1 to Length(S) do
  begin
    c := Ord(S[i]);
    acc := (acc shl HuffLen[c]) or HuffCode[c];
    have := have + HuffLen[c];
    while have >= 8 do
    begin
      have := have - 8;
      B.AddByte(Integer((acc shr have) and 255));
    end;
    acc := acc and ((QWord(1) shl have) - 1);
  end;
  if have > 0 then             { padded with ones, the start of EOS }
    B.AddByte(Integer(((acc shl (8 - have)) or ((QWord(1) shl (8 - have)) - 1)) and 255));
end;

function HpackHuffmanEncode(const S: string): string;
var
  b: THttp2Buffer;
begin
  b.Clear;
  HuffmanAdd(b, S);
  Result := b.Take;
end;

function HpackHuffmanDecode(const S: string; From, Len: Integer; out R: string): Boolean;
  modifies nothing;
var
  p, stop, have, n, q, bits, at: Integer;
  acc: QWord;                  { its low `have` bits are not decoded yet }
  window: Cardinal;            { the next 32 bits, ones past the end }
begin
  Result := false;
  R := '';
  if (Len < 0) or (From < 1) or (From - 1 > Length(S) - Len) then
    exit;
  if Len = 0 then
    exit(true);
  { (no code has fewer than 5 bits) }
  if Len > MaxInt div 8 then
    exit;
  SetLength(R, Len * 8 div 5);
  n := 0;
  p := From;
  stop := From + Len;
  acc := 0;
  have := 0;
  while true do
  begin
    while (have < 32) and (p < stop) do
    begin
      acc := (acc shl 8) or Ord(S[p]);
      have := have + 8;
      p := p + 1;
    end;
    if have = 0 then
      break;
    if have >= 32 then
      window := Cardinal((acc shr (have - 32)) and $FFFFFFFF)
    else
      window := Cardinal(((acc shl (32 - have)) or ((QWord(1) shl (32 - have)) - 1)) and $FFFFFFFF);
    q := Quick[window shr 24];
    if q <> 0 then
    begin
      bits := q shr 8;
      at := q and 255;
    end
    else
    begin
      bits := 9;
      while (bits < MaxCode) and
            (Int64(window shr (32 - bits)) - FirstCode[bits] >= CodeCount[bits]) do
        bits := bits + 1;
      { (the code is complete: at MaxCode, what is left is one of its codes) }
      at := HuffSym[SymStart[bits] + Integer(Int64(window shr (32 - bits)) - FirstCode[bits])];
    end;
    if bits > have then
    begin
      { the end: at most 7 bits of padding, all ones }
      if (have > 7) or (acc <> (QWord(1) shl have) - 1) then
      begin
        R := '';
        exit;
      end;
      break;
    end;
    if at = Eos then
    begin
      R := '';
      exit;
    end;
    n := n + 1;
    R[n] := Chr(at);
    have := have - bits;
    acc := acc and ((QWord(1) shl have) - 1);
  end;
  SetLength(R, n);
  Result := true;
end;

{ ---- the encoder ---- }

constructor THpackEncoder.Create;
begin
  inherited Create;
  FTable := THpackTable.Create(HpackDefaultTableSize);
  FPendingSize := HpackDefaultTableSize;
end;

destructor THpackEncoder.Destroy;
begin
  FTable.Free;
  inherited Destroy;
end;

procedure THpackEncoder.SetPeerTableSize(N: Int64);
var
  size: Integer;
begin
  if N > HpackDefaultTableSize then
    size := HpackDefaultTableSize
  else if N < 0 then
    size := 0
  else
    size := Integer(N);
  if size = FPendingSize then
    exit;
  { the smallest size since the last block is announced too: the peer has
    thrown entries away at it (RFC 7541, 4.2) }
  if not FPending or (size < FPendingLow) then
    FPendingLow := size;
  FPending := true;
  FPendingSize := size;
end;

procedure AddString(var B: THttp2Buffer; const S: string);
var
  n: Int64;
begin
  n := HuffmanSize(S);
  if n < Length(S) then
  begin
    HpackWriteInt(B, $80, 7, Integer(n));
    HuffmanAdd(B, S);
  end
  else
  begin
    HpackWriteInt(B, 0, 7, Length(S));
    B.Add(S);
  end;
end;

{ a header that must not be guessed from the size of later blocks: a short
  cookie can be }
function IsSecret(const H: THttp2Header): Boolean;
begin
  Result := H.Sensitive or (H.Name = 'authorization') or
            (H.Name = 'proxy-authorization') or
            ((H.Name = 'cookie') and (Length(H.Value) < 20));
end;

{ a value that is seldom the same twice: it would push others out }
function Changes(const Name: string): Boolean;
begin
  case Name of
    'content-length', 'content-range', 'etag', 'if-modified-since',
    'if-none-match', 'last-modified', 'location', 'set-cookie', 'age',
    'grpc-timeout': Result := true;
  else
    Result := false;
  end;
end;

function THpackEncoder.Encode(const Headers: array of THttp2Header): string;
var
  b: THttp2Buffer;
  i, at, dyn: Integer;
  exact, dynExact: Boolean;
begin
  b.Clear;
  if FPending then
  begin
    if FPendingLow < FPendingSize then
      HpackWriteInt(b, $20, 5, FPendingLow);
    HpackWriteInt(b, $20, 5, FPendingSize);
    FTable.SetMaxSize(FPendingLow);
    FTable.SetMaxSize(FPendingSize);
    FPending := false;
  end;
  for i := 0 to High(Headers) do
  begin
    at := FindStatic(Headers[i].Name, Headers[i].Value, exact);
    if not exact then
    begin
      dyn := FTable.Find(Headers[i].Name, Headers[i].Value, dynExact);
      if dynExact or ((at = 0) and (dyn > 0)) then
      begin
        at := StaticCount + dyn;
        exact := dynExact;
      end;
    end;
    if IsSecret(Headers[i]) then
      HpackWriteInt(b, $10, 4, at)
    else if exact then
    begin
      HpackWriteInt(b, $80, 7, at);
      continue;
    end
    else if Changes(Headers[i].Name) or
            (Int64(Length(Headers[i].Name)) + Length(Headers[i].Value) + EntryOverhead >
             FTable.MaxSize div 2) then
      HpackWriteInt(b, 0, 4, at)
    else
    begin
      HpackWriteInt(b, $40, 6, at);
      FTable.Add(Headers[i].Name, Headers[i].Value);
    end;
    if at = 0 then
      AddString(b, Headers[i].Name);
    AddString(b, Headers[i].Value);
  end;
  Result := b.Take;
end;

{ ---- the decoder ---- }

constructor THpackDecoder.Create(AMaxListSize: Integer);
begin
  inherited Create;
  FLimit := HpackDefaultTableSize;
  FTable := THpackTable.Create(FLimit);
  MaxListSize := AMaxListSize;
end;

destructor THpackDecoder.Destroy;
begin
  FTable.Free;
  inherited Destroy;
end;

procedure THpackDecoder.SetTableSize(N: Integer);
begin
  if N < 0 then
    N := 0;
  FLimit := N;
  FMustShrink := FTable.MaxSize > N;
end;

function THpackDecoder.Bad(const Why: string): THpackResult;
begin
  FError := Why;
  Result := hrBad;
end;

{ a string literal at S[P]; P moves past it }
function ReadString(const S: string; var P: Integer; out R: string): Boolean;
  requires (P >= 1) and (Length(S) < MaxInt);
  ensures P >= old(P);
  ensures Result implies ((P > old(P)) and (P <= Length(S) + 1));
  modifies nothing;
var
  huffman: Boolean;
  n, next: Integer;
begin
  Result := false;
  R := '';
  if P > Length(S) then
    exit;
  huffman := Ord(S[P]) >= $80;
  if not HpackReadInt(S, P, 7, n) then
    exit;
  if n > Length(S) - P + 1 then
    exit;
  next := P + n;
  if huffman then
  begin
    if not HpackHuffmanDecode(S, P, n, R) then
      exit;
  end
  else
    R := Copy(S, P, n);
  P := next;
  Result := true;
end;

function THpackDecoder.Decode(const Block: string; out Headers: THttp2Headers): THpackResult;
var
  p, b, idx, n: Integer;
  total: Int64;
  name, value: string;
  started, keep, never: Boolean;
begin
  Headers := nil;
  FError := '';
  p := 1;
  n := 0;
  total := 0;
  started := false;
  while p <= Length(Block) do
  begin
    b := Ord(Block[p]);
    if (b and $E0) = $20 then
    begin
      { a new size for the table: only before the first header }
      if started then
        exit(Bad('a table size update after a header'));
      if not HpackReadInt(Block, p, 5, idx) then
        exit(Bad('an integer that does not end'));
      if idx > FLimit then
        exit(Bad('a table size over the limit'));
      FTable.SetMaxSize(idx);
      FMustShrink := false;
      continue;
    end;
    if FMustShrink then
      exit(Bad('no table size update after a smaller limit'));
    started := true;
    keep := false;
    never := false;
    if b >= $80 then
    begin
      if not HpackReadInt(Block, p, 7, idx) then
        exit(Bad('an integer that does not end'));
      if idx = 0 then
        exit(Bad('index 0'));
    end
    else if b >= $40 then
    begin
      keep := true;
      if not HpackReadInt(Block, p, 6, idx) then
        exit(Bad('an integer that does not end'));
    end
    else
    begin
      never := (b and $10) <> 0;
      if not HpackReadInt(Block, p, 4, idx) then
        exit(Bad('an integer that does not end'));
    end;
    if idx = 0 then
    begin
      if not ReadString(Block, p, name) then
        exit(Bad('a name that is not a valid string'));
    end
    else if idx <= StaticCount then
    begin
      name := StaticTable[idx].Name;
      value := StaticTable[idx].Value;
    end
    else if not FTable.Get(idx - StaticCount, name, value) then
      exit(Bad('an index past the end of the table'));
    if b < $80 then
    begin
      if not ReadString(Block, p, value) then
        exit(Bad('a value that is not a valid string'));
      if keep then
        FTable.Add(name, value);
    end;
    { (a byte can name a header of 4 KB: past the limit nothing is kept) }
    total := total + Length(name) + Length(value) + EntryOverhead;
    if total <= MaxListSize then
    begin
      if n = Length(Headers) then
        SetLength(Headers, n * 2 + 8);
      Headers[n].Name := name;
      Headers[n].Value := value;
      Headers[n].Sensitive := never;
      n := n + 1;
    end;
  end;
  if total > MaxListSize then
  begin
    Headers := nil;
    FError := 'a header list over the limit';
    exit(hrTooLarge);
  end;
  SetLength(Headers, n);
  Result := hrOk;
end;

{ ---- the connection engine ---- }

const
  { frame types }
  FrData = 0;
  FrHeaders = 1;
  FrPriority = 2;
  FrRstStream = 3;
  FrSettings = 4;
  FrPushPromise = 5;
  FrPing = 6;
  FrGoAway = 7;
  FrWindowUpdate = 8;
  FrContinuation = 9;
  { flags }
  FlEndStream = 1;
  FlAck = 1;
  FlEndHeaders = 4;
  FlPadded = 8;
  FlPriority = $20;
  { settings }
  StHeaderTableSize = 1;
  StEnablePush = 2;
  StMaxStreams = 3;
  StWindow = 4;
  StMaxFrame = 5;
  StMaxHeaderList = 6;

  FrameHead = 9;
  MaxWindow = $7FFFFFFF;
  DefaultWindow = 65535;
  { answers to the peer's frames that may wait to be sent: a peer that asks
    and does not read is sent away }
  MaxReplies = 1000;
  { CONTINUATION frames in one header block }
  MaxBlockFrames = 128;
  SpanMs = 30000;

function Http2DefaultSettings: THttp2Settings;
begin
  Result.MaxConcurrentStreams := 128;
  Result.StreamWindow := 256 * 1024;
  Result.ConnectionWindow := 1024 * 1024;
  Result.MaxFrameSize := 16384;
  Result.MaxHeaderListSize := 65536;
  Result.MaxResets := 200;
  Result.MaxIdleFrames := 10000;
end;

function Http2ErrorName(Code: Cardinal): string;
begin
  case Code of
    H2NoError: Result := 'NO_ERROR';
    H2ProtocolError: Result := 'PROTOCOL_ERROR';
    H2InternalError: Result := 'INTERNAL_ERROR';
    H2FlowControlError: Result := 'FLOW_CONTROL_ERROR';
    H2SettingsTimeout: Result := 'SETTINGS_TIMEOUT';
    H2StreamClosed: Result := 'STREAM_CLOSED';
    H2FrameSizeError: Result := 'FRAME_SIZE_ERROR';
    H2RefusedStream: Result := 'REFUSED_STREAM';
    H2Cancel: Result := 'CANCEL';
    H2CompressionError: Result := 'COMPRESSION_ERROR';
    H2ConnectError: Result := 'CONNECT_ERROR';
    H2EnhanceYourCalm: Result := 'ENHANCE_YOUR_CALM';
    H2InadequateSecurity: Result := 'INADEQUATE_SECURITY';
    H2Http11Required: Result := 'HTTP_1_1_REQUIRED';
  else
    Result := 'error ' + IntToStr(Int64(Code));
  end;
end;

function Http2Value(const Headers: THttp2Headers; const Name: string): string;
var
  i: Integer;
begin
  for i := 0 to High(Headers) do
    if Headers[i].Name = Name then
      exit(Headers[i].Value);
  Result := '';
end;

{ the 32-bit number at S[I], and one's four bytes }
function GetU32(const S: string; I: Integer): Cardinal;
  requires (I >= 1) and (I <= Length(S) - 3);
  modifies nothing;
begin
  Result := (Cardinal(Ord(S[I])) shl 24) or (Cardinal(Ord(S[I + 1])) shl 16) or
            (Cardinal(Ord(S[I + 2])) shl 8) or Cardinal(Ord(S[I + 3]));
end;

{ the same without its top bit (stream ids, window increments) }
function GetU31(const S: string; I: Integer): Integer;
  requires (I >= 1) and (I <= Length(S) - 3);
  ensures Result >= 0;
  modifies nothing;
begin
  Result := (Ord(S[I]) mod 128) * 16777216 + Ord(S[I + 1]) * 65536 +
            Ord(S[I + 2]) * 256 + Ord(S[I + 3]);
end;

function PutU32(V: Cardinal): string;
  modifies nothing;
begin
  SetLength(Result, 4);
  Result[1] := Chr((V shr 24) and 255);
  Result[2] := Chr((V shr 16) and 255);
  Result[3] := Chr((V shr 8) and 255);
  Result[4] := Chr(V and 255);
end;

function PutSetting(Id: Integer; V: Cardinal): string;
  requires (Id >= 0) and (Id <= 65535);
  modifies nothing;
begin
  Result := Chr(Id shr 8) + Chr(Id and 255) + PutU32(V);
end;

{ ---- what headers may be ---- }

{ a name: visible, no upper case, no colon (RFC 9113, 8.2.1), and only what
  HTTP allows in a token }
function ValidName(const S: string): Boolean;
var
  i: Integer;
begin
  if S = '' then
    exit(false);
  for i := 1 to Length(S) do
    if not (S[i] in ['a'..'z', '0'..'9', '!', '#', '$', '%', '&', '''', '*', '+',
                     '-', '.', '^', '_', '`', '|', '~']) then
      exit(false);
  Result := true;
end;

function ValidValue(const S: string): Boolean;
var
  i, n: Integer;
begin
  n := Length(S);
  if n = 0 then
    exit(true);
  if (S[1] = ' ') or (S[1] = #9) or (S[n] = ' ') or (S[n] = #9) then
    exit(false);
  for i := 1 to n do
    if (S[i] = #0) or (S[i] = #10) or (S[i] = #13) then
      exit(false);
  Result := true;
end;

{ about one connection: HTTP/2 says it otherwise (RFC 9113, 8.2.2) }
function ConnectionHeader(const Name: string): Boolean;
begin
  case Name of
    'connection', 'proxy-connection', 'keep-alive', 'transfer-encoding',
    'upgrade': Result := true;
  else
    Result := false;
  end;
end;

function ParseStatus(const S: string): Integer;
begin
  if (Length(S) <> 3) or not (S[1] in ['1'..'9']) or not (S[2] in ['0'..'9']) or
     not (S[3] in ['0'..'9']) then
    exit(-1);
  Result := (Ord(S[1]) - 48) * 100 + (Ord(S[2]) - 48) * 10 + (Ord(S[3]) - 48);
end;

function Http2CheckHeaders(const Headers: array of THttp2Header; Kind: THttp2Message): string;
var
  i: Integer;
  hasMethod, hasScheme, hasPath, hasAuthority, hasStatus, regular, connect: Boolean;
  path, scheme: string;

  function Twice(var Seen: Boolean): Boolean;
  begin
    Result := Seen;
    Seen := true;
  end;

begin
  hasMethod := false;
  hasScheme := false;
  hasPath := false;
  hasAuthority := false;
  hasStatus := false;
  regular := false;
  connect := false;
  path := '';
  scheme := '';
  for i := 0 to High(Headers) do
  begin
    if not ValidValue(Headers[i].Value) then
      exit('the value of ' + Headers[i].Name);
    if (Headers[i].Name <> '') and (Headers[i].Name[1] = ':') then
    begin
      if Kind = hmTrailers then
        exit('a pseudo-header in trailers');
      if regular then
        exit(Headers[i].Name + ' after a header');
      if Kind = hmResponse then
      begin
        if (Headers[i].Name <> ':status') or Twice(hasStatus) then
          exit(Headers[i].Name + ' in an answer');
        if ParseStatus(Headers[i].Value) < 0 then
          exit('the status');
        continue;
      end;
      case Headers[i].Name of
        ':method':
          begin
            if Twice(hasMethod) or (Headers[i].Value = '') then
              exit('the method');
            connect := Headers[i].Value = 'CONNECT';
          end;
        ':scheme':
          begin
            if Twice(hasScheme) or (Headers[i].Value = '') then
              exit('the scheme');
            scheme := Headers[i].Value;
          end;
        ':path':
          begin
            if Twice(hasPath) or (Headers[i].Value = '') then
              exit('the path');
            path := Headers[i].Value;
          end;
        ':authority':
          if Twice(hasAuthority) then
            exit('a second :authority');
      else
        exit(Headers[i].Name + ' in a request');
      end;
    end
    else
    begin
      regular := true;
      if not ValidName(Headers[i].Name) then
        exit('a header''s name');
      if ConnectionHeader(Headers[i].Name) then
        exit('the header ' + Headers[i].Name);
      if (Headers[i].Name = 'te') and (Headers[i].Value <> 'trailers') then
        exit('the header te');
    end;
  end;
  case Kind of
    hmResponse:
      if not hasStatus then
        exit('no :status');
    hmRequest:
      if connect then
      begin
        if not hasAuthority or hasScheme or hasPath then
          exit('a CONNECT needs :authority alone');
      end
      else
      begin
        if not hasMethod then
          exit('no :method');
        if not hasScheme then
          exit('no :scheme');
        if not hasPath then
          exit('no :path');
        if ((scheme = 'http') or (scheme = 'https')) and (path[1] <> '/') and (path <> '*') then
          exit('the path');
      end;
  end;
  Result := '';
end;

{ content-length: -1 if there is none, -2 if it is no number (or there are
  two that differ) }
function ContentLength(const Headers: THttp2Headers): Int64;
var
  i, k: Integer;
  v: Int64;
begin
  Result := -1;
  for i := 0 to High(Headers) do
    if Headers[i].Name = 'content-length' then
    begin
      if (Headers[i].Value = '') or (Length(Headers[i].Value) > 18) then
        exit(-2);
      v := 0;
      for k := 1 to Length(Headers[i].Value) do
      begin
        if not (Headers[i].Value[k] in ['0'..'9']) then
          exit(-2);
        v := v * 10 + Ord(Headers[i].Value[k]) - 48;
      end;
      if (Result >= 0) and (Result <> v) then
        exit(-2);
      Result := v;
    end;
end;

{ ---- the engine: its parts ---- }

function Event(Kind: THttp2EventKind; Id: Integer): THttp2Event;
begin
  Result.Kind := Kind;
  Result.StreamId := Id;
  Result.Headers := nil;
  Result.Trailers := false;
  Result.EndStream := false;
  Result.Data := '';
  Result.ErrorCode := 0;
  Result.ByPeer := false;
end;

function AtLeast(V, Low: Integer): Integer;
begin
  if V < Low then Result := Low else Result := V;
end;

constructor THttp2Engine.Create(IsServer: Boolean; const Settings: THttp2Settings);
var
  p: string;
begin
  inherited Create;
  FServer := IsServer;
  FLocal := Settings;
  { (the peer may send this much before it knows of a smaller window) }
  FLocal.StreamWindow := AtLeast(FLocal.StreamWindow, DefaultWindow);
  FLocal.ConnectionWindow := AtLeast(FLocal.ConnectionWindow, DefaultWindow);
  FLocal.MaxFrameSize := AtLeast(FLocal.MaxFrameSize, 16384);
  if FLocal.MaxFrameSize > 16777215 then
    FLocal.MaxFrameSize := 16777215;
  FEnc := THpackEncoder.Create;
  FDec := THpackDecoder.Create(FLocal.MaxHeaderListSize);
  FNextId := 1;
  FSendWindow := DefaultWindow;
  FRecvWindow := FLocal.ConnectionWindow;
  FPeerWindow := DefaultWindow;
  FPeerFrame := 16384;
  FPeerStreams := 100;               { until it says }
  if IsServer then
    FPrefaceLeft := Length(Http2Preface)
  else
    FOut.Add(Http2Preface);
  p := PutSetting(StWindow, FLocal.StreamWindow) +
       PutSetting(StMaxFrame, FLocal.MaxFrameSize) +
       PutSetting(StMaxHeaderList, FLocal.MaxHeaderListSize);
  if IsServer then
    p := PutSetting(StMaxStreams, FLocal.MaxConcurrentStreams) + p
  else
    p := PutSetting(StEnablePush, 0) + p;
  Frame(FrSettings, 0, 0, p);
  if FLocal.ConnectionWindow > DefaultWindow then
    Frame(FrWindowUpdate, 0, 0, PutU32(FLocal.ConnectionWindow - DefaultWindow));
end;

destructor THttp2Engine.Destroy;
var
  i: Integer;
  s, n: THttp2EngineStream;
begin
  for i := 0 to High(FStreams) do
  begin
    s := FStreams[i];
    while s <> nil do
    begin
      n := s.FNext;
      s.Free;
      s := n;
    end;
  end;
  FEnc.Free;
  FDec.Free;
  inherited Destroy;
end;

function THttp2Engine.Find(Id: Integer): THttp2EngineStream;
begin
  Result := FStreams[(Id shr 1) and High(FStreams)];
  while (Result <> nil) and (Result.FId <> Id) do
    Result := Result.FNext;
end;

function THttp2Engine.NewStream(Id: Integer): THttp2EngineStream;
var
  b: Integer;
begin
  b := (Id shr 1) and High(FStreams);
  Result := THttp2EngineStream.Create;
  Result.FId := Id;
  Result.FSendWindow := FPeerWindow;
  Result.FRecvWindow := FLocal.StreamWindow;
  Result.FLength := -1;
  Result.FNext := FStreams[b];
  FStreams[b] := Result;
  FActive := FActive + 1;
end;

{ the stream is over: forgotten, but for its number }
procedure THttp2Engine.EndStream(S: THttp2EngineStream; ByUs: Boolean);
var
  b: Integer;
  p: THttp2EngineStream;
begin
  b := (S.FId shr 1) and High(FStreams);
  if FStreams[b] = S then
    FStreams[b] := S.FNext
  else
  begin
    p := FStreams[b];
    while p.FNext <> S do
      p := p.FNext;
    p.FNext := S.FNext;
  end;
  FActive := FActive - 1;
  if ByUs then
    FEnded[FEndedCount and High(FEnded)] := -S.FId
  else
    FEnded[FEndedCount and High(FEnded)] := S.FId;
  FEndedCount := (FEndedCount + 1) and $FFFFFF;
  S.Free;
end;

{ of a stream that is over: 1 reset by this end, 2 otherwise, 0 not known
  (it was never used, or long ago) }
function THttp2Engine.HowEnded(Id: Integer): Integer;
var
  i: Integer;
begin
  for i := 0 to High(FEnded) do
    if unchecked(-FEnded[i]) = Id then
      exit(1)
    else if FEnded[i] = Id then
      exit(2);
  Result := 0;
end;

{ no stream had this number yet. (After GOAWAY, those the peer opened before
  it knew are ignored, and so is what comes on them.) }
function THttp2Engine.Idle(Id: Integer): Boolean;
begin
  if not Odd(Id) then
    exit(true);
  if FServer then
    Result := (Id > FLastPeerId) and not FGoAwaySent
  else
    Result := Id >= FNextId;
end;

procedure THttp2Engine.CloseIfDone(S: THttp2EngineStream);
begin
  if S.FLocalDone and S.FRemoteDone then
  begin
    if FResets > 0 then
      FResets := FResets - 1;
    EndStream(S, false);
  end;
end;

procedure THttp2Engine.AddEvent(const E: THttp2Event);
var
  bigger: array of THttp2Event;
  i, n: Integer;
begin
  n := Length(FEvents);
  if FEventCount = n then
  begin
    SetLength(bigger, n * 2 + 8);
    for i := 0 to n - 1 do
      bigger[i] := FEvents[(FEventHead + i) mod n];
    FEvents := bigger;
    FEventHead := 0;
    n := Length(FEvents);
  end;
  FEvents[(FEventHead + FEventCount) mod n] := E;
  FEventCount := FEventCount + 1;
end;

function THttp2Engine.NextEvent(out E: THttp2Event): Boolean;
begin
  E := Event(heFailed, 0);
  if FEventCount = 0 then
    exit(false);
  E := FEvents[FEventHead];
  FEvents[FEventHead] := Event(heFailed, 0);
  FEventHead := (FEventHead + 1) mod Length(FEvents);
  FEventCount := FEventCount - 1;
  Result := true;
end;

procedure AddFrameHead(var B: THttp2Buffer; Len, Kind, Flags, Id: Integer);
begin
  B.AddByte(Len shr 16);
  B.AddByte(Len shr 8);
  B.AddByte(Len);
  B.AddByte(Kind);
  B.AddByte(Flags);
  B.AddByte(Id shr 24);
  B.AddByte(Id shr 16);
  B.AddByte(Id shr 8);
  B.AddByte(Id);
end;

procedure THttp2Engine.Frame(Kind, Flags, Id: Integer; const Payload: string);
begin
  AddFrameHead(FOut, Length(Payload), Kind, Flags, Id);
  FOut.Add(Payload);
end;

{ a frame the peer made us send }
procedure THttp2Engine.Reply(Kind, Flags, Id: Integer; const Payload: string);
begin
  if FFailed then
    exit;
  Frame(Kind, Flags, Id, Payload);
  if FReplies < MaxReplies then
    FReplies := FReplies + 1
  else
    Fail(H2EnhanceYourCalm, 'too many frames to answer');
end;

function THttp2Engine.TakeOutput: string;
begin
  FReplies := 0;
  Result := FOut.Take;
end;

function THttp2Engine.GetOutputSize: Integer;
begin
  Result := FOut.Count;
end;

procedure THttp2Engine.Fail(Code: Cardinal; const Why: string);
var
  e: THttp2Event;
begin
  if FFailed then
    exit;
  FFailed := true;
  FErrorCode := Code;
  FErrorText := Why;
  Frame(FrGoAway, 0, 0, PutU32(Cardinal(FLastPeerId)) + PutU32(Code) + Why);
  FGoAwaySent := true;
  FIn := '';
  e := Event(heFailed, 0);
  e.ErrorCode := Code;
  e.Data := Why;
  AddEvent(e);
end;

{ a new span of 30 seconds counts from zero }
function THttp2Engine.Span30: Boolean;
var
  now: Int64;
begin
  now := GetTickCount64;
  Result := unchecked(now - FSpanStart) > SpanMs;
  if Result then
  begin
    FSpanStart := now;
    FResets := 0;
    FIdleFrames := 0;
  end;
end;

procedure THttp2Engine.CountReset;
begin
  Span30;
  FResets := FResets + 1;
  if FServer and (FResets > FLocal.MaxResets) then
    Fail(H2EnhanceYourCalm, 'too many streams reset');
end;

procedure THttp2Engine.CountIdle;
begin
  Span30;
  FIdleFrames := FIdleFrames + 1;
  if FIdleFrames > FLocal.MaxIdleFrames then
    Fail(H2EnhanceYourCalm, 'too many frames that say nothing');
end;

{ RST_STREAM, and the stream (if there is one) is over }
procedure THttp2Engine.ResetStream(Id: Integer; Code: Cardinal);
var
  s: THttp2EngineStream;
begin
  Reply(FrRstStream, 0, Id, PutU32(Code));
  s := Find(Id);
  if s <> nil then
    EndStream(s, true);
end;

{ the peer broke the protocol on one stream: the others go on }
procedure THttp2Engine.StreamError(Id: Integer; Code: Cardinal);
var
  e: THttp2Event;
  s: THttp2EngineStream;
begin
  s := Find(Id);
  if (s <> nil) and (s.FGotHeaders or not FServer) then
  begin
    { (one the program has not heard of ends without a word) }
    e := Event(heReset, Id);
    e.ErrorCode := Code;
    AddEvent(e);
  end;
  ResetStream(Id, Code);
  CountReset;
end;

{ ---- receiving ---- }

procedure THttp2Engine.Receive(const Bytes: string);
var
  p, n, len, kind, flags, id: Integer;
  start, have: string;
begin
  if FFailed or (Bytes = '') then
    exit;
  if FIn = '' then
    FIn := Bytes
  else
    FIn := FIn + Bytes;
  p := 1;
  if FPrefaceLeft > 0 then
  begin
    n := Length(FIn);
    if n > FPrefaceLeft then
      n := FPrefaceLeft;
    start := Copy(Http2Preface, Length(Http2Preface) - FPrefaceLeft + 1, n);
    have := Copy(FIn, 1, n);
    if start <> have then
    begin
      Fail(H2ProtocolError, 'not the HTTP/2 preface');
      exit;
    end;
    FPrefaceLeft := FPrefaceLeft - n;
    p := n + 1;
  end;
  while not FFailed and (Length(FIn) - p + 1 >= FrameHead) do
  begin
    len := Ord(FIn[p]) * 65536 + Ord(FIn[p + 1]) * 256 + Ord(FIn[p + 2]);
    kind := Ord(FIn[p + 3]);
    flags := Ord(FIn[p + 4]);
    id := GetU31(FIn, p + 5);
    if not FGotSettings and ((kind <> FrSettings) or ((flags and FlAck) <> 0)) then
    begin
      Fail(H2ProtocolError, 'the first frame is not SETTINGS');
      exit;
    end;
    if len > FLocal.MaxFrameSize then
    begin
      Fail(H2FrameSizeError, 'a frame over the size allowed');
      exit;
    end;
    if Length(FIn) - p + 1 < FrameHead + len then
      break;
    OnFrame(kind, flags, id, Copy(FIn, p + FrameHead, len));
    p := p + FrameHead + len;
  end;
  if FFailed then
    exit;                              { (FIn is empty) }
  if p > 1 then
    FIn := Copy(FIn, p, Length(FIn) - p + 1);
end;

procedure THttp2Engine.OnFrame(Kind, Flags, Id: Integer; const P: string);
var
  e: THttp2Event;
  s: THttp2EngineStream;
  code: Cardinal;
begin
  if (FBlockId <> 0) and ((Kind <> FrContinuation) or (Id <> FBlockId)) then
  begin
    Fail(H2ProtocolError, 'a frame inside a header block');
    exit;
  end;
  case Kind of
    FrData: OnData(Flags, Id, P);
    FrHeaders: OnHeaders(Flags, Id, P);
    FrPriority:
      begin
        if Id = 0 then
          Fail(H2ProtocolError, 'PRIORITY on stream 0')
        else if (Length(P) <> 5) or (GetU31(P, 1) = Id) then
        begin
          { on a stream that is not open there is nothing to reset }
          if Length(P) <> 5 then
            code := H2FrameSizeError
          else
            code := H2ProtocolError;
          if Find(Id) <> nil then
            StreamError(Id, code)
          else
            Fail(code, 'PRIORITY');
        end
        else
          CountIdle;                   { (read, and not used) }
      end;
    FrRstStream:
      begin
        if Id = 0 then
          Fail(H2ProtocolError, 'RST_STREAM on stream 0')
        else if Length(P) <> 4 then
          Fail(H2FrameSizeError, 'RST_STREAM')
        else
        begin
          s := Find(Id);
          if s <> nil then
          begin
            e := Event(heReset, Id);
            e.ErrorCode := GetU32(P, 1);
            e.ByPeer := true;
            AddEvent(e);
            EndStream(s, false);
            CountReset;
          end
          else if Idle(Id) then
            Fail(H2ProtocolError, 'RST_STREAM on an idle stream');
        end;
      end;
    FrSettings:
      if Id <> 0 then
        Fail(H2ProtocolError, 'SETTINGS on a stream')
      else
        OnSettings(Flags, P);
    FrPushPromise:
      { (we said we want none; a client may never send one) }
      Fail(H2ProtocolError, 'PUSH_PROMISE');
    FrPing:
      if Id <> 0 then
        Fail(H2ProtocolError, 'PING on a stream')
      else if Length(P) <> 8 then
        Fail(H2FrameSizeError, 'PING')
      else if (Flags and FlAck) <> 0 then
      begin
        e := Event(hePong, 0);
        e.Data := P;
        AddEvent(e);
        CountIdle;
      end
      else
      begin
        Reply(FrPing, FlAck, 0, P);
        CountIdle;
      end;
    FrGoAway:
      if Id <> 0 then
        Fail(H2ProtocolError, 'GOAWAY on a stream')
      else if Length(P) < 8 then
        Fail(H2FrameSizeError, 'GOAWAY')
      else
        OnGoAway(P);
    FrWindowUpdate: OnWindowUpdate(Id, P);
    FrContinuation:
      if FBlockId = 0 then
        Fail(H2ProtocolError, 'CONTINUATION without a header block')
      else
      begin
        FBlockFrames := FBlockFrames + 1;
        if (Length(FBlock) + Length(P) > FLocal.MaxHeaderListSize + 16384) or
           (FBlockFrames > MaxBlockFrames) then
        begin
          Fail(H2EnhanceYourCalm, 'a header block that does not end');
          exit;
        end;
        FBlock := FBlock + P;
        if (Flags and FlEndHeaders) <> 0 then
          OnBlock;
      end;
  else
    { a frame type we do not know: ignored (RFC 9113, 5.5) }
    CountIdle;
  end;
end;

{ P without its padding; False (and the connection failed) if that is not
  possible }
function Unpad(const P: string; out From, Len: Integer): Boolean;
  ensures Result implies ((From = 2) and (Len >= 0) and (Len <= Length(P) - 1));
  modifies nothing;
begin
  From := 2;
  Len := 0;
  if Length(P) = 0 then
    exit(false);
  Len := Length(P) - 1 - Ord(P[1]);
  Result := Len >= 0;
end;

{ N bytes came: the connection has room for them again, once it is worth a
  frame. This does not wait until they are used, as a stream's room does: a
  few streams that nobody reads would stop all the others. }
procedure THttp2Engine.Arrived(N: Integer);
begin
  FUnreturned := FUnreturned + N;
  if FUnreturned >= FLocal.ConnectionWindow div 2 then
  begin
    Frame(FrWindowUpdate, 0, 0, PutU32(Cardinal(FUnreturned)));
    FRecvWindow := FRecvWindow + FUnreturned;
    FUnreturned := 0;
  end;
end;

procedure THttp2Engine.Consumed(Id, N: Integer);
var
  s: THttp2EngineStream;
begin
  s := Find(Id);
  if (s = nil) or s.FRemoteDone or FFailed or (N <= 0) then
    exit;
  s.FUnreturned := s.FUnreturned + N;
  if s.FUnreturned >= FLocal.StreamWindow div 2 then
  begin
    Frame(FrWindowUpdate, 0, Id, PutU32(Cardinal(s.FUnreturned)));
    s.FRecvWindow := s.FRecvWindow + s.FUnreturned;
    s.FUnreturned := 0;
  end;
end;

procedure THttp2Engine.OnData(Flags, Id: Integer; const P: string);
var
  s: THttp2EngineStream;
  e: THttp2Event;
  from, len: Integer;
begin
  if Id = 0 then
  begin
    Fail(H2ProtocolError, 'DATA on stream 0');
    exit;
  end;
  from := 1;
  len := Length(P);
  if (Flags and FlPadded) <> 0 then
    if not Unpad(P, from, len) then
    begin
      Fail(H2ProtocolError, 'padding over the frame');
      exit;
    end;
  { all of the frame counts, padding too, whatever becomes of it }
  if Length(P) > FRecvWindow then
  begin
    Fail(H2FlowControlError, 'DATA over the connection''s window');
    exit;
  end;
  FRecvWindow := FRecvWindow - Length(P);
  Arrived(Length(P));
  s := Find(Id);
  if s = nil then
  begin
    if Idle(Id) then
    begin
      Fail(H2ProtocolError, 'DATA on an idle stream');
      exit;
    end;
    { (it may have been on its way when we reset the stream) }
    if (HowEnded(Id) <> 1) and not (FGoAwaySent and (Id > FGoAwayLast)) then
    begin
      Reply(FrRstStream, 0, Id, PutU32(H2StreamClosed));
      CountReset;
    end;
    exit;
  end;
  if s.FRemoteDone then
  begin
    StreamError(Id, H2StreamClosed);
    exit;
  end;
  if not s.FGotHeaders then
  begin
    StreamError(Id, H2ProtocolError);  { (client) a body before its headers }
    exit;
  end;
  if Length(P) > s.FRecvWindow then
  begin
    StreamError(Id, H2FlowControlError);
    exit;
  end;
  s.FRecvWindow := s.FRecvWindow - Length(P);
  s.FReceived := s.FReceived + len;
  if ((s.FLength >= 0) and (s.FReceived > s.FLength)) or
     (((Flags and FlEndStream) <> 0) and (s.FLength >= 0) and (s.FReceived <> s.FLength)) or
     (s.FNoBody and (len > 0)) then
  begin
    StreamError(Id, H2ProtocolError);
    exit;
  end;
  Consumed(Id, Length(P) - len);       { the padding is used already }
  if (Flags and FlEndStream) <> 0 then
    s.FRemoteDone := true
  else if len = 0 then
  begin
    CountIdle;
    exit;
  end;
  e := Event(heData, Id);
  e.Data := Copy(P, from, len);
  e.EndStream := s.FRemoteDone;
  AddEvent(e);
  CloseIfDone(s);
end;

procedure THttp2Engine.OnHeaders(Flags, Id: Integer; const P: string);
var
  from, len: Integer;
  self_: Boolean;
begin
  if (Id = 0) or not Odd(Id) then
  begin
    Fail(H2ProtocolError, 'HEADERS on stream ' + IntToStr(Id));
    exit;
  end;
  from := 1;
  len := Length(P);
  if (Flags and FlPadded) <> 0 then
    if not Unpad(P, from, len) then
    begin
      Fail(H2ProtocolError, 'padding over the frame');
      exit;
    end;
  self_ := false;
  if (Flags and FlPriority) <> 0 then
  begin
    if len < 5 then
    begin
      Fail(H2FrameSizeError, 'HEADERS');
      exit;
    end;
    self_ := GetU31(P, from) = Id;
    from := from + 5;
    len := len - 5;
  end;
  FBlockId := Id;
  FBlock := Copy(P, from, len);
  FBlockEnd := (Flags and FlEndStream) <> 0;
  FBlockSelf := self_;
  FBlockFrames := 0;
  if (Flags and FlEndHeaders) <> 0 then
    OnBlock;
end;

{ a whole header block }
procedure THttp2Engine.OnBlock;
var
  id, status: Integer;
  s: THttp2EngineStream;
  e: THttp2Event;
  res: THpackResult;
  isNew, trailers: Boolean;
  length_: Int64;
begin
  id := FBlockId;
  FBlockId := 0;
  e := Event(heFailed, 0);
  { read whatever happens to it: the table has to follow }
  res := FDec.Decode(FBlock, e.Headers);
  FBlock := '';
  if res = hrBad then
  begin
    Fail(H2CompressionError, FDec.Error);
    exit;
  end;
  s := Find(id);
  isNew := false;
  if s = nil then
  begin
    if FServer and (id > FLastPeerId) then
    begin
      if FGoAwaySent then
        exit;                          { the client knows it was not served }
      FLastPeerId := id;
      if FActive >= FLocal.MaxConcurrentStreams then
      begin
        { (known as reset by us: what else is on its way is ignored) }
        s := NewStream(id);
        ResetStream(id, H2RefusedStream);
        CountReset;
        exit;
      end;
      s := NewStream(id);
      isNew := true;
    end
    else if not FServer and (id >= FNextId) then
    begin
      Fail(H2ProtocolError, 'HEADERS on an idle stream');
      exit;
    end
    else
    begin
      case HowEnded(id) of
        1: ;                           { on its way when we reset the stream }
        2: Fail(H2StreamClosed, 'HEADERS on a closed stream');
      else
        if FServer then
        begin
          if not (FGoAwaySent and (id > FGoAwayLast)) then
            Fail(H2ProtocolError, 'a stream number that went back');
        end;
      end;
      exit;
    end;
  end;
  if s.FRemoteDone then
  begin
    StreamError(id, H2StreamClosed);
    exit;
  end;
  if FBlockSelf then
  begin
    StreamError(id, H2ProtocolError);
    exit;
  end;
  if res = hrTooLarge then
  begin
    if isNew then
    begin
      { 431, and nothing more of it is wanted }
      s.FRemoteDone := FBlockEnd;
      SendBlock(id, [Http2Header(':status', '431')], true);
      if FBlockEnd then
        EndStream(s, false)
      else
        ResetStream(id, H2NoError);
      CountReset;
    end
    else
      StreamError(id, H2EnhanceYourCalm);
    exit;
  end;
  trailers := s.FGotHeaders;
  if trailers then
  begin
    { they end the stream }
    if not FBlockEnd or (Http2CheckHeaders(e.Headers, hmTrailers) <> '') or
       ((s.FLength >= 0) and (s.FReceived <> s.FLength)) then
    begin
      StreamError(id, H2ProtocolError);
      exit;
    end;
  end
  else if FServer then
  begin
    length_ := ContentLength(e.Headers);
    if (Http2CheckHeaders(e.Headers, hmRequest) <> '') or (length_ = -2) or
       (FBlockEnd and (length_ > 0)) then
    begin
      StreamError(id, H2ProtocolError);
      exit;
    end;
    s.FLength := length_;
    s.FGotHeaders := true;
  end
  else
  begin
    if Http2CheckHeaders(e.Headers, hmResponse) <> '' then
    begin
      StreamError(id, H2ProtocolError);
      exit;
    end;
    status := ParseStatus(Http2Value(e.Headers, ':status'));
    if status < 200 then
    begin
      { an interim answer: another comes. (101 does not exist here.) }
      if FBlockEnd or (status = 101) then
      begin
        StreamError(id, H2ProtocolError);
        exit;
      end;
    end
    else
    begin
      s.FGotHeaders := true;
      s.FNoBody := s.FNoBody or (status = 204) or (status = 304);
      length_ := ContentLength(e.Headers);
      if (length_ = -2) or (FBlockEnd and (length_ > 0) and not s.FNoBody) then
      begin
        StreamError(id, H2ProtocolError);
        exit;
      end;
      if not s.FNoBody then
        s.FLength := length_;
    end;
  end;
  s.FRemoteDone := FBlockEnd;
  e.Kind := heHeaders;
  e.StreamId := id;
  e.Trailers := trailers;
  e.EndStream := FBlockEnd;
  AddEvent(e);
  CloseIfDone(s);
end;

procedure THttp2Engine.OnSettings(Flags: Integer; const P: string);
var
  i, k, id: Integer;
  v, delta: Int64;
  s: THttp2EngineStream;
  e: THttp2Event;
  more: Boolean;
begin
  if (Flags and FlAck) <> 0 then
  begin
    if P <> '' then
      Fail(H2FrameSizeError, 'an acknowledgement with settings')
    else
      CountIdle;
    exit;
  end;
  if Length(P) mod 6 <> 0 then
  begin
    Fail(H2FrameSizeError, 'SETTINGS');
    exit;
  end;
  more := false;
  i := 1;
  while i <= Length(P) - 5 do
  begin
    id := Ord(P[i]) * 256 + Ord(P[i + 1]);
    v := GetU32(P, i + 2);
    case id of
      StHeaderTableSize: FEnc.SetPeerTableSize(v);
      StEnablePush:
        if (v > 1) or (not FServer and (v = 1)) then
        begin
          Fail(H2ProtocolError, 'ENABLE_PUSH');
          exit;
        end;
      StMaxStreams:
        begin
          more := more or (v > FPeerStreams);
          FPeerStreams := v;
        end;
      StWindow:
        begin
          if v > MaxWindow then
          begin
            Fail(H2FlowControlError, 'INITIAL_WINDOW_SIZE');
            exit;
          end;
          { of the open streams too; it may leave less than nothing }
          delta := v - FPeerWindow;
          FPeerWindow := v;
          if delta <> 0 then
            for k := 0 to High(FStreams) do
            begin
              s := FStreams[k];
              while s <> nil do
              begin
                s.FSendWindow := s.FSendWindow + delta;
                if s.FSendWindow > MaxWindow then
                begin
                  Fail(H2FlowControlError, 'INITIAL_WINDOW_SIZE');
                  exit;
                end;
                s := s.FNext;
              end;
            end;
          more := more or (delta > 0);
        end;
      StMaxFrame:
        begin
          if (v < 16384) or (v > 16777215) then
          begin
            Fail(H2ProtocolError, 'MAX_FRAME_SIZE');
            exit;
          end;
          FPeerFrame := v;
        end;
    end;
    i := i + 6;
  end;
  if not FGotSettings then
  begin
    { a server that did not limit the streams does not }
    more := true;
    FGotSettings := true;
  end;
  Reply(FrSettings, FlAck, 0, '');
  CountIdle;
  if more and not FFailed then
  begin
    e := Event(heWindow, 0);
    AddEvent(e);
  end;
end;

procedure THttp2Engine.OnWindowUpdate(Id: Integer; const P: string);
var
  n: Integer;
  s: THttp2EngineStream;
  e: THttp2Event;
begin
  if Length(P) <> 4 then
  begin
    Fail(H2FrameSizeError, 'WINDOW_UPDATE');
    exit;
  end;
  n := GetU31(P, 1);
  if Id = 0 then
  begin
    if n = 0 then
    begin
      Fail(H2ProtocolError, 'a WINDOW_UPDATE of nothing');
      exit;
    end;
    if FSendWindow + n > MaxWindow then
    begin
      Fail(H2FlowControlError, 'the connection''s window over 2^31-1');
      exit;
    end;
    FSendWindow := FSendWindow + n;
  end
  else
  begin
    s := Find(Id);
    if s = nil then
    begin
      if Idle(Id) then
        Fail(H2ProtocolError, 'WINDOW_UPDATE on an idle stream');
      exit;                            { (one that is over: too late) }
    end;
    if n = 0 then
    begin
      StreamError(Id, H2ProtocolError);
      exit;
    end;
    if s.FSendWindow + n > MaxWindow then
    begin
      StreamError(Id, H2FlowControlError);
      exit;
    end;
    s.FSendWindow := s.FSendWindow + n;
  end;
  e := Event(heWindow, Id);
  AddEvent(e);
end;

procedure THttp2Engine.OnGoAway(const P: string);
var
  last, i: Integer;
  e: THttp2Event;
  s, n: THttp2EngineStream;
begin
  last := GetU31(P, 1);
  FGoAwayGot := true;
  if not FServer then
    for i := 0 to High(FStreams) do
    begin
      s := FStreams[i];
      while s <> nil do
      begin
        n := s.FNext;
        if s.FId > last then
        begin
          { the server did nothing of it }
          e := Event(heReset, s.FId);
          e.ErrorCode := H2RefusedStream;
          e.ByPeer := true;
          AddEvent(e);
          EndStream(s, true);
        end;
        s := n;
      end;
    end;
  e := Event(heGoAway, last);
  e.ErrorCode := GetU32(P, 5);
  e.Data := Copy(P, 9, Length(P) - 8);
  e.ByPeer := true;
  AddEvent(e);
end;

{ ---- sending ---- }

{ a header block, in as many frames as the peer's frame size asks for }
procedure THttp2Engine.SendBlock(Id: Integer; const Headers: array of THttp2Header;
                                 EndStream: Boolean);
var
  block: string;
  from, n, flags, kind: Integer;
begin
  block := FEnc.Encode(Headers);
  from := 1;
  kind := FrHeaders;
  flags := 0;
  if EndStream then
    flags := FlEndStream;
  repeat
    n := Length(block) - from + 1;
    if n > FPeerFrame then
      n := Integer(FPeerFrame)
    else
      flags := flags or FlEndHeaders;
    AddFrameHead(FOut, n, kind, flags, Id);
    FOut.Add(Copy(block, from, n));
    from := from + n;
    kind := FrContinuation;
    flags := 0;
  until from > Length(block);
end;

function THttp2Engine.CanOpen: Boolean;
begin
  Result := not FServer and not FFailed and not FGoAwayGot and not FGoAwaySent and
            (FActive < FPeerStreams) and (FNextId <= MaxWindow - 2);
end;

function THttp2Engine.Open(const Headers: array of THttp2Header; EndStream: Boolean): Integer;
var
  s: THttp2EngineStream;
  bad: string;
  i: Integer;
begin
  if FServer then
    raise EHttp2Error.Create('nethttp2: a server opens no streams');
  bad := Http2CheckHeaders(Headers, hmRequest);
  if bad <> '' then
    raise EHttp2Error.Create('nethttp2: not a valid request: ' + bad);
  if not CanOpen then
    exit(0);
  Result := FNextId;
  FNextId := FNextId + 2;
  s := NewStream(Result);
  for i := 0 to High(Headers) do
    if (Headers[i].Name = ':method') and (Headers[i].Value = 'HEAD') then
      s.FNoBody := true;
  s.FSentHeaders := true;
  s.FLocalDone := EndStream;
  SendBlock(Result, Headers, EndStream);
end;

function THttp2Engine.SendHeaders(Id: Integer; const Headers: array of THttp2Header;
                                  EndStream: Boolean): Boolean;
var
  s: THttp2EngineStream;
  bad: string;
begin
  s := Find(Id);
  if (s = nil) or FFailed then
    exit(false);
  if s.FLocalDone then
    raise EHttp2Error.Create('nethttp2: headers after the end of the stream');
  if s.FSentHeaders then
  begin
    if not EndStream then
      raise EHttp2Error.Create('nethttp2: trailers end the stream');
    bad := Http2CheckHeaders(Headers, hmTrailers);
  end
  else
    bad := Http2CheckHeaders(Headers, hmResponse);
  if bad <> '' then
    raise EHttp2Error.Create('nethttp2: headers that are not valid: ' + bad);
  if not s.FSentHeaders then
    if Headers[0].Value[1] <> '1' then
      s.FSentHeaders := true
    else if EndStream then
      raise EHttp2Error.Create('nethttp2: an interim answer does not end the stream');
  SendBlock(Id, Headers, EndStream);
  if EndStream then
  begin
    s.FLocalDone := true;
    CloseIfDone(s);
  end;
  Result := true;
end;

function THttp2Engine.Room(Id: Integer): Int64;
var
  s: THttp2EngineStream;
begin
  s := Find(Id);
  if (s = nil) or FFailed then
    exit(0);
  Result := s.FSendWindow;
  if Result > FSendWindow then
    Result := FSendWindow;
  if Result < 0 then
    Result := 0;
end;

function THttp2Engine.SendData(Id: Integer; const Data: string; From: Integer;
                               EndStream: Boolean; Max: Integer): Integer;
var
  s: THttp2EngineStream;
  left, n, flags: Integer;
  room_: Int64;
begin
  s := Find(Id);
  if (s = nil) or FFailed then
    exit(-1);
  if s.FLocalDone or not s.FSentHeaders then
    raise EHttp2Error.Create('nethttp2: data before the headers or after the end of the stream');
  if (From < 1) or (From > Length(Data) + 1) then
    raise EHttp2Error.Create('nethttp2: data from outside the string');
  Result := 0;
  left := Length(Data) - From + 1;
  room_ := Room(Id);
  if room_ > Max then
    room_ := Max;
  while (left > 0) and (room_ > 0) do
  begin
    n := left;
    if n > room_ then
      n := Integer(room_);
    if n > FPeerFrame then
      n := Integer(FPeerFrame);
    flags := 0;
    if EndStream and (n = left) then
      flags := FlEndStream;
    AddFrameHead(FOut, n, FrData, flags, Id);
    if (From = 1) and (n = Length(Data)) then
      FOut.Add(Data)
    else
      FOut.Add(Copy(Data, From, n));
    From := From + n;
    left := left - n;
    room_ := room_ - n;
    s.FSendWindow := s.FSendWindow - n;
    FSendWindow := FSendWindow - n;
    Result := Result + n;
  end;
  if EndStream and (left = 0) then
  begin
    if Result = 0 then
      Frame(FrData, FlEndStream, Id, '');  { (an empty one needs no room) }
    s.FLocalDone := true;
    CloseIfDone(s);
  end;
end;

procedure THttp2Engine.Reset(Id: Integer; Code: Cardinal);
var
  s: THttp2EngineStream;
begin
  s := Find(Id);
  if (s = nil) or FFailed then
    exit;
  Frame(FrRstStream, 0, Id, PutU32(Code));
  EndStream(s, true);
end;

procedure THttp2Engine.GoAway(Code: Cardinal; const Why: string);
begin
  if FGoAwaySent then
    exit;
  FGoAwaySent := true;
  FGoAwayLast := FLastPeerId;
  Frame(FrGoAway, 0, 0, PutU32(Cardinal(FLastPeerId)) + PutU32(Code) + Why);
end;

procedure THttp2Engine.Ping(const Data: string);
begin
  if Length(Data) <> 8 then
    raise EHttp2Error.Create('nethttp2: a ping carries 8 bytes');
  if not FFailed then
    Frame(FrPing, 0, 0, Data);
end;

function THttp2Engine.IsOpen(Id: Integer): Boolean;
begin
  Result := Find(Id) <> nil;
end;

{$ENDIF}
end.
