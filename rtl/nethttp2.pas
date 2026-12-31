{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* nethttp2 - HTTP/2 (RFC 9113) and its header compression, HPACK (RFC 7541).
   Needs --mode=objfpc.

   Connections. A server answers each request, a THttp2Stream, in a task of
   its own; a client has many requests at once on one connection:

     procedure Answer(S: THttp2Stream);
     begin
       S.SendHeaders(200, [Http2Header('content-type', 'text/plain')]);
       S.Write('hello ' + S.Header(':path'), true);
     end;

     Wait(Http2ServeAsync(NetListen(8080, 128, true), @Answer));

     C := await Http2Connect('127.0.0.1', 8080);
     A := C.Request('GET', '/x', []);      { A.Status, A.Headers, A.Body }

   A body can be read and written in pieces, both at once, and end with
   trailers (THttp2Stream); a sender waits while the receiver does not read.

   On netloop there are callbacks instead of tasks (servers only):

     E.OnEnd := procedure(S: THttp2LoopStream) => begin   { all of it came }
       S.SendHeaders(200, []);
       S.Write('hello', true);
     end;
     Srv := TNetLoopServer.Create;
     Srv.Listen('', 8080);
     Http2ServeLoop(Srv, E);
     Srv.Run;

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

uses sysutils, threading, netasync, netloop, nettls;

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
    { (connections, not the engine) after IdleTimeoutMs without a byte, a
      server's connection without requests ends, and one with requests is
      asked whether it is alive; StallTimeoutMs: how long it may take to
      answer that, to start, or to read what is sent (0: no limit) }
    IdleTimeoutMs, StallTimeoutMs: Integer;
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
    { (client) there will be room again, if there is none now }
    function Usable: Boolean;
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
    { this end has not sent its last on it }
    function Sending(Id: Integer): Boolean;
    { the bytes that could be sent on it now }
    function Room(Id: Integer): Int64;
    { the bytes that could be sent on all of them }
    property ConnectionRoom: Int64 read FSendWindow;
    property Active: Integer read FActive;
    property Ready: Boolean read FGotSettings;  { the peer's first frame came }
    property Failed: Boolean read FFailed;
    property ErrorCode: Cardinal read FErrorCode;
    property ErrorText: string read FErrorText;
    property GoAwaySent: Boolean read FGoAwaySent;
    property GoAwayReceived: Boolean read FGoAwayGot;
    { the most streams the peer allows at once }
    property PeerMaxStreams: Int64 read FPeerStreams;
    { and the room it gives a new one }
    property PeerStreamWindow: Int64 read FPeerWindow;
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

{ ---- connections (netasync, nettls) ---- }

type
  { A stream that ended before its time: the peer or this end cancelled it, or
    the connection ended. ErrorCode H2RefusedStream: the other end did
    nothing of the request, it can be sent again. }
  EHttp2StreamError = class(EHttp2Error)
    ErrorCode: Cardinal;
    ByPeer: Boolean;
    Lost: Boolean;             { its connection ended (not by this end) }
  end;

  { A wait that took longer than the stream's TimeoutMs. }
  EHttp2Timeout = class(EHttp2Error);

  THttp2Connection = class;
  THttp2Stream = class;
  THttp2Streams = array of THttp2Stream;

  { One request and its answer. What waits here (Headers, Read, Write) parks
    the calling task; one task may read a stream while another writes it, on
    any threads. Each raises EHttp2StreamError once the stream was cancelled
    or the connection ended (Read: after the bytes that did come), and
    EOperationCancelled when the task's own token is cancelled, which leaves
    the stream as it is. }
  THttp2Stream = class
  private
    FConn: THttp2Connection;
    FId: Integer;
    FHeaders, FTrailers: THttp2Headers;
    FGotHeaders: Boolean;
    FEnd: Boolean;                  { the peer sent its last }
    FSentHeaders, FSentEnd: Boolean;
    FArrived: THttp2Buffer;         { bytes not read yet: FReading from FRead on, then these }
    FReading: string;
    FRead: Integer;
    FBroken: Boolean;
    FErrorCode: Cardinal;
    FByPeer, FLost: Boolean;
    FReason: string;
    FToken: TCancelToken;
    FWake: Pointer;                 { those who wait for something of this stream }
    FNext: THttp2Stream;            { in its bucket }
    function Unread: Integer;
    procedure Break_(Code: Cardinal; ByPeer: Boolean; const Reason: string);
    procedure Check;
    procedure WaitFor(Queue: Pointer);
    procedure Finish(Code: Cardinal);
    procedure Send(const Headers: array of THttp2Header; EndStream: Boolean);
  public
    { (a client's) cancels it if it is not over }
    destructor Destroy; override;
    { ---- receiving ---- }
    { the request's headers, or the answer's (waits for them) }
    function Headers: THttp2Headers;
    { one of them ('' if absent) }
    function Header(const Name: string): string;
    { the answer's status }
    function Status: Integer;
    { the next bytes of the body, at most Max: '' at its end. What is not
      read holds the sender back. }
    function Read(Max: Integer = MaxInt): string;
    { the rest of the body; EHttp2Error if it is over Max bytes }
    function ReadAll(Max: Integer = 64 * 1024 * 1024): string;
    { what came after the body (once Read gave '') }
    property Trailers: THttp2Headers read FTrailers;
    { ---- sending ---- }
    { (a server's) the answer's status, then its headers. EndStream: it has
      no body }
    procedure SendHeaders(Status: Integer; const Headers: array of THttp2Header;
                          EndStream: Boolean = false);
    { all of Data; waits while the peer has no room for it. EndStream: the
      last (this end is done; the other may still send) }
    procedure Write(const Data: string; EndStream: Boolean = false);
    { ends it with these headers after the body }
    procedure SendTrailers(const Headers: array of THttp2Header);
    { gives it up; the other end gets the code }
    procedure Cancel(Code: Cardinal = H2Cancel);
    { how long Headers, Read and Write may wait without anything happening,
      in ms (0, as it is at first: any time); then they raise EHttp2Timeout,
      and the stream is as it was }
    TimeoutMs: Integer;
    { when any of these waits ends with EHttp2Timeout, whatever happened
      meanwhile, by GetTickCount64 (0, as it is at first: never) }
    DeadlineAt: Int64;
    property Id: Integer read FId;
    property Connection: THttp2Connection read FConn;
    { cancelled when the stream is, or its connection ends. A server's handler
      runs in a scope of it. }
    property Token: TCancelToken read FToken;
  end;

  { Answers one request. When it returns, an answer that was begun ends (one
    that was not, or an exception, cancels the stream with H2InternalError),
    and the stream is freed. }
  THttp2Handler = reference to procedure(Stream: THttp2Stream);

  { One connection, a server's or a client's. Any thread may use it. It frees
    itself. }
  THttp2Connection = class
  private
    FLock: Pointer;                 { all below; never held while it waits }
    FEngine: THttp2Engine;
    FClient: Boolean;
    FSettings: THttp2Settings;
    FHandler: THttp2Handler;
    FSock: TSocket;
    FTls: TTlsStream;
    FTlsConfig: TTlsClientConfig;   { (one made here) }
    FKeep: TObject;
    FRefs: Integer;                 { its tasks, its streams, the client }
    FOneLeft: Boolean;              { the reader or the writer is done with the socket }
    FWork: Pointer;                 { the writer waits here for something to do }
    { and here the streams that write, for it to be sent, and for room in the
      connection's window. They are woken one by one: each wakes the next
      when it is done and there is still room (NextWriter). }
    FDrained: Pointer;
    FWindow: Pointer;
    FPeerWindow: Int64;             { what the peer gave a new stream when they last looked }
    FRoom: Pointer;                 { a client's requests, for the peer's limit }
    FStreams: array[0..63] of THttp2Stream;
    FHandlers: Integer;             { running }
    FReaderGone, FClosing: Boolean;
    FReason: string;                { why it is over }
    FSendingSince, FHeard: Int64;   { ms }
    FPinged: Boolean;
    FStop, FStopWriter: TCancelToken;
    procedure Lock;
    procedure Unlock;
    procedure Release;
    procedure ReleaseSocket;
    procedure Settle;
    function Finishing: Boolean;
    function Find(Id: Integer): THttp2Stream;
    function AddStream(Id: Integer): THttp2Stream;
    procedure Remove(Stream: THttp2Stream);
    procedure WakeStreams;
    procedure NextWriter;
    procedure BreakStreams(Code: Cardinal; ByPeer, Lost: Boolean);
    procedure Events(var Fresh: THttp2Streams);
    procedure Received(const Bytes: string);
    function StillAlive: Boolean;
    procedure ReadLoop;
    procedure SendOut(const Bytes: string);
    procedure WriteLoop;
    function Writer: async;
    function Run(const Start: string): async;
    function Handle(Stream: THttp2Stream): async;
    constructor Create(Sock: TSocket; Tls: TTlsStream; IsClient: Boolean;
                       const Settings: THttp2Settings);
  public
    destructor Destroy; override;
    { takes no more requests; it ends when those under way have }
    procedure Shutdown;
    property Tls: TTlsStream read FTls;     { nil: without }
    property Socket: TSocket read FSock;
  end;

  THttp2Answer = record
    Status: Integer;
    Headers, Trailers: THttp2Headers;
    Body: string;
  end;

  { A client's connection: many requests at once, from any thread. Free ends
    it, and cancels the requests that are not over. }
  THttp2Client = class
  private
    FConn: THttp2Connection;
    FAuthority: string;
  public
    { over a connection there is already (Tls nil: without), which it owns }
    constructor Create(Sock: TSocket; Tls: TTlsStream; const Authority: string;
                       const Settings: THttp2Settings);
    destructor Destroy; override;
    { a request; Write its body to the stream (EndStream: it has none), then
      see Headers and Read. Waits while the server allows no more streams;
      EHttp2Error if the connection is over or takes no more (Usable). Free
      the stream. }
    function Open(const Method, Path: string; const Headers: array of THttp2Header;
                  EndStream: Boolean = true): THttp2Stream;
    { a request with its whole body, and the whole answer }
    function Request(const Method, Path: string; const Headers: array of THttp2Header;
                     const Body: string = ''): THttp2Answer;
    { new requests can go on it }
    function Usable: Boolean;
    { takes no more; those under way go on }
    procedure Shutdown;
    { ends the connection, and cancels the requests that are not over }
    procedure Close;
    property Connection: THttp2Connection read FConn;
  end;

var
  { of the connections that Http2ServeAsync, Http2ServeTlsAsync, Http2Connect
    and Http2ConnectTls make from now on (Http2DefaultSettings) }
  Http2Settings: THttp2Settings;

{ Serve the connections of Listener, each as a task (on the pool), and each
  request as a task on its connection's thread: a handler that computes for
  long holds up the others of its connection (Wait(Pool.Run(...)) moves the
  work elsewhere), and handlers of one connection never run at the same
  time. Does not return (run it with Wait, or spawn it). OnPool false: all of
  it stays on the thread that runs this.
  The client has to speak HTTP/2 from the start ("prior knowledge"); with
  TLS, TlsConfig.AlpnProtocols has to have 'h2', and a client that did not
  choose it is refused. }
function Http2ServeAsync(Listener: TSocket; Handler: THttp2Handler;
                         OnPool: Boolean = true): async;
function Http2ServeTlsAsync(Listener: TSocket; TlsConfig: TTlsServerConfig;
                            Handler: THttp2Handler; OnPool: Boolean = true): async;
{ Serves one connection, already accepted (Tls nil: without), which it owns;
  returns when it is over, but handlers that were cancelled may still be
  ending then. Start: bytes read from it already; Keep: an object that is
  freed after the last handler (one whose method Handler is). }
function Http2ServeConn(Sock: TSocket; Tls: TTlsStream; Handler: THttp2Handler;
                        Settings: THttp2Settings; Start: string = '';
                        Keep: TObject = nil): async;

{ A connection to a server. With TLS (Config nil: one that verifies the
  server with the system's roots), or without, when the server is known to
  speak HTTP/2. }
function Http2Connect(const Host: string; Port: Integer): async THttp2Client;
function Http2ConnectTls(const Host: string; Port: Integer;
                         Config: TTlsClientConfig = nil): async THttp2Client;

{ ---- on netloop ---- }

type
  THttp2LoopConn = class;

  { One request and its answer on a netloop server. Its methods are for the
    callbacks of its connection's loop only, and never wait. Once it is over
    (cancelled, or the connection is lost) they do nothing. }
  THttp2LoopStream = class
  private
    FConn: THttp2LoopConn;
    FId: Integer;
    FHeaders, FTrailers, FLast: THttp2Headers;
    FSentHeaders, FEnding, FTrailing, FGotEnd: Boolean;
    FQueue: array of string;        { written, from FHead on; of the first, from FOff on }
    FHead, FCount, FOff: Integer;
    FQueued: Int64;
    FTell: Boolean;                 { OnSent is due once the queue is empty }
    FOver: Boolean;
    FErrorCode: Cardinal;
    FByPeer: Boolean;
    function Push(Max: Integer): Boolean;
    procedure Queue(const Data: string);
    procedure Break_(Code: Cardinal; ByPeer: Boolean);
  public
    { the program's: anything to keep with the request (it frees it) }
    Obj: TObject;
    function Header(const Name: string): string;
    procedure SendHeaders(Status: Integer; const Headers: array of THttp2Header;
                          EndStream: Boolean = false);
    { all of Data goes out as the peer makes room; Queued: the bytes that
      wait for that }
    procedure Write(const Data: string; EndStream: Boolean = false);
    procedure SendTrailers(const Headers: array of THttp2Header);
    { gives it up, and what was not sent yet }
    procedure Cancel(Code: Cardinal = H2Cancel);
    property Id: Integer read FId;
    property Headers: THttp2Headers read FHeaders;
    { what came after the body (from OnEnd on) }
    property Trailers: THttp2Headers read FTrailers;
    property Queued: Int64 read FQueued;
    property Connection: THttp2LoopConn read FConn;
    { it was cancelled, by the peer or here, or its connection ended }
    property Failed: Boolean read FOver;
    property ErrorCode: Cardinal read FErrorCode;
    property ByPeer: Boolean read FByPeer;
  end;

  THttp2LoopProc = reference to procedure(S: THttp2LoopStream);
  THttp2LoopData = reference to procedure(S: THttp2LoopStream; const Data: string);

  { any of them may be nil }
  THttp2LoopEvents = record
    OnHeaders: THttp2LoopProc;      { a new request }
    OnData: THttp2LoopData;         { some of its body: used when this returns }
    OnEnd: THttp2LoopProc;          { all of it came }
    OnSent: THttp2LoopProc;         { all that was written went out: room for more }
    OnClose: THttp2LoopProc;        { it is over; S is freed after this }
  end;

  { HTTP/2 on one connection of a netloop server: give it what OnData and
    OnClose are called with, then free it (Http2ServeLoop does this). }
  THttp2LoopConn = class
  private
    FConn: TLoopConn;
    FEngine: THttp2Engine;
    FEvents: THttp2LoopEvents;
    FStreams: array of THttp2LoopStream;
    FCount, FTurn: Integer;
    FDead: array of THttp2LoopStream;   { over, freed when no caller can hold them }
    FBusy: Boolean;
    function Find(Id: Integer): THttp2LoopStream;
    procedure Handle(const E: THttp2Event);
    procedure Push;
    function Tell: Boolean;
    function Reap: Boolean;
    procedure Bury;
    procedure Settle;
  public
    constructor Create(C: TLoopConn; const Events: THttp2LoopEvents;
                       const Settings: THttp2Settings);
    destructor Destroy; override;
    procedure Data;
    procedure Closed;
    { takes no new requests; closes after those under way }
    procedure Shutdown;
    property Conn: TLoopConn read FConn;
    property Active: Integer read FCount;
  end;

{ Serve on a netloop server (installs its OnOpen, OnData and OnClose; then
  Run it), without TLS or with it ('h2' in TlsConfig.AlpnProtocols), with
  Http2Settings; the timeouts are the server's (IdleTimeoutMs). }
procedure Http2ServeLoop(Server: TNetLoopServer; const Events: THttp2LoopEvents);
procedure Http2ServeTlsLoop(Server: TNetLoopServer; TlsConfig: TTlsServerConfig;
                            const Events: THttp2LoopEvents);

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
  { the symbols in the order of their codes; EOS would be the next, the last }
  HuffSym: array[0..Eos - 1] of Byte = (
     48,  49,  50,  97,  99, 101, 105, 111, 115, 116,  32,  37,  45,  46,  47,  51,  52,  53,
     54,  55,  56,  57,  61,  65,  95,  98, 100, 102, 103, 104, 108, 109, 110, 112, 114, 117,
     58,  66,  67,  68,  69,  70,  71,  72,  73,  74,  75,  76,  77,  78,  79,  80,  81,  82,
     83,  84,  85,  86,  87,  89, 106, 107, 113, 118, 119, 120, 121, 122,  38,  42,  44,  59,
     88,  90,  33,  34,  40,  41,  63,  39,  43, 124,  35,  62,   0,  36,  64,  91,  93, 126,
     94, 125,  60,  96, 123,  92, 195, 208, 128, 130, 131, 162, 184, 194, 224, 226, 153, 161,
    167, 172, 176, 177, 179, 209, 216, 217, 227, 229, 230, 129, 132, 133, 134, 136, 146, 154,
    156, 160, 163, 164, 169, 170, 173, 178, 181, 185, 186, 187, 189, 190, 196, 198, 228, 232,
    233,   1, 135, 137, 138, 139, 140, 141, 143, 147, 149, 150, 151, 152, 155, 157, 158, 165,
    166, 168, 174, 175, 180, 182, 183, 188, 191, 197, 231, 239,   9, 142, 144, 145, 148, 159,
    171, 206, 215, 225, 236, 237, 199, 207, 234, 235, 192, 193, 200, 201, 202, 205, 210, 213,
    218, 219, 238, 240, 242, 243, 255, 203, 204, 211, 212, 214, 221, 222, 223, 241, 244, 245,
    246, 247, 248, 250, 251, 252, 253, 254,   2,   3,   4,   5,   6,   7,   8,  11,  12,  14,
     15,  16,  17,  18,  19,  20,  21,  23,  24,  25,  26,  27,  28,  29,  30,  31, 127, 220,
    249,  10,  13,  22
  );
  { the code that starts these 8 bits, if it has 8 or fewer: its length less 5
    (two bits) * 256 + its symbol. All below LongCodes do. }
  Quick: array[0..255] of Word = (
     48,  48,  48,  48,  48,  48,  48,  48,  49,  49,  49,  49,  49,  49,  49,  49,  50,  50,
     50,  50,  50,  50,  50,  50,  97,  97,  97,  97,  97,  97,  97,  97,  99,  99,  99,  99,
     99,  99,  99,  99, 101, 101, 101, 101, 101, 101, 101, 101, 105, 105, 105, 105, 105, 105,
    105, 105, 111, 111, 111, 111, 111, 111, 111, 111, 115, 115, 115, 115, 115, 115, 115, 115,
    116, 116, 116, 116, 116, 116, 116, 116, 288, 288, 288, 288, 293, 293, 293, 293, 301, 301,
    301, 301, 302, 302, 302, 302, 303, 303, 303, 303, 307, 307, 307, 307, 308, 308, 308, 308,
    309, 309, 309, 309, 310, 310, 310, 310, 311, 311, 311, 311, 312, 312, 312, 312, 313, 313,
    313, 313, 317, 317, 317, 317, 321, 321, 321, 321, 351, 351, 351, 351, 354, 354, 354, 354,
    356, 356, 356, 356, 358, 358, 358, 358, 359, 359, 359, 359, 360, 360, 360, 360, 364, 364,
    364, 364, 365, 365, 365, 365, 366, 366, 366, 366, 368, 368, 368, 368, 370, 370, 370, 370,
    373, 373, 373, 373, 570, 570, 578, 578, 579, 579, 580, 580, 581, 581, 582, 582, 583, 583,
    584, 584, 585, 585, 586, 586, 587, 587, 588, 588, 589, 589, 590, 590, 591, 591, 592, 592,
    593, 593, 594, 594, 595, 595, 596, 596, 597, 597, 598, 598, 599, 599, 601, 601, 618, 618,
    619, 619, 625, 625, 630, 630, 631, 631, 632, 632, 633, 633, 634, 634, 806, 810, 812, 827,
    856, 858,   0,   0
  );
  LongCodes = $FE000000;       { from here the 32 bits start a longer code }

{ The code that starts these 32 bits, one of more than 8 bits: its length, and
  the place of its symbol in HuffSym (Eos: of EOS). As ranges, not tables,
  whose contents p3 verify does not know; and each leaves at once, so that the
  solver has one at a time to look at (z3 4.8.12 gave up on all together). }
function LongCode(Window: Cardinal; out Place: Integer): Integer;
  requires Window >= LongCodes;
  ensures (Result >= 10) and (Result <= 30);
  ensures (Place >= 74) and (Place <= Eos);
  modifies nothing;
begin
  case Window of
    $FE000000..$FF3FFFFF: begin Place := 74 + Integer((Window - $FE000000) shr 22); exit(10); end;
    $FF400000..$FF9FFFFF: begin Place := 79 + Integer((Window - $FF400000) shr 21); exit(11); end;
    $FFA00000..$FFBFFFFF: begin Place := 82 + Integer((Window - $FFA00000) shr 20); exit(12); end;
    $FFC00000..$FFEFFFFF: begin Place := 84 + Integer((Window - $FFC00000) shr 19); exit(13); end;
    $FFF00000..$FFF7FFFF: begin Place := 90 + Integer((Window - $FFF00000) shr 18); exit(14); end;
    $FFF80000..$FFFDFFFF: begin Place := 92 + Integer((Window - $FFF80000) shr 17); exit(15); end;
    $FFFE0000..$FFFE5FFF: begin Place := 95 + Integer((Window - $FFFE0000) shr 13); exit(19); end;
    $FFFE6000..$FFFEDFFF: begin Place := 98 + Integer((Window - $FFFE6000) shr 12); exit(20); end;
    $FFFEE000..$FFFF47FF: begin Place := 106 + Integer((Window - $FFFEE000) shr 11); exit(21); end;
    $FFFF4800..$FFFFAFFF: begin Place := 119 + Integer((Window - $FFFF4800) shr 10); exit(22); end;
    $FFFFB000..$FFFFE9FF: begin Place := 145 + Integer((Window - $FFFFB000) shr 9); exit(23); end;
    $FFFFEA00..$FFFFF5FF: begin Place := 174 + Integer((Window - $FFFFEA00) shr 8); exit(24); end;
    $FFFFF600..$FFFFF7FF: begin Place := 186 + Integer((Window - $FFFFF600) shr 7); exit(25); end;
    $FFFFF800..$FFFFFBBF: begin Place := 190 + Integer((Window - $FFFFF800) shr 6); exit(26); end;
    $FFFFFBC0..$FFFFFE1F: begin Place := 205 + Integer((Window - $FFFFFBC0) shr 5); exit(27); end;
    $FFFFFE20..$FFFFFFEF: begin Place := 224 + Integer((Window - $FFFFFE20) shr 4); exit(28); end;
  end;
  Place := 253 + Integer((Window - $FFFFFFF0) shr 2);
  Result := 30;
end;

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

{ a number of N ones }
function Ones(N: Integer): QWord;
  requires (N >= 0) and (N <= 63);
  modifies nothing;
begin
  Result := (QWord(1) shl N) - 1;
end;

function HpackHuffmanDecode(const S: string; From, Len: Integer; out R: string): Boolean;
  requires Length(S) < MaxInt;
  ensures Result implies (Int64(Length(R)) * 5 <= Int64(Len) * 8);
  modifies nothing;
var
  p, stop, have, n, q, bits, at, place: Integer;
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
    { every symbol took 5 bits or more of those read }
    invariant (p >= From) and (p <= stop) and (have >= 0) and (have <= 39) and (n >= 0);
    invariant Int64(n) * 5 + have <= (Int64(p) - From) * 8;
    invariant Length(R) = Len * 8 div 5;
    decreases Int64(Len) * 8 - n;
    while (have < 32) and (p < stop) do
    begin
      invariant (p >= From) and (p <= stop) and (have >= 0) and (have <= 39);
      invariant Int64(n) * 5 + have <= (Int64(p) - From) * 8;
      decreases stop - p;
      acc := (acc shl 8) or QWord(Ord(S[p]));
      have := have + 8;
      p := p + 1;
    end;
    if have = 0 then
      break;
    if have >= 32 then
      window := Cardinal((acc shr (have - 32)) and $FFFFFFFF)
    else
      window := Cardinal(((acc shl (32 - have)) or Ones(32 - have)) and $FFFFFFFF);
    if window < LongCodes then
    begin
      q := Quick[window shr 24];
      bits := 5 + ((q shr 8) and 3);
      at := q and 255;
    end
    else
    begin
      bits := LongCode(window, place);
      if place = Eos then
        at := Eos
      else
        at := HuffSym[place];
    end;
    if bits > have then
    begin
      { the end: at most 7 bits of padding, all ones }
      if (have > 7) or (acc <> Ones(have)) then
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
    acc := acc and Ones(have);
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
  requires FTable <> nil;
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
  Result.IdleTimeoutMs := 60000;
  Result.StallTimeoutMs := 30000;
end;

{ ---- the arithmetic of flow control ----
  What changes a window is here, on plain numbers, so that p3 verify can
  follow it; that the engine keeps to what is required here is not proved. Two
  things hold of every window, before and after each of these. One we may send
  into (Start: what the peer gives a new stream; it can change that, and then
  a window may be less than nothing):
    Start - MaxWindow <= Window <= MaxWindow
  One we receive into (Unreturned: used, and not announced yet):
    Window >= 0, Unreturned >= 0 and Window + Unreturned <= Size }

{ how much both windows let us send now }
function WindowRoom(Stream, Connection: Int64): Int64;
  ensures Result >= 0;
  ensures (Result > 0) implies ((Result <= Stream) and (Result <= Connection));
  ensures ((Stream > 0) and (Connection > 0)) implies
    ((Result = Stream) or (Result = Connection));
  modifies nothing;
begin
  Result := Stream;
  if Result > Connection then
    Result := Connection;
  if Result < 0 then
    Result := 0;
end;

{ how much of the Left bytes goes into the next DATA frame }
function WindowPiece(Left: Integer; Room, MaxFrame: Int64): Integer;
  requires (Left > 0) and (Room > 0) and (MaxFrame > 0);
  ensures (Result > 0) and (Result <= Left) and (Result <= Room) and (Result <= MaxFrame);
  modifies nothing;
begin
  Result := Left;
  if Result > Room then
    Result := Integer(Room);
  if Result > MaxFrame then
    Result := Integer(MaxFrame);
end;

{ N bytes were sent, or came: never more than the window has }
procedure WindowSpend(var Window: Int64; N: Integer);
  requires (N >= 0) and (N <= Window);
  ensures (Window = old(Window) - N) and (Window >= 0);
  modifies nothing;
begin
  Window := Window - N;
end;

{ the peer gives N more; False, and nothing changes, if that is over what a
  window may be }
function WindowWiden(var Window: Int64; N: Integer): Boolean;
  requires (N >= 0) and (Window >= -MaxWindow) and (Window <= MaxWindow);
  ensures Result = (old(Window) + N <= MaxWindow);
  ensures Result implies (Window = old(Window) + N);
  ensures not Result implies (Window = old(Window));
  modifies nothing;
begin
  Result := Window + N <= MaxWindow;
  if Result then
    Window := Window + N;
end;

{ the peer gives a new stream NewStart, no more OldStart, which changes the
  windows of the open ones as much; False, and nothing changes, if that is
  over what a window may be }
function WindowRestart(var Window: Int64; OldStart, NewStart: Int64): Boolean;
  requires (OldStart >= 0) and (OldStart <= MaxWindow);
  requires (NewStart >= 0) and (NewStart <= MaxWindow);
  requires (Window >= OldStart - MaxWindow) and (Window <= MaxWindow);
  ensures Result = (old(Window) + NewStart - OldStart <= MaxWindow);
  ensures Result implies ((Window = old(Window) + NewStart - OldStart) and
    (Window >= NewStart - MaxWindow));
  ensures not Result implies (Window = old(Window));
  modifies nothing;
begin
  Result := Window + (NewStart - OldStart) <= MaxWindow;
  if Result then
    Window := Window + (NewStart - OldStart);
end;

{ N bytes more were used. How many to give back to the peer now, in a
  WINDOW_UPDATE; 0: not worth a frame yet, they are kept in Unreturned. More
  than ever came are not counted. When all was used, more than half of the
  window is open, so a peer cannot wait for ever. }
function WindowReturn(var Window: Int64; var Unreturned: Integer; N, Size: Integer): Integer;
  requires (Size >= 2) and (N >= 0) and (Window >= 0) and (Unreturned >= 0);
  requires (Window <= Size) and (Window + Unreturned <= Size);
  ensures (Result >= 0) and (Window = old(Window) + Result);
  ensures (Unreturned >= 0) and (Window + Unreturned <= Size);
  ensures (old(Window) + old(Unreturned) + N <= Size) implies
    (Window + Unreturned = old(Window) + old(Unreturned) + N);
  ensures (old(Window) + old(Unreturned) + N >= Size) implies
    (Window + Unreturned = Size);
  ensures (Window + Unreturned = Size) implies (Window > Size div 2);
  modifies nothing;
var
  most: Integer;
begin
  most := Integer(Size - Window - Unreturned);
  if N < most then
    most := N;
  Unreturned := Unreturned + most;
  Result := 0;
  if Unreturned >= Size div 2 then
  begin
    Result := Unreturned;
    Window := Window + Unreturned;
    Unreturned := 0;
  end;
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
  requires S <> nil;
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
var
  back: Integer;
begin
  back := WindowReturn(FRecvWindow, FUnreturned, N, FLocal.ConnectionWindow);
  if back > 0 then
    Frame(FrWindowUpdate, 0, 0, PutU32(Cardinal(back)));
end;

procedure THttp2Engine.Consumed(Id, N: Integer);
var
  s: THttp2EngineStream;
  back: Integer;
begin
  s := Find(Id);
  if (s = nil) or s.FRemoteDone or FFailed or (N <= 0) then
    exit;
  back := WindowReturn(s.FRecvWindow, s.FUnreturned, N, FLocal.StreamWindow);
  if back > 0 then
    Frame(FrWindowUpdate, 0, Id, PutU32(Cardinal(back)));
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
  WindowSpend(FRecvWindow, Length(P));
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
  WindowSpend(s.FRecvWindow, Length(P));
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
                if not WindowRestart(s.FSendWindow, v - delta, v) then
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
    if not WindowWiden(FSendWindow, n) then
    begin
      Fail(H2FlowControlError, 'the connection''s window over 2^31-1');
      exit;
    end;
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
    if not WindowWiden(s.FSendWindow, n) then
    begin
      StreamError(Id, H2FlowControlError);
      exit;
    end;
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
  Result := Usable and (FActive < FPeerStreams);
end;

function THttp2Engine.Usable: Boolean;
begin
  Result := not FServer and not FFailed and not FGoAwayGot and not FGoAwaySent and
            (FNextId <= MaxWindow - 2);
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

function THttp2Engine.Sending(Id: Integer): Boolean;
var
  s: THttp2EngineStream;
begin
  s := Find(Id);
  Result := (s <> nil) and not s.FLocalDone;
end;

function THttp2Engine.Room(Id: Integer): Int64;
var
  s: THttp2EngineStream;
begin
  s := Find(Id);
  if (s = nil) or FFailed then
    exit(0);
  Result := WindowRoom(s.FSendWindow, FSendWindow);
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
    n := WindowPiece(left, room_, FPeerFrame);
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
    WindowSpend(s.FSendWindow, n);
    WindowSpend(FSendWindow, n);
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

{ ---- connections ---- }

function pas_mutex_new: Pointer; cdecl; external name '__pas_mutex_new';
procedure pas_mutex_free(m: Pointer); cdecl; external name '__pas_mutex_free';
procedure pas_mutex_lock(m: Pointer); cdecl; external name '__pas_mutex_lock';
procedure pas_mutex_unlock(m: Pointer); cdecl; external name '__pas_mutex_unlock';
function pas_waitq_new: Pointer; cdecl; external name '__pas_waitq_new';
procedure pas_waitq_free(q: Pointer); cdecl; external name '__pas_waitq_free';
procedure pas_waitq_wait(q, m: Pointer); cdecl; external name '__pas_waitq_wait';
{ at most ms milliseconds (0: any time): 0 if they passed }
function pas_waitq_wait_for(q, m: Pointer; ms: LongInt): LongInt; cdecl; external name '__pas_waitq_wait_for';
procedure pas_waitq_signal(q: Pointer); cdecl; external name '__pas_waitq_signal';
procedure pas_waitq_broadcast(q: Pointer); cdecl; external name '__pas_waitq_broadcast';
{ between the two, this task starts others that do not observe its token }
function pas_token_hide: Pointer; cdecl; external name '__pas_token_hide';
procedure pas_token_unhide(k: Pointer); cdecl; external name '__pas_token_unhide';

const
  { output not sent yet over which Write waits, and how much of one stream
    goes in before the others have their turn }
  MaxQueued = 256 * 1024;
  WriteSlice = 64 * 1024;
  ReadSize = 65536;
  { how long this end, done, waits for the peer to close }
  LingerMs = 2000;

procedure Http2Dropped(E: Exception);
begin
  { a connection that broke: its streams know }
end;

{ ---- a stream ---- }

{ (the connection's lock is held in these five) }

function THttp2Stream.Unread: Integer;
begin
  Result := Length(FReading) - FRead + FArrived.Count;
end;

{ it is over, too early }
procedure THttp2Stream.Break_(Code: Cardinal; ByPeer: Boolean; const Reason: string);
begin
  if FBroken then
    exit;
  FBroken := true;
  FErrorCode := Code;
  FByPeer := ByPeer;
  FReason := Reason;
  pas_waitq_broadcast(FWake);
  pas_waitq_broadcast(FConn.FDrained);   { (its Write may wait in these) }
  pas_waitq_broadcast(FConn.FWindow);
  FToken.Cancel;
end;

procedure THttp2Stream.Check;
var
  e: EHttp2StreamError;
begin
  if not FBroken then
    exit;
  e := EHttp2StreamError.Create('nethttp2: ' + FReason);
  e.ErrorCode := FErrorCode;
  e.ByPeer := FByPeer;
  e.Lost := FLost;
  raise e;
end;

{ the ms from Now until At: 0 when that is over, MaxInt when it is more }
function MsUntil(At, Now: Int64): Integer;
  ensures (Result >= 0) and ((Result = 0) = (At <= Now));
  modifies nothing;
begin
  if At <= Now then
    Result := 0
  else if (Now < 0) or (At - Now > MaxInt) then
    Result := MaxInt
  else
    Result := Integer(At - Now);
end;

{ (the lock is given up meanwhile) }
procedure THttp2Stream.WaitFor(Queue: Pointer);
  requires FConn <> nil;
var
  conn: THttp2Connection;
  ms, left: Integer;
begin
  conn := FConn;
  ms := TimeoutMs;
  if DeadlineAt <> 0 then
  begin
    left := MsUntil(DeadlineAt, GetTickCount64);
    if left = 0 then
      raise EHttp2Timeout.Create('nethttp2: the time for it is over');
    if (ms = 0) or (left < ms) then
      ms := left;
  end;
  try
    if pas_waitq_wait_for(Queue, conn.FLock, ms) <> 0 then
      exit;
  except
    { a handler's token is cancelled with its stream: say that }
    on E: EOperationCancelled do
    begin
      Check;
      raise;
    end;
  end;
  if (DeadlineAt <> 0) and (GetTickCount64 >= DeadlineAt) then
    raise EHttp2Timeout.Create('nethttp2: the time for it is over');
  raise EHttp2Timeout.Create('nethttp2: nothing happened for ' + IntToStr(ms) + ' ms');
end;

{ out of its connection, and cancelled with Code if it is not over }
procedure THttp2Stream.Finish(Code: Cardinal);
begin
  FArrived.Clear;
  FReading := '';
  FRead := 0;
  FConn.FEngine.Reset(FId, Code);        { (nothing if it is over) }
  FConn.Remove(Self);
  FConn.Settle;
end;

destructor THttp2Stream.Destroy;
begin
  if FConn <> nil then
  begin
    FConn.Lock;
    Finish(H2Cancel);
    FConn.Unlock;
    FConn.Release;
  end;
  if FWake <> nil then
    pas_waitq_free(FWake);
  inherited Destroy;
end;

function THttp2Stream.Headers: THttp2Headers;
begin
  FConn.Lock;
  try
    while not FGotHeaders do
    begin
      Check;
      WaitFor(FWake);
    end;
    Result := FHeaders;
  finally
    FConn.Unlock;
  end;
end;

function THttp2Stream.Header(const Name: string): string;
begin
  Result := Http2Value(Headers, Name);
end;

function THttp2Stream.Status: Integer;
begin
  Result := ParseStatus(Http2Value(Headers, ':status'));
end;

function THttp2Stream.Read(Max: Integer): string;
var
  n: Integer;
begin
  Result := '';
  if Max <= 0 then
    exit;
  FConn.Lock;
  try
    while Unread = 0 do
    begin
      if FEnd then
        exit;
      Check;
      WaitFor(FWake);
    end;
    if FReading = '' then
      FReading := FArrived.Take;
    n := Length(FReading) - FRead;
    if n > Max then
      n := Max;
    if n = Length(FReading) then
      Result := FReading
    else
      Result := Copy(FReading, FRead + 1, n);
    FRead := FRead + n;
    if FRead = Length(FReading) then
    begin
      FReading := '';
      FRead := 0;
    end;
    FConn.FEngine.Consumed(FId, n);
    FConn.Settle;
  finally
    FConn.Unlock;
  end;
end;

function THttp2Stream.ReadAll(Max: Integer): string;
var
  all: THttp2Buffer;
  s: string;
begin
  all.Clear;
  s := Read;
  while s <> '' do
  begin
    if Length(s) > Max - all.Count then
      raise EHttp2Error.Create('nethttp2: a body over ' + IntToStr(Max) + ' bytes');
    all.Add(s);
    s := Read;
  end;
  Result := all.Take;
end;

procedure THttp2Stream.Send(const Headers: array of THttp2Header; EndStream: Boolean);
begin
  FConn.Lock;
  try
    Check;
    if FConn.FEngine.SendHeaders(FId, Headers, EndStream) then
    begin
      FSentHeaders := true;
      if EndStream then
        FSentEnd := true;
    end;
    FConn.Settle;
  finally
    FConn.Unlock;
  end;
end;

procedure THttp2Stream.SendHeaders(Status: Integer; const Headers: array of THttp2Header;
                                   EndStream: Boolean);
var
  all: THttp2Headers;
  i: Integer;
begin
  if FSentHeaders then
    raise EHttp2Error.Create('nethttp2: the answer''s headers were sent already');
  if (Status < 200) or (Status > 999) then
    raise EHttp2Error.Create('nethttp2: the status ' + IntToStr(Status));
  SetLength(all, Length(Headers) + 1);
  all[0] := Http2Header(':status', IntToStr(Status));
  for i := 0 to High(Headers) do
    all[i + 1] := Headers[i];
  Send(all, EndStream);
end;

procedure THttp2Stream.SendTrailers(const Headers: array of THttp2Header);
begin
  if not FSentHeaders then
    raise EHttp2Error.Create('nethttp2: trailers before the headers');
  Send(Headers, true);
end;

procedure THttp2Stream.Write(const Data: string; EndStream: Boolean);
var
  p, n: Integer;
begin
  p := 1;
  FConn.Lock;
  try
    while true do
    begin
      Check;
      if FConn.FEngine.OutputSize >= MaxQueued then
      begin
        WaitFor(FConn.FDrained);
        continue;
      end;
      n := FConn.FEngine.SendData(FId, Data, p, EndStream, WriteSlice);
      if n < 0 then
        raise EHttp2Error.Create('nethttp2: writing to a stream that is over');
      p := p + n;
      FConn.Settle;
      if p > Length(Data) then
        break;
      if n = 0 then
        { no room }
        if FConn.FEngine.ConnectionRoom <= 0 then
          WaitFor(FConn.FWindow)
        else
        begin
          FConn.NextWriter;    { (there is for others) }
          WaitFor(FWake);
        end;
    end;
    if EndStream then
      FSentEnd := true;
  finally
    { (however this ends: it may have been the one that was woken) }
    FConn.NextWriter;
    FConn.Unlock;
  end;
end;

procedure THttp2Stream.Cancel(Code: Cardinal);
begin
  FConn.Lock;
  FConn.FEngine.Reset(FId, Code);
  if not (FEnd and FSentEnd) then
    Break_(Code, false, 'cancelled here: ' + Http2ErrorName(Code));
  FConn.Settle;
  FConn.Unlock;
end;

{ ---- a connection ---- }

constructor THttp2Connection.Create(Sock: TSocket; Tls: TTlsStream; IsClient: Boolean;
                                    const Settings: THttp2Settings);
begin
  inherited Create;
  FSock := Sock;
  FTls := Tls;
  FClient := IsClient;
  FSettings := Settings;
  FEngine := THttp2Engine.Create(not IsClient, Settings);
  FLock := pas_mutex_new;
  FWork := pas_waitq_new;
  FDrained := pas_waitq_new;
  FWindow := pas_waitq_new;
  FRoom := pas_waitq_new;
  FStop := TCancelToken.Create;
  FStopWriter := TCancelToken.Create;
  FHeard := GetTickCount64;
  FRefs := 2;                  { Run and Writer }
  { (this unit closes the socket, when both are done with it) }
  if Tls <> nil then
    Tls.OwnsSocket := false;
end;

destructor THttp2Connection.Destroy;
begin
  FTls.Free;
  FTlsConfig.Free;
  FKeep.Free;
  FEngine.Free;
  pas_waitq_free(FWork);
  pas_waitq_free(FDrained);
  pas_waitq_free(FWindow);
  pas_waitq_free(FRoom);
  pas_mutex_free(FLock);
  inherited Destroy;
end;

procedure THttp2Connection.Lock;
begin
  pas_mutex_lock(FLock);
end;

procedure THttp2Connection.Unlock;
begin
  pas_mutex_unlock(FLock);
end;

{ gives one reference back (without the lock) }
procedure THttp2Connection.Release;
var
  last: Boolean;
begin
  Lock;
  FRefs := FRefs - 1;
  last := FRefs = 0;
  Unlock;
  if last then
    Free;
end;

{ the reader, or the writer (each once), needs the socket no more: the
  second of them closes it }
procedure THttp2Connection.ReleaseSocket;
var
  last: Boolean;
begin
  Lock;
  last := FOneLeft;
  FOneLeft := true;
  Unlock;
  if last then
    NetClose(FSock);
end;

{ (the lock is held in the next five) }

{ what is under way may end now, and nothing new comes }
function THttp2Connection.Finishing: Boolean;
  requires FEngine <> nil;
begin
  Result := FReaderGone or FClosing or FEngine.Failed or
            (FEngine.GoAwaySent and (FEngine.Active = 0));
end;

{ after the engine was used: wakes whom it concerns }
procedure THttp2Connection.Settle;
begin
  if (FEngine.OutputSize > 0) or Finishing then
    pas_waitq_broadcast(FWork);
  if FClient and FEngine.CanOpen then
    pas_waitq_broadcast(FRoom);
end;

function THttp2Connection.Find(Id: Integer): THttp2Stream;
begin
  Result := FStreams[(Id shr 1) and High(FStreams)];
  while (Result <> nil) and (Result.FId <> Id) do
    Result := Result.FNext;
end;

function THttp2Connection.AddStream(Id: Integer): THttp2Stream;
var
  b: Integer;
begin
  b := (Id shr 1) and High(FStreams);
  Result := THttp2Stream.Create;
  Result.FConn := Self;
  Result.FId := Id;
  Result.FWake := pas_waitq_new;
  Result.FToken := TCancelToken.Create;
  Result.FNext := FStreams[b];
  FStreams[b] := Result;
  FRefs := FRefs + 1;
end;

procedure THttp2Connection.Remove(Stream: THttp2Stream);
  requires Stream <> nil;
var
  b: Integer;
  s: THttp2Stream;
begin
  b := (Stream.FId shr 1) and High(FStreams);
  if FStreams[b] = Stream then
    FStreams[b] := Stream.FNext
  else
  begin
    s := FStreams[b];
    while (s <> nil) and (s.FNext <> Stream) do
      s := s.FNext;
    if s <> nil then
      s.FNext := Stream.FNext;
  end;
end;

{ wakes a writer that can go on, if there may be one }
procedure THttp2Connection.NextWriter;
begin
  if FEngine.OutputSize < MaxQueued then
    pas_waitq_signal(FDrained);
  if FEngine.ConnectionRoom > 0 then
    pas_waitq_signal(FWindow);
end;

procedure THttp2Connection.WakeStreams;
var
  i: Integer;
  s: THttp2Stream;
begin
  for i := 0 to High(FStreams) do
  begin
    s := FStreams[i];
    while s <> nil do
    begin
      pas_waitq_broadcast(s.FWake);
      s := s.FNext;
    end;
  end;
end;

{ those that are not over }
procedure THttp2Connection.BreakStreams(Code: Cardinal; ByPeer, Lost: Boolean);
var
  i: Integer;
  s: THttp2Stream;
begin
  for i := 0 to High(FStreams) do
  begin
    s := FStreams[i];
    while s <> nil do
    begin
      if not (s.FEnd and s.FSentEnd) then
      begin
        if not s.FBroken then
          s.FLost := Lost;
        s.Break_(Code, ByPeer, FReason);
      end;
      s := s.FNext;
    end;
  end;
end;

{ what the engine has to say; Fresh: the requests to be handled }
procedure THttp2Connection.Events(var Fresh: THttp2Streams);
var
  e: THttp2Event;
  s: THttp2Stream;
begin
  while FEngine.NextEvent(e) do
  begin
    s := Find(e.StreamId);
    case e.Kind of
      heHeaders:
        begin
          if (s = nil) and not FClient then
          begin
            { streams the client gave up count until their handlers return }
            if FHandlers >= FSettings.MaxConcurrentStreams * 2 + 16 then
            begin
              FEngine.Reset(e.StreamId, H2RefusedStream);
              continue;
            end;
            s := AddStream(e.StreamId);
            FHandlers := FHandlers + 1;
            SetLength(Fresh, Length(Fresh) + 1);
            Fresh[High(Fresh)] := s;
          end;
          if s = nil then
            continue;
          if e.Trailers then
            s.FTrailers := e.Headers
          else if FClient and (ParseStatus(Http2Value(e.Headers, ':status')) < 200) then
            continue                   { interim: the answer is still to come }
          else
          begin
            s.FHeaders := e.Headers;
            s.FGotHeaders := true;
          end;
          s.FEnd := e.EndStream;
          pas_waitq_broadcast(s.FWake);
        end;
      heData:
        if s <> nil then
        begin
          s.FArrived.Add(e.Data);
          s.FEnd := e.EndStream;
          pas_waitq_broadcast(s.FWake);
        end;
      heReset:
        if s <> nil then
          if e.ByPeer then
            s.Break_(e.ErrorCode, true, 'the peer cancelled the stream: ' +
                     Http2ErrorName(e.ErrorCode))
          else
            s.Break_(e.ErrorCode, false, 'the peer broke the protocol on the stream: ' +
                     Http2ErrorName(e.ErrorCode));
      heWindow:
        if s <> nil then
          pas_waitq_broadcast(s.FWake)
        else if e.StreamId = 0 then
        begin
          if FEngine.PeerStreamWindow <> FPeerWindow then
          begin
            { SETTINGS: more room on every stream, perhaps }
            FPeerWindow := FEngine.PeerStreamWindow;
            WakeStreams;
          end;
          NextWriter;
        end;
      heGoAway:
        begin
          FReason := 'the peer takes no more requests (' + Http2ErrorName(e.ErrorCode) + ')';
          pas_waitq_broadcast(FRoom);
        end;
      hePong: ;                        { (that it came is all) }
      heFailed:
        begin
          FReason := 'the connection failed: ' + e.Data;
          BreakStreams(e.ErrorCode, false, true);
          pas_waitq_broadcast(FRoom);
        end;
    end;
  end;
end;

procedure THttp2Connection.Received(const Bytes: string);
var
  fresh: THttp2Streams;
  i: Integer;
begin
  fresh := nil;
  Lock;
  try
    FHeard := GetTickCount64;
    FPinged := false;
    FEngine.Receive(Bytes);
    Events(fresh);
    Settle;
  finally
    Unlock;
  end;
  { each runs here until it first waits }
  for i := 0 to High(fresh) do
    detached(Http2Dropped) Handle(fresh[i]);
end;

{ nothing came for a while: whether to go on waiting }
function THttp2Connection.StillAlive: Boolean;
var
  now: Int64;
begin
  now := GetTickCount64;
  Lock;
  Result := true;
  if (FSettings.StallTimeoutMs > 0) and (FSendingSince <> 0) and
     (now - FSendingSince >= FSettings.StallTimeoutMs) then
  begin
    FReason := 'the peer does not read';
    Result := false;
  end
  else if not FEngine.Ready or FPinged then
  begin
    FReason := 'the peer does not answer';
    Result := false;
  end
  else if FEngine.Active > 0 then
  begin
    FPinged := true;
    FEngine.Ping('p3-alive');
    Settle;
  end
  else if not FClient then
  begin
    FEngine.GoAway(H2NoError, 'idle');
    Settle;
  end;
  Unlock;
end;

{ until the peer closes (or the reader's token is cancelled) }
procedure THttp2Connection.ReadLoop;
var
  buf: string;
  n, patience: Integer;
begin
  while true do
  begin
    if (FTls = nil) or (FTls.Engine.PeekPlaintextCount = 0) then
    begin
      Lock;
      if not FEngine.Ready or FPinged or (FSendingSince <> 0) then
        patience := FSettings.StallTimeoutMs
      else
        patience := FSettings.IdleTimeoutMs;
      Unlock;
      if (NetWaitFdUntil(FSock, true, false, patience) and NW_TIMEOUT) <> 0 then
      begin
        if not StillAlive then
          exit;
        continue;
      end;
    end;
    SetLength(buf, ReadSize);
    unsafe
      if FTls <> nil then
        n := FTls.ReadInto(@buf[1], ReadSize)
      else
        n := NetReadIntoDirect(FSock, @buf[1], ReadSize);
    end;
    if n <= 0 then
      exit;
    SetLength(buf, n);
    Received(buf);
    buf := '';
  end;
end;

procedure THttp2Connection.SendOut(const Bytes: string);
begin
  if FTls <> nil then
    FTls.WriteAll(Bytes)
  else
    unsafe
      NetSendPtrDirect(FSock, @Bytes[1], Length(Bytes));
    end;
end;

{ sends what the engine has, until there will be no more }
procedure THttp2Connection.WriteLoop;
var
  s: string;
  over: Boolean;
  since: Int64;
begin
  Lock;
  try
    while true do
    begin
      while (FEngine.OutputSize = 0) and not Finishing do
        pas_waitq_wait(FWork, FLock);
      if FEngine.OutputSize = 0 then
        break;
      s := FEngine.TakeOutput;
      FSendingSince := GetTickCount64;
      Unlock;
      try
        SendOut(s);
      finally
        Lock;
        FSendingSince := 0;
      end;
      s := '';
      NextWriter;
    end;
    over := FReaderGone;
  finally
    Unlock;
  end;
  if FTls <> nil then
    FTls.CloseNotify;
  NetShutdownWrite(FSock);
  if over then
    exit;
  { closing with bytes of the peer's unread would lose what was just sent:
    the reader goes on to the end of them }
  Lock;
  try
    if not FReaderGone then
    begin
      since := GetTickCount64;
      while not FReaderGone and (GetTickCount64 - since < LingerMs) do
        pas_waitq_wait_for(FWork, FLock, LingerMs);
    end;
  finally
    Unlock;
  end;
end;

function THttp2Connection.Writer: async;
begin
  try
    scope FStopWriter
      WriteLoop;
    end;
  except
    { the connection is broken, or was cancelled: the reader ends too }
  end;
  FStop.Cancel;
  ReleaseSocket;
  Release;
end;

{ the connection's life: its reader }
function THttp2Connection.Run(const Start: string): async;
var
  why: string;
begin
  detached(Http2Dropped) Writer;
  why := '';
  try
    scope FStop
      if Start <> '' then
        Received(Start);
      ReadLoop;
    end;
  except
    on E: Exception do
      why := E.Message;
  end;
  Lock;
  if FReason = '' then
    if why <> '' then
      FReason := 'the connection ended: ' + why
    else
      FReason := 'the connection ended';
  FReaderGone := true;
  BreakStreams(H2Cancel, true, true);
  pas_waitq_broadcast(FWork);
  pas_waitq_broadcast(FRoom);
  Unlock;
  ReleaseSocket;
  Release;
end;

{ one request }
function THttp2Connection.Handle(Stream: THttp2Stream): async;
var
  code: Cardinal;
begin
  code := H2InternalError;
  try
    scope Stream.FToken
      FHandler(Stream);
    end;
    if Stream.FSentHeaders then
    begin
      if not Stream.FSentEnd then
        Stream.Write('', true);
      { all was said; the rest of the request is not wanted (RFC 9113, 8.1) }
      code := H2NoError;
    end;
  except
    { (the stream is cancelled, if it is not over) }
  end;
  Lock;
  Stream.Finish(code);
  FHandlers := FHandlers - 1;
  Stream.FConn := nil;
  Unlock;
  Stream.Free;
  Release;
end;

procedure THttp2Connection.Shutdown;
begin
  Lock;
  FEngine.GoAway(H2NoError);
  Settle;
  Unlock;
end;

{ ---- serving ---- }

function Http2ServeConn(Sock: TSocket; Tls: TTlsStream; Handler: THttp2Handler;
                        Settings: THttp2Settings; Start: string; Keep: TObject): async;
var
  c: THttp2Connection;
begin
  NetSetNoDelay(Sock);
  c := THttp2Connection.Create(Sock, Tls, false, Settings);
  c.FHandler := Handler;
  c.FKeep := Keep;
  await c.Run(Start);
end;

function ServeAccepted(Sock: TSocket; TlsConfig: TTlsServerConfig;
                       Handler: THttp2Handler): async;
var
  tls: TTlsStream;
begin
  tls := nil;
  if TlsConfig <> nil then
  begin
    tls := TlsAcceptDirect(Sock, TlsConfig, true);
    if tls.Alpn <> 'h2' then
    begin
      try
        tls.CloseNotify;
      finally
        tls.Free;
      end;
      exit;
    end;
  end;
  await Http2ServeConn(Sock, tls, Handler, Http2Settings);
end;

function LaunchAccepted(Sock: TSocket; TlsConfig: TTlsServerConfig;
                        Handler: THttp2Handler): async;
begin
  await Pool.Run(ServeAccepted(Sock, TlsConfig, Handler));
end;

function ServeAll(Listener: TSocket; TlsConfig: TTlsServerConfig; Handler: THttp2Handler;
                  OnPool: Boolean): async;
begin
  while true do
    if OnPool then
      detached(Http2Dropped) LaunchAccepted(NetAcceptDirect(Listener), TlsConfig, Handler)
    else
      detached(Http2Dropped) ServeAccepted(NetAcceptDirect(Listener), TlsConfig, Handler);
end;

function Http2ServeAsync(Listener: TSocket; Handler: THttp2Handler; OnPool: Boolean): async;
begin
  await ServeAll(Listener, nil, Handler, OnPool);
end;

procedure NeedsH2(const What: string; TlsConfig: TTlsServerConfig);
var
  i: Integer;
begin
  if TlsConfig = nil then
    raise EHttp2Error.Create('nethttp2: ' + What + ' needs a TTlsServerConfig');
  for i := 0 to High(TlsConfig.AlpnProtocols) do
    if TlsConfig.AlpnProtocols[i] = 'h2' then
      exit;
  raise EHttp2Error.Create('nethttp2: the TTlsServerConfig''s AlpnProtocols has no ''h2''');
end;

function Http2ServeTlsAsync(Listener: TSocket; TlsConfig: TTlsServerConfig;
                            Handler: THttp2Handler; OnPool: Boolean): async;
begin
  NeedsH2('Http2ServeTlsAsync', TlsConfig);
  await ServeAll(Listener, TlsConfig, Handler, OnPool);
end;

{ ---- a client ---- }

constructor THttp2Client.Create(Sock: TSocket; Tls: TTlsStream; const Authority: string;
                                const Settings: THttp2Settings);
var
  k: Pointer;
  t: async;
begin
  inherited Create;
  NetSetNoDelay(Sock);
  FAuthority := Authority;
  FConn := THttp2Connection.Create(Sock, Tls, true, Settings);
  FConn.FRefs := FConn.FRefs + 1;
  { the connection is its own: not cancelled with the task that made it }
  k := pas_token_hide;
  t := Pool.Run(FConn.Run(''));
  pas_token_unhide(k);
end;

procedure THttp2Client.Close;
begin
  FConn.Lock;
  if FConn.FReason = '' then
    FConn.FReason := 'the client was closed';
  FConn.BreakStreams(H2Cancel, false, false);
  FConn.FEngine.GoAway(H2NoError);
  FConn.FClosing := true;
  FConn.Settle;
  FConn.Unlock;
end;

destructor THttp2Client.Destroy;
begin
  if FConn <> nil then
  begin
    FConn.Lock;
    if FConn.FReason = '' then
      FConn.FReason := 'the client was freed';
    FConn.Unlock;
    Close;
    FConn.Release;
  end;
  inherited Destroy;
end;

function THttp2Client.Open(const Method, Path: string; const Headers: array of THttp2Header;
                           EndStream: Boolean): THttp2Stream;
var
  all: THttp2Headers;
  i, id: Integer;
  scheme: string;
begin
  if FConn.FTls <> nil then scheme := 'https' else scheme := 'http';
  SetLength(all, Length(Headers) + 4);
  all[0] := Http2Header(':method', Method);
  all[1] := Http2Header(':scheme', scheme);
  all[2] := Http2Header(':authority', FAuthority);
  all[3] := Http2Header(':path', Path);
  for i := 0 to High(Headers) do
    all[i + 4] := Headers[i];
  FConn.Lock;
  try
    id := 0;
    while id = 0 do
    begin
      if FConn.FReaderGone or not FConn.FEngine.Usable then
        raise EHttp2Error.Create('nethttp2: ' + FConn.FReason);
      id := FConn.FEngine.Open(all, EndStream);
      if id = 0 then
        pas_waitq_wait(FConn.FRoom, FConn.FLock);
    end;
    Result := FConn.AddStream(id);
    Result.FSentHeaders := true;
    Result.FSentEnd := EndStream;
    FConn.Settle;
  finally
    FConn.Unlock;
  end;
end;

procedure SendBody(S: THttp2Stream; const Body: string);
begin
  try
    S.Write(Body, true);
  except
    { (the answer may be whole although the server did not read all of the
      request; if it is not, reading it says why) }
    on E: EHttp2StreamError do ;
  end;
end;

function SendBodyTask(S: THttp2Stream; const Body: string): async;
begin
  SendBody(S, Body);
end;

function THttp2Client.Request(const Method, Path: string;
                              const Headers: array of THttp2Header;
                              const Body: string): THttp2Answer;
var
  s: THttp2Stream;

  procedure Answer;
  begin
    Result.Headers := s.Headers;
    Result.Status := s.Status;
    Result.Body := s.ReadAll;
    Result.Trailers := s.Trailers;
  end;

begin
  s := Open(Method, Path, Headers, Body = '');
  try
    if Length(Body) <= DefaultWindow then
    begin
      if Body <> '' then
        SendBody(s, Body);
      Answer;
    end
    else
      { a server may wait for its answer to be read before it reads on }
      scope
        spawn SendBodyTask(s, Body);
        Answer;
      end;
  finally
    s.Free;
  end;
end;

function THttp2Client.Usable: Boolean;
begin
  FConn.Lock;
  Result := not FConn.FReaderGone and FConn.FEngine.Usable;
  FConn.Unlock;
end;

procedure THttp2Client.Shutdown;
begin
  FConn.Shutdown;
end;

function Http2Connect(const Host: string; Port: Integer): async THttp2Client;
var
  sock: TSocket;
begin
  sock := await NetConnect(Host, Port);
  Result := THttp2Client.Create(sock, nil, Host + ':' + IntToStr(Port), Http2Settings);
end;

function Http2ConnectTls(const Host: string; Port: Integer;
                         Config: TTlsClientConfig): async THttp2Client;
var
  tls: TTlsStream;
  own: TTlsClientConfig;
  authority: string;
begin
  own := nil;
  if Config = nil then
  begin
    own := TTlsClientConfig.Create;
    own.AlpnProtocols := ['h2'];
    Config := own;
  end;
  try
    tls := await TlsConnect(Host, Port, Config);
  except
    own.Free;
    raise;
  end;
  if tls.Alpn <> 'h2' then
  begin
    tls.Free;
    own.Free;
    raise EHttp2Error.Create('nethttp2: ' + Host + ' did not choose HTTP/2');
  end;
  authority := Host;
  if Port <> 443 then
    authority := authority + ':' + IntToStr(Port);
  Result := THttp2Client.Create(tls.Socket, tls, authority, Http2Settings);
  Result.FConn.FTlsConfig := own;
end;

{ ---- on netloop ---- }

const
  LoopQuantum = 16384;              { of one stream before the next has its turn }
  LoopHighWater = 256 * 1024;       { no more in the connection's output than this }

function THttp2LoopStream.Header(const Name: string): string;
begin
  Result := Http2Value(FHeaders, Name);
end;

procedure THttp2LoopStream.SendHeaders(Status: Integer; const Headers: array of THttp2Header;
                                       EndStream: Boolean);
var
  all: THttp2Headers;
  i: Integer;
begin
  if FSentHeaders then
    raise EHttp2Error.Create('nethttp2: the answer''s headers were sent already');
  if (Status < 200) or (Status > 999) then
    raise EHttp2Error.Create('nethttp2: the status ' + IntToStr(Status));
  if FOver then
    exit;
  SetLength(all, Length(Headers) + 1);
  all[0] := Http2Header(':status', IntToStr(Status));
  for i := 0 to High(Headers) do
    all[i + 1] := Headers[i];
  FConn.FEngine.SendHeaders(FId, all, EndStream);
  FSentHeaders := true;
  FEnding := EndStream;
  FTell := EndStream;
  FConn.Settle;
end;

procedure THttp2LoopStream.Queue(const Data: string);
begin
  if Data = '' then
    exit;
  if (FHead > 0) and (FHead = FCount) then
  begin
    FHead := 0;
    FCount := 0;
  end;
  if FCount = Length(FQueue) then
    if FHead >= 32 then
    begin
      { (what was sent is most of it, or it grows) }
      if FHead * 2 < FCount then
        SetLength(FQueue, FCount * 2)
      else
      begin
        FCount := FCount - FHead;
        for var i := 0 to FCount - 1 do
        begin
          FQueue[i] := FQueue[FHead + i];
          FQueue[FHead + i] := '';
        end;
        FHead := 0;
      end;
    end
    else
      SetLength(FQueue, FCount * 2 + 4);
  FQueue[FCount] := Data;
  FCount := FCount + 1;
  FQueued := FQueued + Length(Data);
end;

procedure THttp2LoopStream.Write(const Data: string; EndStream: Boolean);
begin
  if not FSentHeaders and not FOver then
    raise EHttp2Error.Create('nethttp2: data before the answer''s headers');
  if FEnding and not FOver then
    raise EHttp2Error.Create('nethttp2: data after the end of the stream');
  if FOver then
    exit;
  Queue(Data);
  FEnding := EndStream;
  FTell := true;
  FConn.Settle;
end;

procedure THttp2LoopStream.SendTrailers(const Headers: array of THttp2Header);
var
  i: Integer;
  bad: string;
begin
  if not FSentHeaders and not FOver then
    raise EHttp2Error.Create('nethttp2: trailers before the answer''s headers');
  if FEnding and not FOver then
    raise EHttp2Error.Create('nethttp2: trailers after the end of the stream');
  if FOver then
    exit;
  SetLength(FLast, Length(Headers));
  for i := 0 to High(Headers) do
    FLast[i] := Headers[i];
  { (a list that cannot be sent is said here, not when its turn comes) }
  bad := Http2CheckHeaders(FLast, hmTrailers);
  if bad <> '' then
    raise EHttp2Error.Create('nethttp2: trailers that are not valid: ' + bad);
  FEnding := true;
  FTrailing := true;
  FConn.Settle;
end;

procedure THttp2LoopStream.Break_(Code: Cardinal; ByPeer: Boolean);
begin
  if FOver then
    exit;
  FOver := true;
  FErrorCode := Code;
  FByPeer := ByPeer;
  FQueue := nil;
  FHead := 0;
  FCount := 0;
  FQueued := 0;
  FTell := false;
end;

procedure THttp2LoopStream.Cancel(Code: Cardinal);
begin
  if FOver then
    exit;
  FConn.FEngine.Reset(FId, Code);
  Break_(Code, false);
  FConn.Settle;
end;

{ sends what the peer has room for, of its first piece: False if nothing }
function THttp2LoopStream.Push(Max: Integer): Boolean;
var
  n: Integer;
begin
  Result := false;
  if FOver or not FConn.FEngine.IsOpen(FId) then
    exit;
  if FHead = FCount then
  begin
    { the end by itself }
    if not FEnding or not FConn.FEngine.Sending(FId) then
      exit;
    if FTrailing then
      FConn.FEngine.SendHeaders(FId, FLast, true)
    else
      FConn.FEngine.SendData(FId, '', 1, true);
    exit(true);
  end;
  n := FConn.FEngine.SendData(FId, FQueue[FHead], FOff + 1,
                              FEnding and not FTrailing and (FHead = FCount - 1), Max);
  if n <= 0 then
    exit;
  FOff := FOff + n;
  FQueued := FQueued - n;
  if FOff = Length(FQueue[FHead]) then
  begin
    FQueue[FHead] := '';
    FHead := FHead + 1;
    FOff := 0;
  end;
  Result := true;
end;

constructor THttp2LoopConn.Create(C: TLoopConn; const Events: THttp2LoopEvents;
                                  const Settings: THttp2Settings);
begin
  inherited Create;
  FConn := C;
  FEvents := Events;
  FEngine := THttp2Engine.Create(true, Settings);
  Settle;                           { (its SETTINGS) }
end;

destructor THttp2LoopConn.Destroy;
begin
  Closed;
  Bury;
  FEngine.Free;
  inherited Destroy;
end;

procedure THttp2LoopConn.Bury;
var
  i: Integer;
begin
  for i := 0 to High(FDead) do
    FDead[i].Free;
  FDead := nil;
end;

function THttp2LoopConn.Find(Id: Integer): THttp2LoopStream;
  requires (FCount >= 0) and (FCount <= Length(FStreams));
  requires forall k in 0..FCount - 1: FStreams[k] <> nil;
var
  i: Integer;
begin
  for i := 0 to FCount - 1 do
    if FStreams[i].FId = Id then
      exit(FStreams[i]);
  Result := nil;
end;

procedure THttp2LoopConn.Handle(const E: THttp2Event);
var
  s: THttp2LoopStream;
  i: Integer;
begin
  s := Find(E.StreamId);
  case E.Kind of
    heHeaders:
      begin
        if s = nil then
        begin
          s := THttp2LoopStream.Create;
          s.FConn := Self;
          s.FId := E.StreamId;
          s.FHeaders := E.Headers;
          if FCount = Length(FStreams) then
            SetLength(FStreams, FCount * 2 + 4);
          FStreams[FCount] := s;
          FCount := FCount + 1;
          if Assigned(FEvents.OnHeaders) then
            FEvents.OnHeaders(s);
        end
        else
          s.FTrailers := E.Headers;
        s.FGotEnd := E.EndStream;
        if E.EndStream and not s.FOver and Assigned(FEvents.OnEnd) then
          FEvents.OnEnd(s);
      end;
    heData:
      if (s <> nil) and not s.FOver then
      begin
        if (E.Data <> '') and Assigned(FEvents.OnData) then
          FEvents.OnData(s, E.Data);
        FEngine.Consumed(E.StreamId, Length(E.Data));
        s.FGotEnd := E.EndStream;
        if E.EndStream and not s.FOver and Assigned(FEvents.OnEnd) then
          FEvents.OnEnd(s);
      end;
    heReset:
      if s <> nil then
        s.Break_(E.ErrorCode, E.ByPeer);
    heFailed:
      for i := 0 to FCount - 1 do
        FStreams[i].Break_(E.ErrorCode, false);
  end;
end;

{ the streams' queues into the connection's output, in turns }
procedure THttp2LoopConn.Push;
var
  idle: Integer;
  bytes: string;
begin
  idle := 0;
  while (idle < FCount) and not FEngine.Failed do
  begin
    if FConn.OutPending + FEngine.OutputSize >= LoopHighWater then
    begin
      { the rest when this went out }
      FConn.WhenSent(procedure(C: TLoopConn) => Settle);
      break;
    end;
    FTurn := (FTurn + 1) mod FCount;
    if FStreams[FTurn].Push(LoopQuantum) then
      idle := 0
    else
      idle := idle + 1;
  end;
  bytes := FEngine.TakeOutput;
  if bytes <> '' then
    FConn.Write(bytes);
end;

{ says OnSent where it is due: True if it was }
function THttp2LoopConn.Tell: Boolean;
var
  i: Integer;
  s: THttp2LoopStream;
begin
  Result := false;
  if FConn.OutPending >= LoopHighWater then
    exit;                           { (WhenSent goes on) }
  i := 0;
  while i < FCount do
  begin
    s := FStreams[i];
    if s.FTell and (s.FHead = s.FCount) and not s.FOver then
    begin
      s.FTell := false;
      if Assigned(FEvents.OnSent) then
      begin
        FEvents.OnSent(s);
        Result := true;
      end;
    end;
    i := i + 1;
  end;
end;

{ takes the streams that are over out: True if there were any }
function THttp2LoopConn.Reap: Boolean;
var
  i: Integer;
  s: THttp2LoopStream;
begin
  Result := false;
  i := 0;
  while i < FCount do
  begin
    s := FStreams[i];
    if FEngine.IsOpen(s.FId) and not s.FOver then
    begin
      i := i + 1;
      continue;
    end;
    FCount := FCount - 1;
    FStreams[i] := FStreams[FCount];
    FStreams[FCount] := nil;
    if FTurn >= FCount then
      FTurn := 0;
    SetLength(FDead, Length(FDead) + 1);
    FDead[High(FDead)] := s;
    Result := true;
    if Assigned(FEvents.OnClose) then
      FEvents.OnClose(s);
  end;
end;

{ after anything happened: hears what the engine has to say, sends what can
  be sent. Not inside itself: a callback's calls wait for it to go on. }
procedure THttp2LoopConn.Settle;
var
  e: THttp2Event;
  again: Boolean;
begin
  if FBusy or (FConn = nil) then
    exit;
  FBusy := true;
  repeat
    while FEngine.NextEvent(e) do
      Handle(e);
    Push;
    again := Reap;
    if Tell then
      again := true;
  until not again;
  if FEngine.Failed or
     ((FCount = 0) and (FEngine.GoAwaySent or FEngine.GoAwayReceived)) then
    FConn.Close;                    { (after what is queued) }
  FBusy := false;
end;

procedure THttp2LoopConn.Data;
var
  bytes: string;
begin
  if FConn = nil then
    exit;
  Bury;
  bytes := FConn.InText;
  FConn.Consume(Length(bytes));
  if FConn.Closing then
    exit;
  if bytes <> '' then
    FEngine.Receive(bytes);
  Settle;
end;

procedure THttp2LoopConn.Closed;
var
  i: Integer;
begin
  if FConn = nil then
    exit;
  FBusy := true;
  for i := 0 to FCount - 1 do
    FStreams[i].Break_(H2InternalError, false);
  Reap;
  FBusy := false;
  FConn := nil;
end;

procedure THttp2LoopConn.Shutdown;
begin
  if FConn = nil then
    exit;
  FEngine.GoAway(H2NoError);
  Settle;
end;

type
  { what a server's connections are served with (see nethttp's
    THttpLoopBinding) }
  THttp2LoopBinding = class
    Events: THttp2LoopEvents;
    Tls: Boolean;
    procedure Open(C: TLoopConn);
    procedure Data(C: TLoopConn);
    procedure Close(C: TLoopConn);
  end;

procedure THttp2LoopBinding.Open(C: TLoopConn);
  requires C <> nil;
  modifies C.Obj;
begin
  C.Obj := nil;
end;

procedure THttp2LoopBinding.Data(C: TLoopConn);
begin
  if C.Obj = nil then
  begin
    if C.InCount = 0 then
      exit;
    if Tls and ((not (C.Codec is TTlsLoopCodec)) or
                (TTlsLoopCodec(C.Codec).Engine.NegotiatedAlpn <> 'h2')) then
    begin
      C.Abort;                      { it did not choose HTTP/2 }
      exit;
    end;
    C.Obj := THttp2LoopConn.Create(C, Events, Http2Settings);
  end;
  THttp2LoopConn(C.Obj).Data;
end;

procedure THttp2LoopBinding.Close(C: TLoopConn);
var
  h: THttp2LoopConn;
begin
  h := THttp2LoopConn(C.Obj);
  C.Obj := nil;
  if h <> nil then
  begin
    h.Closed;
    h.Free;
  end;
end;

procedure InstallLoop(Server: TNetLoopServer; const Events: THttp2LoopEvents; Tls: Boolean);
var
  b: THttp2LoopBinding;
begin
  b := THttp2LoopBinding.Create;    { (lives as long as the server's callbacks) }
  b.Events := Events;
  b.Tls := Tls;
  Server.OnOpen := procedure(C: TLoopConn) => b.Open(C);
  Server.OnData := procedure(C: TLoopConn) => b.Data(C);
  Server.OnClose := procedure(C: TLoopConn) => b.Close(C);
end;

procedure Http2ServeLoop(Server: TNetLoopServer; const Events: THttp2LoopEvents);
begin
  InstallLoop(Server, Events, false);
end;

procedure Http2ServeTlsLoop(Server: TNetLoopServer; TlsConfig: TTlsServerConfig;
                            const Events: THttp2LoopEvents);
begin
  NeedsH2('Http2ServeTlsLoop', TlsConfig);
  TlsEnableLoop(Server, TlsConfig);
  InstallLoop(Server, Events, true);
end;

initialization
  Http2Settings := Http2DefaultSettings;
{$ENDIF}
end.
