{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* nethttp - HTTP/1.1 for p3's servers: the layer between the network
   engines (netasync's tasks, netloop's event loops) and the routing
   (netrouter). It parses requests, gives handlers one context to read the
   request from and build the answer in, and serves a router or a handler
   on either engine. Needs --mode=objfpc.

     r := THttpRouter.Create;                     { netrouter, over THttpContext }
     r.Get('/hello/{name}', procedure(C: THttpContext; R: TRouteContext) =>
       C.Text(200, 'Hello, ' + R.URLParam('name')));
     r.Get('/static/*', FileServer('public'));

     srv := TNetLoopServer.Create;                { the loop engine }
     srv.Listen('127.0.0.1', 8080);
     HttpServeLoop(srv, RouterHandler(r));
     srv.Run;
   or
     Wait(HttpServeAsync(NetListenTo('127.0.0.1', 8080, 1024, opt), RouterHandler(r)));

   Requests. HttpParseRequest reads one request from the start of a buffer
   without copying it: the method, target, header names and values and the
   body are spans of the buffer (a chunked body is decoded into a string of
   its own). It takes HTTP/1.0 and 1.1, keep-alive (1.1's default,
   Connection: close / keep-alive), pipelining (the bytes after a request
   are the next one's), Content-Length and chunked bodies. It refuses what
   would let two servers disagree on where a request ends: both
   Content-Length and Transfer-Encoding, two different Content-Lengths, a
   Transfer-Encoding other than chunked, folded header lines. Limits
   (HttpLimits): the head (431), the body (413), the number of headers (431).

   The context. One per connection, reused for each request (with its
   TRouteContext, Route): its request accessors read the buffer, so they
   are valid while the handler runs (copy what is kept). Strings are made
   when asked: Path (percent-decoded), RawPath, Query, QueryParam, Header,
   Body. The answer: Status, ContentType, SetHeader / AddHeader, Write
   (appends to the body), and the shortcuts Send, Text, Html, Json,
   Redirect. HEAD answers carry no body (its length stays); 1xx, 204 and
   304 have none. A handler that answers nothing sends 200 with an empty
   body; Close makes the connection close after the answer.

   Serving. HttpServeLoop installs OnOpen / OnData / OnClose on a
   TNetLoopServer: every whole request received is answered on the loop's
   thread (a handler must not wait there). HttpServeAsync accepts on a
   listener and serves each connection as a task, on the thread pool or on
   the accepting thread (a handler may wait: Wait(...) parks its connection
   only); a connection closes after HttpLimits.IdleTimeoutMs without a
   request, or RequestTimeoutMs on one request or one answer. Both answer a
   request that cannot be parsed with its error (HttpOnBadRequest, if set,
   writes it: C.Status holds the code) and close; After (optional) runs
   after each answer (counting, logging).

   HTTP/2. Both engines speak it on the same port, with the same handlers and
   routers: over TLS when TlsConfig.AlpnProtocols has
   'h2' (put it before 'http/1.1') and the client chooses it, and without
   TLS when the client starts with it ("prior knowledge"; HttpLimits.Http2
   false: no). Each request has a context of its own, so C.Data is per
   request there. On the async engine it is a task, and a handler that waits
   holds up nobody; on the loop engine a handler that calls C.Defer holds up
   nobody, and C.Conn is all the requests' (write to it only by C). C.Version
   is 'HTTP/2'; several Cookie headers are joined into one; C.Socket is -1;
   C.Close makes the connection end after the requests under way. There is
   nothing to upgrade (WebSockets need HTTP/1.1): C.Upgrade raises an
   exception. The unit nethttp2 has streams with bodies in pieces and
   trailers.

   Answering later (loop engine). A handler that starts work which ends in
   another callback of its loop (a query on a database socket the loop
   watches, a timer) calls C.Defer and returns; the request is then done
   being read (copy what is needed first: the request accessors are not
   valid after Defer), and the connection's next requests wait. Whoever
   finishes fills the answer in and calls C.Complete, on the same loop
   thread: the answer goes out and the connection goes on. If the client
   left meanwhile, Complete frees the context instead (do not touch it
   after Complete). C.Conn is the context's connection (nil on the async
   engine), C.Conn.Loop its loop. C.Socket is the async engine's
   connection (-1 on the loop engine).

   Memory. Between requests an idle keep-alive connection keeps no buffer
   and a small context (Shrink); on the loop engine none at all, unless the
   program keeps per-connection C.Data on it.

   Routers. THttpRouter is netrouter's TRouter over THttpContext; serving
   one answers 404 / 405 (Allow:) itself unless its NotFound /
   MethodNotAllowed handlers do. C.Data is the program's, per connection,
   and is freed with the context. FileServer(root) is a handler for a
   catch-all route (/static/* -> root/...), ServeFile answers one file:
   content type by extension, a directory's index.html, 403 for '..'. *)
unit nethttp;

{$H+}
{$modeswitch advancedrecords}

interface

{$IFNDEF P3_OBJFPC}
uses nethttp_needs_mode_objfpc;
{$ELSE}

uses sysutils, netasync, netloop, netrouter, threading, nettls, httpstream, nethttp2;

type
  THttpLimits = record
    MaxHeadBytes: Integer;    { request line and headers (431) }
    MaxHeaders: Integer;      { (431) }
    MaxBodyBytes: Integer;    { (413) }
    IdleTimeoutMs: Integer;   { HttpServeAsync: a quiet keep-alive connection closes }
    RequestTimeoutMs: Integer;{ HttpServeAsync: to receive one request / send one answer }
    Http2: Boolean;           { HTTP/2 without TLS too, for a client that starts with it }
  end;

  THttpParse = (hpIncomplete, hpOk, hpBad, hpHeadTooLarge, hpBodyTooLarge, hpBadVersion);

  THttpSpan = record
    Off, Len: Integer;        { into the request's buffer }
  end;

  THttpCharBuf = array of AnsiChar;

  THttpContext = class;
  THttpHandler = reference to procedure(C: THttpContext);

  { (loop engine) what a connection is after an upgrade (C.Upgrade): its
    bytes go to Data (consume what is used: C.Consume), its end to Closed;
    the connection frees it after Closed. Set it as C.Conn.Obj in the
    upgrade's Next. }
  THttpTakeover = class
    procedure Data(C: TLoopConn); virtual; abstract;
    procedure Closed(C: TLoopConn); virtual;
  end;

  { A request and its answer. Its request part reads the buffer the request
    was parsed from: valid while the handler runs. }
  THttpContext = class
  private
    FBuf: PAnsiChar;
    FMethod, FTarget, FVersion, FBodySpan: THttpSpan;
    FNames, FValues: array of THttpSpan;
    FNHeaders: Integer;
    FChunkedBody: string;
    FChunked: Boolean;
    { where the chunked body was read up to (a chunk boundary) when the bytes
      were incomplete: used only when FResumable (the engines: each call is the
      same request with more bytes after it) }
    FResumeI, FResumeTotal: Integer;
    FResumable: Boolean;
    FKeepAlive: Boolean;
    FIsHead: Boolean;
    FPath: string;
    FPathMade: Boolean;
    { an upgrade (Upgrade): run after the 101 is sent; the bytes read past
      the request (async engine) }
    FUpgraded: THttpHandler;
    FPending: string;
    { the answer }
    FStatus: Integer;
    FContentType: string;
    { extra header lines, each ending in CRLF (a buffer grown by doubling,
      so that adding a header does not copy the others) }
    FHdr: THttpCharBuf;
    FHdrLen: Integer;
    { the body: the string Send was given, or (once Write was called) the
      buffer FBodyBuf, grown by doubling }
    FBody: string;
    FBodyBuf: PAnsiChar;
    FBodyLen, FBodyCap: Integer;
    FBuffered: Boolean;
    FHeadLength: Int64;        { a HEAD answer's Content-Length when its body is not made (-1: its own) }
    FAnswered: Boolean;
    FClose: Boolean;
    FRoute: TRouteContext;
    FSocket: TSocket;          { the async engine's (-1 otherwise) }
    FTls: TTlsStream;          { HttpsServeAsync's stream (nil otherwise) }
    FStream: THttpStream;      { an HTTP/2 request's (nil otherwise) }
    FLoopStream: THttp2LoopStream;   { (the loop engine's) }
    FOwn: string;              { and the buffer it was written to }
    { the loop engine }
    FConn: TLoopConn;
    FHandler, FAfter: THttpHandler;
    FDeferred, FOrphan, FInPump: Boolean;
    function Span(const S: THttpSpan): string;
    procedure ResetAnswer;
    function FromStream(const H: THttpHeaders; const Version, Content: string): THttpParse;
    procedure Answer2;
    procedure SetStatus(Code: Integer);
    procedure SetContentType(const Value: string);
    function GetRoute: TRouteContext;
    function GetResponseBody: string;
    function BodyLength: Integer;
    function BuildResponse(WithBytes: Boolean): string;
  public
    Data: TObject;             { the program's, per connection (freed with it) }
    { true: every HttpParseRequest on this context is the same request again
      with more bytes after it, until it answers hpOk or an error, so a
      chunked body is not read again from its start (the engines set it) }
    property Resumable: Boolean read FResumable write FResumable;
    constructor Create;
    destructor Destroy; override;
    { ---- the request ---- }
    function Method: string;
    { the path, percent-decoded, without the query }
    function Path: string;
    function RawPath: string;
    function Query: string;
    { a query parameter, decoded ('' if absent) }
    function QueryParam(const Name: string): string;
    function Target: string;
    function Version: string;
    { a header's value ('' if absent), its name case-insensitive }
    function Header(const Name: string): string;
    function HasHeader(const Name: string): Boolean;
    function HeaderCount: Integer;
    function HeaderName(I: Integer): string;
    function HeaderValue(I: Integer): string;
    function Body: string;
    function KeepAlive: Boolean;
    { ---- the answer ---- }
    procedure SetHeader(const Name, Value: string);   { replaces }
    procedure AddHeader(const Name, Value: string);
    procedure Write(const S: string);                 { appends to the body }
    procedure Send(Code: Integer; const CType, Content: string);
    procedure Text(Code: Integer; const Content: string);
    procedure Html(Code: Integer; const Content: string);
    procedure Json(Code: Integer; const Content: string);
    procedure Redirect(Code: Integer; const Location: string);
    { close the connection after this answer }
    procedure Close;
    { (loop engine) the answer comes later: Complete sends it }
    procedure Defer;
    procedure Complete;
    { Switches protocols (WebSocket: see netws). The handler sets the answer
      (101 and its headers; 'Connection: Upgrade' is written for it) and
      calls Upgrade; once the answer is sent the connection is no longer
      HTTP's and Next runs, once:
        async engine: in the connection's task, with C.Socket and
          C.UpgradePending (the bytes that came after the request); the
          socket closes when Next returns;
        loop engine: on the loop's thread; Then sets C.Conn.Obj to a
          THttpTakeover, which gets the connection's bytes from then on
          (those already received included).
      C is freed after Next: keep nothing of it. An answer other than 101
      is sent as usual and Next does not run. }
    procedure Upgrade(const Next: THttpHandler);
    function UpgradePending: string;
    { the whole answer: status line, headers, body (none for HEAD) }
    function Response: string;
    { the status line and headers only (Content-Length is the body's); the
      body's bytes where they are: for a big answer sent in two writes }
    function ResponseHead: string;
    function SendsBody: Boolean;
    function BodyPtr: PAnsiChar;
    procedure WriteTo(C: TLoopConn);
    property Status: Integer read FStatus write SetStatus;
    property ContentType: string read FContentType write SetContentType;
    property Answered: Boolean read FAnswered;
    property ResponseBody: string read GetResponseBody;
    property Closing: Boolean read FClose;
    property Deferred: Boolean read FDeferred;
    { the loop engine's connection (nil on the async engine) }
    property Conn: TLoopConn read FConn;
    { the async engine's connection (-1 on the loop engine) }
    property Socket: TSocket read FSocket;
    { HttpsServeAsync's TLS stream (nil on plain HTTP or the loop engine) }
    property Tls: TTlsStream read FTls;
    function IsTls: Boolean;
    function TlsServerName: string;
    function TlsAlpn: string;
    function TlsCipherSuite: Word;
    { netrouter's context, reused (made on first use) }
    property Route: TRouteContext read GetRoute;
    { (internal) drops what a request left behind: the engines call it
      when the connection goes idle }
    procedure Shrink;
  end;

  THttpRouter = specialize TRouter<THttpContext>;

var
  HttpLimits: THttpLimits;
  { writes the answer to a request that could not be parsed (C.Status: its
    code; the connection closes after it); nil: a plain text one }
  HttpOnBadRequest: THttpHandler;

{ One request from P[0..Len): hpOk (Used: its bytes; C holds it), or
  hpIncomplete (more bytes needed), or an error (HttpErrorStatus). }
function HttpParseRequest(P: PAnsiChar; Len: Integer; C: THttpContext;
                          out Used: Integer): THttpParse;
function HttpErrorStatus(R: THttpParse): Integer;
function HttpStatusText(Code: Integer): string;
{ %XX decoded (and '+' as a space when Plus) }
function HttpUrlDecode(const S: string; Plus: Boolean = false): string;
function HttpHtmlEscape(const S: string): string;
function HttpContentType(const FileName: string): string;

{ a router as a handler: 404 / 405 (with Allow:) when the router's own
  handlers did not answer }
function RouterHandler(R: THttpRouter): THttpHandler;

{ Serve on a netloop server (installs its OnOpen / OnData / OnClose; then
  Run it). After runs after each answer, on the loop's thread. A router:
  HttpServeLoop(srv, RouterHandler(r)). }
procedure HttpServeLoop(Server: TNetLoopServer; const Handler: THttpHandler;
                        const After: THttpHandler = nil);
procedure HttpsServeLoop(Server: TNetLoopServer; TlsConfig: TTlsServerConfig;
                         const Handler: THttpHandler;
                         const After: THttpHandler = nil);

{ Serve the connections of Listener, each as a task (on the pool); does
  not return (run it with Wait, or spawn it). After runs after each answer
  has been sent, in the connection's task. }
function HttpServeAsync(Listener: TSocket; Handler: THttpHandler;
                        After: THttpHandler = nil; OnPool: Boolean = true): async;
function HttpsServeAsync(Listener: TSocket; TlsConfig: TTlsServerConfig;
                         Handler: THttpHandler;
                         After: THttpHandler = nil; OnPool: Boolean = true): async;
{ (a router: HttpServeAsync(listener, RouterHandler(r))). OnPool false: the
  connections' tasks stay on the thread that runs HttpServeAsync. }

{ ---- HTTP/1.1 & HTTPS Client ---- }

type
  EHttpError = class(ENetError);

  THttpHeaderPair = record
    Name: string;
    Value: string;
  end;
  THttpHeaderArray = array of THttpHeaderPair;

  THttpClientOptions = record
    Headers: THttpHeaderArray;
    ContentType: string;
    TlsConfig: TTlsClientConfig;
    FollowRedirects: Boolean;
    MaxRedirects: Integer;
    procedure AddHeader(const Name, Value: string);
  end;

  THttpClientResponse = record
    Status: Integer;
    StatusText: string;
    Version: string;
    Headers: THttpHeaderArray;
    Body: string;
    FinalUrl: string;
    IsTls: Boolean;
    TlsCipherSuite: Word;
    TlsAlpn: string;
    function Header(const Name: string): string;
    function HasHeader(const Name: string): Boolean;
  end;

function HttpDefaultClientOptions: THttpClientOptions;
function HttpRequest(const Method, Url: string; const Body: string;
                     const Opts: THttpClientOptions): async THttpClientResponse; overload;
function HttpRequest(const Method, Url: string; const Body: string = '';
                     TlsConfig: TTlsClientConfig = nil): async THttpClientResponse; overload;
function HttpGet(const Url: string;
                 TlsConfig: TTlsClientConfig = nil): async THttpClientResponse;
function HttpPost(const Url, ContentType, Body: string;
                  TlsConfig: TTlsClientConfig = nil): async THttpClientResponse;

{ the file Name: content type by extension; a directory's index.html; 404;
  500 for one that cannot be read or is too large to send (2 GB less 16 MB) }
procedure ServeFile(C: THttpContext; const Name: string);
{ a handler for a catch-all route: serves Root + '/' + the route's '*'
  (or the request path when the route has none); '..' is a 403 }
function FileServer(Root: string): THttpRouter.THandler;
{ is a path free of '..' segments (and NULs)? }
function HttpSafePath(const P: string): Boolean;

{$ENDIF}

implementation

type
  { 16 bytes of a request at once (SIMD: SSE2, NEON) }
  THttpScan16 = vector[16] of Byte;

{ The first CR of P[i, limit), or limit: 16 bytes at a time, then one by
  one. }
function FindCR(P: PAnsiChar; i, limit: Integer): Integer;
var
  mask: QWord;
begin
  unsafe
    while i <= limit - 16 do
    begin
      mask := VectorMask(VectorLoad(THttpScan16, P + i) = 13);
      if mask <> 0 then
        exit(i + CountTrailingZeros(mask));
      i := i + 16;
    end;
    while (i < limit) and ((P + i)^ <> #13) do
      inc(i);
  end;
  Result := i;
end;

{ The start of the first CR LF CR LF in P[0, Len), or -1; hpHeadTooLarge
  in TooLarge when it is not within HttpLimits.MaxHeadBytes (as the byte
  loop it replaces decided: found at an offset up to the limit, or not
  found and Len over it). }
function FindHeadEnd(P: PAnsiChar; Len: Integer; out TooLarge: Boolean): Integer;
var
  i: Integer;
begin
  TooLarge := false;
  i := 0;
  unsafe
    while true do
    begin
      i := FindCR(P, i, Len - 3);
      if i >= Len - 3 then
        break;
      if i > HttpLimits.MaxHeadBytes then
      begin
        TooLarge := true;
        exit(-1);
      end;
      if ((P + i + 1)^ = #10) and ((P + i + 2)^ = #13) and ((P + i + 3)^ = #10) then
        exit(i);
      inc(i);
    end;
  end;
  TooLarge := Len > HttpLimits.MaxHeadBytes;
  Result := -1;
end;

{$IFDEF P3_OBJFPC}

const
  CRLF = #13#10;

{ ---- small helpers ---- }

function LowerAscii(c: AnsiChar): AnsiChar; inline;
begin
  if (c >= 'A') and (c <= 'Z') then
    Result := AnsiChar(Ord(c) + 32)
  else
    Result := c;
end;

{ P[0..Len) equals S, ignoring ASCII case in both }
function SameNoCaseBoth(P: PAnsiChar; Len: Integer; const S: string): Boolean;
var
  i: Integer;
begin
  if Len <> Length(S) then
    exit(false);
  unsafe
    for i := 0 to Len - 1 do
      if LowerAscii((P + i)^) <> LowerAscii(S[i + 1]) then
        exit(false);
  end;
  Result := true;
end;

{ Span equals S, case-insensitive (S lowercase) }
function SameNoCaseSpan(const Span: specialize TReadOnlySpan<AnsiChar>;
                        const S: string): Boolean;
var
  i: Integer;
begin
  if Length(Span) <> Length(S) then
    exit(false);
  for i := 0 to Length(Span) - 1 do
    if LowerAscii(Span[i]) <> S[i + 1] then
      exit(false);
  Result := true;
end;

{ P[0..Len) equals S, case-insensitive (S lowercase) }
function SameNoCase(P: PAnsiChar; Len: Integer; const S: string): Boolean;
var
  i: Integer;
begin
  if Len <> Length(S) then
    exit(false);
  unsafe
    for i := 0 to Len - 1 do
      if LowerAscii((P + i)^) <> S[i + 1] then
        exit(false);
  end;
  Result := true;
end;

function HexDigit(c: AnsiChar): Integer;
begin
  case c of
    '0'..'9': Result := Ord(c) - Ord('0');
    'a'..'f': Result := Ord(c) - Ord('a') + 10;
    'A'..'F': Result := Ord(c) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function HttpUrlDecode(const S: string; Plus: Boolean): string;
var
  i, hi, lo, n: Integer;
  r: string;
begin
  if (Pos('%', S) = 0) and (not Plus or (Pos('+', S) = 0)) then
    exit(S);
  SetLength(r, Length(S));
  n := 0;
  i := 1;
  while i <= Length(S) do
  begin
    if (S[i] = '%') and (i + 2 <= Length(S)) then
    begin
      hi := HexDigit(S[i + 1]);
      lo := HexDigit(S[i + 2]);
      if (hi >= 0) and (lo >= 0) then
      begin
        inc(n);
        r[n] := AnsiChar(hi * 16 + lo);
        i := i + 3;
        continue;
      end;
    end;
    inc(n);
    if Plus and (S[i] = '+') then
      r[n] := ' '
    else
      r[n] := S[i];
    inc(i);
  end;
  SetLength(r, n);
  Result := r;
end;

function HttpHtmlEscape(const S: string): string;
var
  i, n: Integer;
  r: string;
  p: PAnsiChar;
  procedure Put(const Text: string);
  var
    k: Integer;
  begin
    unsafe
    for k := 1 to Length(Text) do
    begin
      p^ := Text[k];
      Inc(p);
    end;
    end;
  end;
begin
  { two passes: the length, then the text, so the result is made once }
  n := Length(S);
  for i := 1 to Length(S) do
    case S[i] of
      '&': Inc(n, 4);
      '<', '>': Inc(n, 3);
      '"': Inc(n, 5);
      '''': Inc(n, 4);
    end;
  if n = Length(S) then
  begin
    Result := S;
    Exit;
  end;
  SetLength(r, n);
  p := PAnsiChar(r);
  unsafe
    for i := 1 to Length(S) do
      case S[i] of
        '&': Put('&amp;');
        '<': Put('&lt;');
        '>': Put('&gt;');
        '"': Put('&quot;');
        '''': Put('&#39;');
      else
        begin
          p^ := S[i];
          Inc(p);
        end;
      end;
  end;
  Result := r;
end;

function HttpStatusText(Code: Integer): string;
begin
  case Code of
    100: Result := 'Continue';
    101: Result := 'Switching Protocols';
    200: Result := 'OK';
    201: Result := 'Created';
    202: Result := 'Accepted';
    204: Result := 'No Content';
    206: Result := 'Partial Content';
    301: Result := 'Moved Permanently';
    302: Result := 'Found';
    303: Result := 'See Other';
    304: Result := 'Not Modified';
    307: Result := 'Temporary Redirect';
    308: Result := 'Permanent Redirect';
    400: Result := 'Bad Request';
    401: Result := 'Unauthorized';
    403: Result := 'Forbidden';
    404: Result := 'Not Found';
    405: Result := 'Method Not Allowed';
    408: Result := 'Request Timeout';
    409: Result := 'Conflict';
    410: Result := 'Gone';
    411: Result := 'Length Required';
    413: Result := 'Content Too Large';
    414: Result := 'URI Too Long';
    415: Result := 'Unsupported Media Type';
    422: Result := 'Unprocessable Content';
    426: Result := 'Upgrade Required';
    429: Result := 'Too Many Requests';
    431: Result := 'Request Header Fields Too Large';
    500: Result := 'Internal Server Error';
    501: Result := 'Not Implemented';
    502: Result := 'Bad Gateway';
    503: Result := 'Service Unavailable';
    504: Result := 'Gateway Timeout';
    505: Result := 'HTTP Version Not Supported';
  else
    Result := 'Status ' + IntToStr(Code);
  end;
end;

function HttpErrorStatus(R: THttpParse): Integer;
begin
  case R of
    hpHeadTooLarge: Result := 431;
    hpBodyTooLarge: Result := 413;
    hpBadVersion: Result := 505;
  else
    Result := 400;
  end;
end;

function HttpContentType(const FileName: string): string;
var
  ext: string;
begin
  ext := LowerCase(ExtractFileExt(FileName));
  if (ext = '.html') or (ext = '.htm') then Result := 'text/html; charset=utf-8'
  else if ext = '.css' then Result := 'text/css; charset=utf-8'
  else if (ext = '.js') or (ext = '.mjs') then Result := 'text/javascript; charset=utf-8'
  else if ext = '.json' then Result := 'application/json'
  else if (ext = '.txt') or (ext = '.md') or (ext = '.pas') or (ext = '.csv') then
    Result := 'text/plain; charset=utf-8'
  else if ext = '.xml' then Result := 'application/xml'
  else if ext = '.svg' then Result := 'image/svg+xml'
  else if ext = '.png' then Result := 'image/png'
  else if (ext = '.jpg') or (ext = '.jpeg') then Result := 'image/jpeg'
  else if ext = '.gif' then Result := 'image/gif'
  else if ext = '.webp' then Result := 'image/webp'
  else if ext = '.ico' then Result := 'image/x-icon'
  else if ext = '.wasm' then Result := 'application/wasm'
  else if ext = '.pdf' then Result := 'application/pdf'
  else if ext = '.woff2' then Result := 'font/woff2'
  else Result := 'application/octet-stream';
end;

{ does C separate folders? }
function IsPathSep(C: Char): Boolean;
begin
  IsPathSep := (C = '/') or (C = '\');
end;

{ is there a '..' at S[I], as a whole part of the path? }
function IsParentAt(const S: string; I: Integer): Boolean;
begin
  IsParentAt := (I >= 1) and (I < Length(S)) and (S[I] = '.') and (S[I + 1] = '.') and
    ((I = 1) or IsPathSep(S[I - 1])) and
    ((I + 1 = Length(S)) or IsPathSep(S[I + 2]));
end;

function HttpSafePath(const P: string): Boolean;
  requires Length(P) < MaxInt - 1;
  ensures Result implies (forall k in 1..Length(P) - 1: not IsParentAt(P, k));
  modifies nothing;
var
  i, start, n: Integer;
begin
  Result := false;
  if Pos(#0, P) > 0 then
    exit;
  start := 1;
  n := Length(P);
  for i := 1 to n + 1 do
  begin
    { P[start..i - 1] is the part that is read; before it no part is '..' }
    invariant (start >= 1) and (start <= i);
    invariant (start = 1) or IsPathSep(P[start - 1]);
    invariant forall k in start..i - 1: not IsPathSep(P[k]);
    invariant forall k in 1..start - 2: not IsParentAt(P, k);
    if (i > n) or (P[i] = '/') or (P[i] = '\') then
    begin
      if (i - start = 2) and (P[start] = '.') and (P[start + 1] = '.') then
        exit;
      start := i + 1;
    end;
  end;
  Result := true;
end;

{ ---- the parser ---- }

{ is the token Tok (lowercase) among the comma-separated values of P[0..Len)? }
function HasToken(P: PAnsiChar; Len: Integer; const Tok: string): Boolean;
var
  i, s, e: Integer;
begin
  i := 0;
  unsafe
    while i < Len do
    begin
      while (i < Len) and ((P + i)^ in [' ', #9, ',']) do
        inc(i);
      s := i;
      while (i < Len) and ((P + i)^ <> ',') do
        inc(i);
      e := i;
      while (e > s) and ((P + e - 1)^ in [' ', #9]) do
        dec(e);
      if SameNoCase(P + s, e - s, Tok) then
        exit(true);
    end;
  end;
  Result := false;
end;

{ a chunked body from P[0..Len): hpOk with Used and the decoded Body.
  Pass 1 checks the framing and adds the sizes up; the decoded body is made
  once, at its size, by pass 2 (it used to grow by every chunk, copying what
  it had). Resume: where an earlier call on the same bytes stopped at a
  chunk boundary (I, Total; 0, 0 to start): an incomplete answer leaves the
  last boundary reached there, so the next call does not read the chunks
  again. }
function ParseChunked(P: PAnsiChar; Len: Integer; out Body: string;
                      out Used: Integer; var ResumeI, ResumeTotal: Integer): THttpParse;
var
  i, n, d, size, total, k, at: Integer;
  b: string;
begin
  Used := 0;
  Body := '';
  total := ResumeTotal;
  i := ResumeI;
  unsafe
    while true do
    begin
      { a chunk starts here (a boundary a later call can start from) }
      ResumeI := i;
      ResumeTotal := total;
      { size in hex [; extensions] CRLF }
      size := 0;
      n := 0;
      while i < Len do
      begin
        d := HexDigit((P + i)^);
        if d < 0 then
          break;
        if size > HttpLimits.MaxBodyBytes then
          exit(hpBodyTooLarge);
        size := size * 16 + d;
        inc(n);
        inc(i);
      end;
      if i >= Len then
        exit(hpIncomplete);
      if n = 0 then
        exit(hpBad);
      while (i < Len) and ((P + i)^ <> #13) do   { (extensions: ignored) }
      begin
        if (P + i)^ = #10 then
          exit(hpBad);
        inc(i);
      end;
      if i + 1 >= Len then
        exit(hpIncomplete);
      if (P + i + 1)^ <> #10 then
        exit(hpBad);
      i := i + 2;
      if size = 0 then
        break;
      total := total + size;
      if total > HttpLimits.MaxBodyBytes then
        exit(hpBodyTooLarge);
      if i + size + 2 > Len then
        exit(hpIncomplete);
      i := i + size;
      if ((P + i)^ <> #13) or ((P + i + 1)^ <> #10) then
        exit(hpBad);
      i := i + 2;
    end;
    { trailers (ignored) up to an empty line }
    while true do
    begin
      if i + 1 >= Len then
        exit(hpIncomplete);
      if ((P + i)^ = #13) and ((P + i + 1)^ = #10) then
      begin
        i := i + 2;
        break;
      end;
      while (i + 1 < Len) and not (((P + i)^ = #13) and ((P + i + 1)^ = #10)) do
        inc(i);
      if i + 1 >= Len then
        exit(hpIncomplete);
      i := i + 2;
    end;
    { pass 2: the chunks are whole and well formed: copy them }
    SetLengthRaw(b, total);
    k := 0;
    at := 0;
    while true do
    begin
      size := 0;
      while HexDigit((P + at)^) >= 0 do
      begin
        size := size * 16 + HexDigit((P + at)^);
        inc(at);
      end;
      while (P + at)^ <> #13 do
        inc(at);
      at := at + 2;
      if size = 0 then
        break;
      Move((P + at)^, b[k + 1], size);
      k := k + size;
      at := at + size + 2;
    end;
  end;
  Body := b;
  ResumeI := 0;
  ResumeTotal := 0;
  Used := i;
  Result := hpOk;
end;

function HttpParseRequest(P: PAnsiChar; Len: Integer; C: THttpContext;
                          out Used: Integer): THttpParse;
var
  headEnd, i, lineEnd, ls, colon, vs, ve, sp1, sp2: Integer;
  cl, v: Int64;
  hasCL, chunked, hasTE, http11, tooLarge: Boolean;
  connClose, connKeep: Boolean;
  bodyUsed: Integer;
  chunkBody: string;
begin
  Used := 0;
  { the head: up to the empty line }
  headEnd := FindHeadEnd(P, Len, tooLarge);
  if tooLarge then
    exit(hpHeadTooLarge);
  if headEnd < 0 then
    exit(hpIncomplete);
  C.FBuf := P;
  C.FNHeaders := 0;
  C.FChunked := false;
  C.FChunkedBody := '';
  C.FPathMade := false;
  C.FPath := '';
  { the request line: METHOD SP target SP HTTP/1.x }
  lineEnd := FindCR(P, 0, headEnd + 2);
  unsafe
    while (P + lineEnd + 1)^ <> #10 do
      lineEnd := FindCR(P, lineEnd + 1, headEnd + 2);
    sp1 := 0;
    while (sp1 < lineEnd) and ((P + sp1)^ <> ' ') do
    begin
      if not ((P + sp1)^ in ['A'..'Z', 'a'..'z', '0'..'9', '!', '#', '$', '%', '&', '''',
                             '*', '+', '-', '.', '^', '_', '`', '|', '~']) then
        exit(hpBad);
      inc(sp1);
    end;
    if (sp1 = 0) or (sp1 >= lineEnd) then
      exit(hpBad);
    sp2 := sp1 + 1;
    while (sp2 < lineEnd) and ((P + sp2)^ <> ' ') do
    begin
      if Ord((P + sp2)^) <= 32 then
        exit(hpBad);
      inc(sp2);
    end;
    if (sp2 = sp1 + 1) or (sp2 >= lineEnd) then
      exit(hpBad);
    C.FMethod.Off := 0;
    C.FMethod.Len := sp1;
    C.FTarget.Off := sp1 + 1;
    C.FTarget.Len := sp2 - sp1 - 1;
    C.FVersion.Off := sp2 + 1;
    C.FVersion.Len := lineEnd - sp2 - 1;
    if not (((P + C.FTarget.Off)^ = '/') or
            ((C.FTarget.Len = 1) and ((P + C.FTarget.Off)^ = '*'))) then
      exit(hpBad);
    if (C.FVersion.Len <> 8) or not SameNoCase(P + C.FVersion.Off, 5, 'http/') or
       ((P + C.FVersion.Off + 6)^ <> '.') then
      exit(hpBad);
    if ((P + C.FVersion.Off + 5)^ <> '1') or not ((P + C.FVersion.Off + 7)^ in ['0', '1']) then
      exit(hpBadVersion);
    http11 := (P + C.FVersion.Off + 7)^ = '1';
    C.FIsHead := (sp1 = 4) and (P^ = 'H') and ((P + 1)^ = 'E') and ((P + 2)^ = 'A') and
                 ((P + 3)^ = 'D');
    { the headers }
    hasCL := false;
    hasTE := false;
    chunked := false;
    connClose := false;
    connKeep := false;
    cl := 0;
    ls := lineEnd + 2;
    while ls < headEnd + 2 do
    begin
      i := FindCR(P, ls, headEnd + 2);
      while (P + i + 1)^ <> #10 do
        i := FindCR(P, i + 1, headEnd + 2);
      lineEnd := i;
      if (P + ls)^ in [' ', #9] then
        exit(hpBad);              { a folded line }
      colon := ls;
      while (colon < lineEnd) and ((P + colon)^ <> ':') do
      begin
        if (P + colon)^ in [' ', #9] then
          exit(hpBad);            { a space in a name }
        inc(colon);
      end;
      if (colon = ls) or (colon >= lineEnd) then
        exit(hpBad);
      vs := colon + 1;
      while (vs < lineEnd) and ((P + vs)^ in [' ', #9]) do
        inc(vs);
      ve := lineEnd;
      while (ve > vs) and ((P + ve - 1)^ in [' ', #9]) do
        dec(ve);
      if C.FNHeaders >= HttpLimits.MaxHeaders then
        exit(hpHeadTooLarge);
      if C.FNHeaders >= Length(C.FNames) then
      begin
        SetLength(C.FNames, C.FNHeaders + 16);
        SetLength(C.FValues, C.FNHeaders + 16);
      end;
      C.FNames[C.FNHeaders].Off := ls;
      C.FNames[C.FNHeaders].Len := colon - ls;
      C.FValues[C.FNHeaders].Off := vs;
      C.FValues[C.FNHeaders].Len := ve - vs;
      inc(C.FNHeaders);
      if SameNoCase(P + ls, colon - ls, 'content-length') then
      begin
        if ve = vs then
          exit(hpBad);
        v := 0;
        for i := vs to ve - 1 do
        begin
          if not ((P + i)^ in ['0'..'9']) then
            exit(hpBad);
          v := v * 10 + (Ord((P + i)^) - Ord('0'));
          if v > HttpLimits.MaxBodyBytes then
            exit(hpBodyTooLarge);
        end;
        if hasCL and (v <> cl) then
          exit(hpBad);            { two different lengths }
        hasCL := true;
        cl := v;
      end
      else if SameNoCase(P + ls, colon - ls, 'transfer-encoding') then
      begin
        hasTE := true;
        if not SameNoCase(P + vs, ve - vs, 'chunked') then
          exit(hpBad);            { (only chunked, alone) }
        chunked := true;
      end
      else if SameNoCase(P + ls, colon - ls, 'connection') then
      begin
        if HasToken(P + vs, ve - vs, 'close') then connClose := true;
        if HasToken(P + vs, ve - vs, 'keep-alive') then connKeep := true;
      end;
      ls := lineEnd + 2;
    end;
    if hasCL and hasTE then
      exit(hpBad);                { which one ends the request? refuse }
    if http11 then
      C.FKeepAlive := not connClose
    else
      C.FKeepAlive := connKeep and not connClose;
    { the body }
    C.FBodySpan.Off := headEnd + 4;
    if chunked then
    begin
      if not C.FResumable then
      begin
        C.FResumeI := 0;
        C.FResumeTotal := 0;
      end;
      Result := ParseChunked(P + headEnd + 4, Len - headEnd - 4, chunkBody, bodyUsed,
                             C.FResumeI, C.FResumeTotal);
      if Result <> hpIncomplete then
      begin
        C.FResumeI := 0;
        C.FResumeTotal := 0;
      end;
      if Result <> hpOk then
        exit;
      C.FChunked := true;
      C.FChunkedBody := chunkBody;
      C.FBodySpan.Len := 0;
      Used := headEnd + 4 + bodyUsed;
      C.ResetAnswer;   { a new request: a new answer }
      exit(hpOk);
    end;
  end;
  if Len - headEnd - 4 < cl then
    exit(hpIncomplete);
  C.FBodySpan.Len := Integer(cl);
  Used := headEnd + 4 + Integer(cl);
  C.ResetAnswer;     { a new request: a new answer }
  Result := hpOk;
end;

{ ---- THttpContext ---- }

constructor THttpContext.Create;
begin
  inherited Create;
  FSocket := -1;
  ResetAnswer;
end;

destructor THttpContext.Destroy;
begin
  unsafe
    if FBodyBuf <> nil then FreeMem(FBodyBuf);
  end;
  Data.Free;
  FRoute.Free;
  inherited Destroy;
end;

function THttpContext.GetRoute: TRouteContext;
begin
  if FRoute = nil then
    FRoute := TRouteContext.Create;
  Result := FRoute;
end;

procedure THttpContext.Shrink;
begin
  SetLength(FHdr, 0);
  FHdrLen := 0;
  unsafe
    if FBodyBuf <> nil then FreeMem(FBodyBuf);
  end;
  FBodyBuf := nil;
  FBodyLen := 0;
  FBodyCap := 0;
  { an idle keep-alive connection keeps its context: make it small }
  FRoute.Free;
  FRoute := nil;
  SetLength(FNames, 0);
  SetLength(FValues, 0);
  FNHeaders := 0;
  FBuf := nil;
  FPath := '';
  FPathMade := false;
  FChunkedBody := '';
  FChunked := false;
  ResetAnswer;
end;

procedure THttpContext.ResetAnswer;
begin
  FStatus := 200;
  FContentType := '';
  FHdrLen := 0;                { (the buffers are kept for the next answer) }
  FBody := '';
  FBodyLen := 0;
  FBuffered := false;
  FHeadLength := -1;
  FAnswered := false;
  FClose := false;
  FUpgraded := nil;
  FPending := '';
end;

function THttpContext.Span(const S: THttpSpan): string;
var
  r: string;
begin
  SetLength(r, S.Len);
  unsafe
    if S.Len > 0 then
      Move((FBuf + S.Off)^, r[1], S.Len);
  end;
  Result := r;
end;

function THttpContext.Method: string;
var
  p: PAnsiChar;
begin
  { the usual ones without an allocation }
  p := FBuf;
  unsafe
    case FMethod.Len of
      3: if (p^ = 'G') and ((p + 1)^ = 'E') and ((p + 2)^ = 'T') then exit('GET')
         else if (p^ = 'P') and ((p + 1)^ = 'U') and ((p + 2)^ = 'T') then exit('PUT');
      4: if (p^ = 'P') and ((p + 1)^ = 'O') and ((p + 2)^ = 'S') and ((p + 3)^ = 'T') then exit('POST')
         else if (p^ = 'H') and ((p + 1)^ = 'E') and ((p + 2)^ = 'A') and ((p + 3)^ = 'D') then exit('HEAD');
    end;
  end;
  Result := Span(FMethod);
end;

function THttpContext.RawPath: string;
var
  s: THttpSpan;
  i: Integer;
begin
  s := FTarget;
  unsafe
    for i := 0 to FTarget.Len - 1 do
      if (FBuf + FTarget.Off + i)^ = '?' then
      begin
        s.Len := i;
        break;
      end;
  end;
  Result := Span(s);
end;

function THttpContext.Path: string;
begin
  if not FPathMade then
  begin
    FPath := HttpUrlDecode(RawPath);
    FPathMade := true;
  end;
  Result := FPath;
end;

function THttpContext.Query: string;
var
  i: Integer;
  s: THttpSpan;
begin
  Result := '';
  unsafe
    for i := 0 to FTarget.Len - 1 do
      if (FBuf + FTarget.Off + i)^ = '?' then
      begin
        s.Off := FTarget.Off + i + 1;
        s.Len := FTarget.Len - i - 1;
        exit(Span(s));
      end
  end;
end;

function THttpContext.QueryParam(const Name: string): string;
var
  q, endq, i, ps, pe, ke: Integer;
  plain, match: Boolean;
  sp: THttpSpan;
begin
  Result := '';
  q := -1;
  unsafe
    for i := 0 to FTarget.Len - 1 do
      if (FBuf + FTarget.Off + i)^ = '?' then
      begin
        q := FTarget.Off + i + 1;
        break;
      end;
    if q < 0 then
      exit;
    endq := FTarget.Off + FTarget.Len;
    { the pairs are read where they are: only the value found is made }
    ps := q;
    while ps < endq do
    begin
      pe := ps;
      while (pe < endq) and ((FBuf + pe)^ <> '&') do
        Inc(pe);
      ke := ps;
      plain := true;
      while (ke < pe) and ((FBuf + ke)^ <> '=') do
      begin
        if ((FBuf + ke)^ = '%') or ((FBuf + ke)^ = '+') then
          plain := false;
        Inc(ke);
      end;
      if plain then
      begin
        match := ke - ps = Length(Name);
        i := 0;
        while match and (i < ke - ps) do
        begin
          if (FBuf + ps + i)^ <> Name[i + 1] then
            match := false;
          Inc(i);
        end;
      end
      else
      begin
        sp.Off := ps;
        sp.Len := ke - ps;
        match := HttpUrlDecode(Span(sp), true) = Name;
      end;
      if match then
      begin
        if ke >= pe then
          exit('');
        sp.Off := ke + 1;
        sp.Len := pe - ke - 1;
        exit(HttpUrlDecode(Span(sp), true));
      end;
      ps := pe + 1;
    end
  end;
end;

function THttpContext.Target: string;
begin
  Result := Span(FTarget);
end;

function THttpContext.Version: string;
begin
  Result := Span(FVersion);
end;

function THttpContext.HasHeader(const Name: string): Boolean;
var
  i: Integer;
begin
  unsafe
    for i := 0 to FNHeaders - 1 do
      if SameNoCaseBoth(FBuf + FNames[i].Off, FNames[i].Len, Name) then
        exit(true);
  end;
  Result := false;
end;

function THttpContext.Header(const Name: string): string;
var
  i: Integer;
begin
  unsafe
    for i := 0 to FNHeaders - 1 do
      if SameNoCaseBoth(FBuf + FNames[i].Off, FNames[i].Len, Name) then
        exit(Span(FValues[i]));
  end;
  Result := '';
end;

function THttpContext.HeaderCount: Integer;
begin
  Result := FNHeaders;
end;

function THttpContext.HeaderName(I: Integer): string;
begin
  Result := Span(FNames[I]);
end;

function THttpContext.HeaderValue(I: Integer): string;
begin
  Result := Span(FValues[I]);
end;

function THttpContext.Body: string;
begin
  if FChunked then
    Result := FChunkedBody
  else
    Result := Span(FBodySpan);
end;

function THttpContext.KeepAlive: Boolean;
begin
  Result := FKeepAlive and not FClose;
end;

procedure THttpContext.SetStatus(Code: Integer);
begin
  FStatus := Code;
  FAnswered := true;
end;

procedure THttpContext.SetContentType(const Value: string);
begin
  FContentType := Value;
  FAnswered := true;
end;

{ S at the end of the buffer P (Len bytes of Cap), growing it by doubling }
procedure BufAppend(var P: PAnsiChar; var Len, Cap: Integer; const S: string);
var
  n: Integer;
begin
  if S = '' then
    exit;
  unsafe
    if Len + Length(S) > Cap then
    begin
      n := Cap;
      if n < 256 then n := 256;
      while n < Len + Length(S) do
        if n > MaxInt div 2 then n := MaxInt else n := n * 2;
      ReallocMem(P, n);
      Cap := n;
    end;
    Move(S[1], (P + Len)^, Length(S));
  end;
  Len := Len + Length(S);
end;

{ S at the end of the safe header buffer B (Len used), growing by doubling }
procedure CharBufAppend(var B: THttpCharBuf; var Len: Integer;
                        const S: specialize TReadOnlySpan<AnsiChar>);
var
  n, slen: Integer;
begin
  slen := Length(S);
  if slen = 0 then
    exit;
  if Len + slen > Length(B) then
  begin
    n := Length(B);
    if n < 256 then n := 256;
    while n < Len + slen do
      n := n * 2;
    SetLength(B, n);
  end;
  SpanCopy(S, B[Len..Len + slen - 1]);
  Len := Len + slen;
end;

{ the header line that starts with Low (lowercase, with its colon) in
  B[0..Len): where it starts, and its length with the CRLF; -1: none }
function FindHeaderLine(const B: THttpCharBuf; Len: Integer; const Low: string;
                        out LineLen: Integer): Integer;
var
  i, e, nlow: Integer;
begin
  i := 0;
  nlow := Length(Low);
  while i < Len do
  begin
    e := i;
    while (e < Len) and (B[e] <> #13) do
      Inc(e);
    if (e - i >= nlow) and SameNoCaseSpan(B[i..i + nlow - 1], Low) then
    begin
      LineLen := e + 2 - i;
      exit(i);
    end;
    i := e + 2;
  end;
  Result := -1;
end;

procedure THttpContext.SetHeader(const Name, Value: string);
var
  at, n: Integer;
begin
  { drop a line of the same name, then add }
  at := FindHeaderLine(FHdr, FHdrLen, LowerCase(Name) + ':', n);
  if at >= 0 then
  begin
    if at + n < FHdrLen then
      SpanCopy(FHdr[at + n..FHdrLen - 1], FHdr[at..FHdrLen - n - 1]);
    FHdrLen := FHdrLen - n;
  end;
  CharBufAppend(FHdr, FHdrLen, Name);
  CharBufAppend(FHdr, FHdrLen, ': ');
  CharBufAppend(FHdr, FHdrLen, Value);
  CharBufAppend(FHdr, FHdrLen, CRLF);
  FAnswered := true;
end;

procedure THttpContext.AddHeader(const Name, Value: string);
begin
  CharBufAppend(FHdr, FHdrLen, Name);
  CharBufAppend(FHdr, FHdrLen, ': ');
  CharBufAppend(FHdr, FHdrLen, Value);
  CharBufAppend(FHdr, FHdrLen, CRLF);
  FAnswered := true;
end;

procedure THttpContext.Write(const S: string);
begin
  if not FBuffered then
  begin
    { what Send gave comes first }
    FBodyLen := 0;
    BufAppend(FBodyBuf, FBodyLen, FBodyCap, FBody);
    FBody := '';
    FBuffered := true;
  end;
  BufAppend(FBodyBuf, FBodyLen, FBodyCap, S);
  FAnswered := true;
end;

function THttpContext.BodyLength: Integer;
begin
  if FHeadLength >= 0 then
    Result := Integer(FHeadLength)
  else if FBuffered then
    Result := FBodyLen
  else
    Result := Length(FBody);
end;

function THttpContext.GetResponseBody: string;
begin
  if not FBuffered then
    exit(FBody);
  SetLength(Result, FBodyLen);
  unsafe
    if FBodyLen > 0 then
      Move(FBodyBuf^, Result[1], FBodyLen)
  end;
end;

procedure THttpContext.Send(Code: Integer; const CType, Content: string);
begin
  FStatus := Code;
  FContentType := CType;
  FBody := Content;
  FBuffered := false;
  FAnswered := true;
end;

procedure THttpContext.Text(Code: Integer; const Content: string);
begin
  Send(Code, 'text/plain; charset=utf-8', Content);
end;

procedure THttpContext.Html(Code: Integer; const Content: string);
begin
  Send(Code, 'text/html; charset=utf-8', Content);
end;

procedure THttpContext.Json(Code: Integer; const Content: string);
begin
  Send(Code, 'application/json', Content);
end;

procedure THttpContext.Redirect(Code: Integer; const Location: string);
begin
  SetHeader('Location', Location);
  Send(Code, 'text/html; charset=utf-8',
       '<a href="' + HttpHtmlEscape(Location) + '">' + HttpStatusText(Code) + '</a>.' + #10);
end;

procedure THttpTakeover.Closed(C: TLoopConn);
begin
end;

procedure THttpContext.Upgrade(const Next: THttpHandler);
begin
  if (FStream <> nil) or (FLoopStream <> nil) then
    raise Exception.Create('nethttp: an HTTP/2 connection cannot be upgraded (WebSockets need HTTP/1.1)');
  FUpgraded := Next;
end;

function THttpContext.UpgradePending: string;
begin
  Result := FPending;
end;

{ an upgrade to run now: a 101 with Then set }
function Upgrading(C: THttpContext): Boolean;
begin
  Result := Assigned(C.FUpgraded) and (C.FStatus = 101);
end;

procedure THttpContext.Close;
begin
  FClose := true;
end;

procedure THttpContext.Defer;
begin
  if FConn = nil then
    raise Exception.Create('nethttp: Defer is for the loop engine (HttpServeLoop)');
  FDeferred := true;
end;


{ S into R at Pos (R long enough) }
procedure Put(var R: THttpCharBuf; var Pos: Integer;
              const S: specialize TReadOnlySpan<AnsiChar>); inline;
var
  k: Integer;
begin
  k := Length(S);
  if k > 0 then
  begin
    SpanCopy(S, R[Pos..Pos + k - 1]);
    Pos := Pos + k;
  end;
end;

function THttpContext.BuildResponse(WithBytes: Boolean): string;
const
  CT = 'Content-Type: ';
  CL = 'Content-Length: ';
  CONN_KEEP = 'Connection: keep-alive'#13#10;
  CONN_CLOSE = 'Connection: close'#13#10;
var
  r: THttpCharBuf;
  code, text, len, conn: string;
  noBody, withBody: Boolean;
  n, pos: Integer;
begin
  { one allocation: the length first, then the pieces }
  if (FStatus = 101) and Assigned(FUpgraded) then
    conn := 'Connection: Upgrade'#13#10
  else if KeepAlive then conn := CONN_KEEP else conn := CONN_CLOSE;
  noBody := (FStatus < 200) or (FStatus = 204) or (FStatus = 304);
  withBody := not noBody and not FIsHead and WithBytes;
  code := IntToStr(FStatus);
  text := HttpStatusText(FStatus);
  n := 9 + Length(code) + 1 + Length(text) + 2 + Length(conn) + FHdrLen + 2;
  if not noBody then
  begin
    len := IntToStr(BodyLength);
    n := n + Length(CL) + Length(len) + 2;
    if FContentType <> '' then
      n := n + Length(CT) + Length(FContentType) + 2;
  end;
  if withBody then
    n := n + BodyLength;
  SetLength(r, n);
  pos := 0;
  Put(r, pos, 'HTTP/1.1 ');
  Put(r, pos, code);
  Put(r, pos, ' ');
  Put(r, pos, text);
  Put(r, pos, CRLF);
  if not noBody then
  begin
    if FContentType <> '' then
    begin
      Put(r, pos, CT);
      Put(r, pos, FContentType);
      Put(r, pos, CRLF);
    end;
    Put(r, pos, CL);
    Put(r, pos, len);
    Put(r, pos, CRLF);
  end;
  Put(r, pos, conn);
  if FHdrLen > 0 then
  begin
    SpanCopy(FHdr[0..FHdrLen - 1], r[pos..pos + FHdrLen - 1]);
    pos := pos + FHdrLen;
  end;
  Put(r, pos, CRLF);
  if withBody then
    if FBuffered then
    begin
      if FBodyLen > 0 then
      begin
        unsafe
        Move(FBodyBuf^, r[pos], FBodyLen);
      end;
      end;
    end
    else
      Put(r, pos, FBody);
  Result := SpanToString(r[0..n - 1]);
end;

function THttpContext.Response: string;
begin
  Result := BuildResponse(True);
end;

function THttpContext.ResponseHead: string;
begin
  Result := BuildResponse(False);
end;

function THttpContext.SendsBody: Boolean;
begin
  Result := not ((FStatus < 200) or (FStatus = 204) or (FStatus = 304)) and
            not FIsHead and (FHeadLength < 0) and (BodyLength > 0);
end;

function THttpContext.BodyPtr: PAnsiChar;
begin
  if FBuffered then
    Result := FBodyBuf
  else
    Result := PAnsiChar(FBody);
end;

{ the answer onto a loop connection: a big body goes from where it is into
  the output buffer, not through a string made of head + body first }
procedure THttpContext.WriteTo(C: TLoopConn);
begin
  if SendsBody and (BodyLength >= 4096) then
  begin
    C.Write(ResponseHead);
    C.WriteBuf(BodyPtr, BodyLength);
  end
  else
    C.Write(Response);
end;

{ ---- routers ---- }

function RouterHandler(R: THttpRouter): THttpHandler;
begin
  Result := procedure(C: THttpContext) => begin
    case R.Serve(C.Method, C.Path, C, C.Route) of
      rrNotFound:
        if not C.Answered then
          C.Text(404, '404 page not found' + #10);
      rrMethodNotAllowed:
        if not C.Answered then
        begin
          C.SetHeader('Allow', C.Route.AllowedMethods);
          C.Text(405, '405 method not allowed' + #10);
        end;
    end;
  end;
end;

{ ---- files ---- }

function c_fopen(name, mode: PChar): Pointer; cdecl; external 'c' name 'fopen';
function c_fread(buf: Pointer; size, count: Int64; f: Pointer): Int64; cdecl; external 'c' name 'fread';
function c_fclose(f: Pointer): LongInt; cdecl; external 'c' name 'fclose';
{$IFDEF MSWINDOWS}
{ (its fseeko and ftello have offsets of 32 bits) }
function c_fseek(f: Pointer; off: Int64; whence: LongInt): LongInt; cdecl; external 'c' name '_fseeki64';
function c_ftell(f: Pointer): Int64; cdecl; external 'c' name '_ftelli64';
{$ELSE}
function c_fseek(f: Pointer; off: Int64; whence: LongInt): LongInt; cdecl; external 'c' name 'fseeko';
function c_ftell(f: Pointer): Int64; cdecl; external 'c' name 'ftello';
{$ENDIF}

{ the size of an open file by seeking to its end and back; -1 when it cannot
  seek (a pipe) }
function OpenFileSize(f: Pointer): Int64;
begin
  Result := -1;
  unsafe
    if c_fseek(f, 0, 2) <> 0 then
      exit;
    Result := c_ftell(f);
    if c_fseek(f, 0, 0) <> 0 then
      Result := -1
  end;
end;

const
  { the largest file ServeFile sends: an answer is one string and, on the
    loop engine, one output buffer, with room left for its head and what TLS
    adds to it }
  MAX_FILE_BYTES = MaxInt - 16 * 1024 * 1024;

{ the whole file: made once at its size and read straight into the result
  (the bytes it has when opened: a file that shrinks gives what is there,
  one that grows is cut at the size seen); a file that cannot say its size
  (a pipe) is read in pieces. False with TooLarge: over MAX_FILE_BYTES }
function ReadWholeFile(const Name: string; out Content: string;
                       out TooLarge: Boolean): Boolean;
var
  f: Pointer;
  buf: array[0..65535] of AnsiChar;
  n, used, size: Int64;
  r: string;
begin
  Result := false;
  TooLarge := false;
  Content := '';
  unsafe
    f := c_fopen(PChar(Name), 'rb');
    if f = nil then
      exit;
    r := '';
    used := 0;
    size := OpenFileSize(f);
    if size > MAX_FILE_BYTES then
      TooLarge := true
    else if size >= 0 then
    begin
      if size > 0 then
      begin
        SetLengthRaw(r, size);
        used := c_fread(PChar(r), 1, size, f);
        if used < size then
          SetLength(r, used);
      end;
    end
    else
      repeat
        n := c_fread(@buf[0], 1, sizeof(buf), f);
        if used + n > MAX_FILE_BYTES then
        begin
          TooLarge := true;
          break;
        end;
        if n > 0 then
        begin
          SetLength(r, used + n);
          Move(buf[0], r[used + 1], n);
          used := used + n;
        end;
      until n < sizeof(buf);
    c_fclose(f);
  end;
  if TooLarge then
    exit;
  Content := r;
  Result := true;
end;

{ the size of the file, or -1 }
function FileLength(const Name: string): Int64;
var
  f: Pointer;
begin
  unsafe
  f := c_fopen(PChar(Name), 'rb');
  if f = nil then
    exit(-1);
  Result := OpenFileSize(f);
  c_fclose(f);
end;
end;

procedure ServeFile(C: THttpContext; const Name: string);
var
  fn, content: string;
  size: Int64;
  tooLarge: Boolean;
begin
  fn := Name;
  if DirectoryExists(fn) then
  begin
    if (fn = '') or (fn[Length(fn)] <> '/') then
      fn := fn + '/';
    fn := fn + 'index.html';
  end;
  if not FileExists(fn) then
  begin
    C.Text(404, '404 page not found' + #10);
    exit;
  end;
  if C.FIsHead then
  begin
    { HEAD: the length and type, without reading the file }
    size := FileLength(fn);
    if size < 0 then
    begin
      C.Text(500, 'the file could not be read' + #10);
      exit;
    end;
    if size > MAX_FILE_BYTES then
    begin
      C.Text(500, 'the file is too large to send' + #10);  { as GET answers }
      exit;
    end;
    C.Send(200, HttpContentType(fn), '');
    C.FHeadLength := size;
    exit;
  end;
  if not ReadWholeFile(fn, content, tooLarge) then
  begin
    if tooLarge then
      C.Text(500, 'the file is too large to send' + #10)
    else
      C.Text(500, 'the file could not be read' + #10);
    exit;
  end;
  C.Send(200, HttpContentType(fn), content);
end;

function FileServer(Root: string): THttpRouter.THandler;
var
  base: string;
begin
  base := Root;
  if (base <> '') and (base[Length(base)] = '/') then
    SetLength(base, Length(base) - 1);
  Result := procedure(C: THttpContext; RC: TRouteContext) => begin
    var rest: string;
    if not RC.HasParam('*', rest) then
      rest := C.Path
    else
      rest := '/' + rest; { C.Path is already decoded: decoding again would read %2574 as t }
    if not HttpSafePath(rest) then
    begin
      C.Text(403, '403 forbidden' + #10);
      exit;
    end;
    ServeFile(C, base + rest);
  end;
end;

{ ---- a request that cannot be parsed ---- }

procedure BadRequest(Ctx: THttpContext; Res: THttpParse);
var
  code: Integer;
begin
  code := HttpErrorStatus(Res);
  Ctx.ResetAnswer;
  Ctx.FKeepAlive := false;
  Ctx.FIsHead := false;
  Ctx.FMethod.Len := 0;
  Ctx.FTarget.Len := 0;
  Ctx.FNHeaders := 0;
  Ctx.FBodySpan.Len := 0;
  Ctx.FChunked := false;
  Ctx.FStatus := code;
  if Assigned(HttpOnBadRequest) then
    HttpOnBadRequest(Ctx)
  else
    Ctx.Text(code, HttpStatusText(code) + #10);
  Ctx.Close;
end;

{ ---- serving on netloop ---- }

{ every whole request in the connection's input, answered in order; stops
  at a deferred one (its Complete goes on) }
procedure LoopPump(Ctx: THttpContext);
var
  c: TLoopConn;
  off, used: Integer;
  res: THttpParse;
begin
  c := Ctx.FConn;
  off := 0;
  Ctx.FInPump := true;
  unsafe
    while not c.Closing do
    begin
      res := HttpParseRequest(c.InPtr + off, c.InCount - off, Ctx, used);
      if res = hpIncomplete then
        break;
      if res <> hpOk then
      begin
        BadRequest(Ctx, res);
        c.Write(Ctx.Response);
        c.Close;
        if Assigned(Ctx.FAfter) then Ctx.FAfter(Ctx);
        off := c.InCount;
        break;
      end;
      Ctx.FHandler(Ctx);
      off := off + used;
      if Ctx.FDeferred then
      begin
        c.Hold := true;          { a peer that closes its side still gets it }
        break;
      end;
      Ctx.WriteTo(c);
      if Assigned(Ctx.FAfter) then Ctx.FAfter(Ctx);
      if Upgrading(Ctx) then
      begin
        { the connection is the upgrade's now: no more HTTP on it }
        Ctx.FInPump := false;
        c.Consume(off);
        c.Obj := nil;
        Ctx.FUpgraded(Ctx);
        Ctx.Free;
        if c.Obj is THttpTakeover then
        begin
          if c.InCount > 0 then
            THttpTakeover(c.Obj).Data(c);  { what came with the request }
        end
        else
          c.Close;
        exit;
      end;
      if not Ctx.KeepAlive then
        c.Close;
    end;
    Ctx.FInPump := false;
    c.Consume(off);
    if (c.InCount = 0) and not Ctx.FDeferred then
      if Ctx.Data = nil then
      begin
        { idle: no context at all (the next bytes make one) }
        c.Obj := nil;
        Ctx.Free;
      end
      else
        Ctx.Shrink;              { (it keeps the program's Data) }
  end;
end;

procedure Complete2(Ctx: THttpContext); forward;

procedure THttpContext.Complete;
var
  c: TLoopConn;
begin
  if not FDeferred then
    exit;
  FDeferred := false;
  if FInPump then
    exit;                      { completed before its handler returned }
  if FOrphan then
  begin
    Free;                      { the connection is gone }
    exit;
  end;
  if FLoopStream <> nil then
  begin
    Complete2(Self);
    exit;
  end;
  c := FConn;
  c.Hold := false;
  WriteTo(c);
  if Assigned(FAfter) then FAfter(Self);
  if not KeepAlive then
    c.Close
  else
    LoopPump(Self);            { the requests that came meanwhile }
end;

type
  { what a server's connections are served with (a lambda that passes a
    captured closure on as an argument would call it instead: p3 bug) }
  THttpLoopBinding = class
    Handler, After: THttpHandler;
  end;

var
  { the Obj of a connection of which nothing came yet: it may still turn out
    to be HTTP/2 (only its first bytes can say so: later ones may be what a
    proxy passed on) }
  LoopFresh: TObject;

procedure LoopOpen(C: TLoopConn);
  requires C <> nil;
  modifies C.Obj;
begin
  C.Obj := LoopFresh;          { (a context comes with the first bytes) }
end;

function LoopIsHttp2(C: TLoopConn; B: THttpLoopBinding; out Wait: Boolean): Boolean; forward;

procedure LoopClose(C: TLoopConn);
var
  ctx: THttpContext;
  t: THttpTakeover;
begin
  if C.Obj is THttpTakeover then
  begin
    t := THttpTakeover(C.Obj);
    C.Obj := nil;
    t.Closed(C);
    t.Free;
    exit;
  end;
  if C.Obj = LoopFresh then
    C.Obj := nil;
  ctx := THttpContext(C.Obj);
  C.Obj := nil;
  if ctx = nil then
    exit;
  if ctx.FDeferred then
  begin
    ctx.FOrphan := true;       { Complete frees it }
    ctx.FConn := nil;
  end
  else
    ctx.Free;
end;

procedure LoopData(C: TLoopConn; B: THttpLoopBinding);
var
  ctx: THttpContext;
  wait: Boolean;
begin
  if C.Obj is THttpTakeover then
  begin
    THttpTakeover(C.Obj).Data(C);
    exit;
  end;
  if C.Obj = LoopFresh then
  begin
    if LoopIsHttp2(C, B, wait) or wait then
      exit;
    C.Obj := nil;
  end;
  ctx := THttpContext(C.Obj);
  if ctx = nil then
  begin
    if C.InCount = 0 then
      exit;                    { (the peer closed, idle) }
    ctx := THttpContext.Create;
    ctx.FResumable := true;
    ctx.FConn := C;
    ctx.FHandler := B.Handler;
    ctx.FAfter := B.After;
    C.Obj := ctx;
  end;
  if not ctx.FDeferred then
    LoopPump(ctx);             { (may free ctx: the connection is idle) }
end;

procedure HttpServeLoop(Server: TNetLoopServer; const Handler: THttpHandler;
                        const After: THttpHandler = nil);
var
  b: THttpLoopBinding;
begin
  b := THttpLoopBinding.Create;   { (lives as long as the server's callbacks) }
  b.Handler := Handler;
  b.After := After;
  Server.OnOpen := @LoopOpen;
  Server.OnClose := @LoopClose;
  Server.OnData := procedure(C: TLoopConn) => LoopData(C, b);
end;

procedure HttpsServeLoop(Server: TNetLoopServer; TlsConfig: TTlsServerConfig;
                         const Handler: THttpHandler;
                         const After: THttpHandler = nil);
begin
  TlsEnableLoop(Server, TlsConfig);
  HttpServeLoop(Server, Handler, After);
end;

function THttpContext.IsTls: Boolean;
begin
  Result := (FTls <> nil) or ((FConn <> nil) and (FConn.Codec is TTlsLoopCodec));
end;

function THttpContext.TlsServerName: string;
begin
  if FTls <> nil then
    Result := FTls.ServerName
  else if (FConn <> nil) and (FConn.Codec is TTlsLoopCodec) then
    Result := TTlsLoopCodec(FConn.Codec).Engine.ServerName
  else
    Result := '';
end;

function THttpContext.TlsAlpn: string;
begin
  if FTls <> nil then
    Result := FTls.Alpn
  else if (FConn <> nil) and (FConn.Codec is TTlsLoopCodec) then
    Result := TTlsLoopCodec(FConn.Codec).Engine.NegotiatedAlpn
  else
    Result := '';
end;

function THttpContext.TlsCipherSuite: Word;
begin
  if FTls <> nil then
    Result := FTls.CipherSuite
  else if (FConn <> nil) and (FConn.Codec is TTlsLoopCodec) then
    Result := TTlsLoopCodec(FConn.Codec).Engine.CipherSuite
  else
    Result := 0;
end;

{ ---- HTTP/2 ---- }

{ the bytes at P[0..Len) can be the start of HTTP/2 (all of it: Whole) }
function StartsHttp2(P: PAnsiChar; Len: Integer; out Whole: Boolean): Boolean;
var
  i: Integer;
begin
  Whole := Len >= Length(Http2Preface);
  unsafe
    for i := 0 to Length(Http2Preface) - 1 do
      if i >= Len then
        break
      else if (P + i)^ <> Http2Preface[i + 1] then
        exit(false);
  end;
  Result := true;
end;

{ The request with these headers as HttpParseRequest would leave it: spans of a buffer,
  which is made here: method, target, version, the headers, the body. }
function THttpContext.FromStream(const H: THttpHeaders; const Version, Content: string): THttpParse;
var
  b: THttp2Buffer;
  i, cookie: Integer;
  target, host: string;

  function Add(const T: string): THttpSpan;
  begin
    Result.Off := b.Count;
    Result.Len := Length(T);
    b.Add(T);
  end;

  procedure AddLine(const Name, Value: string);
  begin
    if FNHeaders >= Length(FNames) then
    begin
      SetLength(FNames, FNHeaders + 16);
      SetLength(FValues, FNHeaders + 16);
    end;
    FNames[FNHeaders] := Add(Name);
    FValues[FNHeaders] := Add(Value);
    FNHeaders := FNHeaders + 1;
  end;

begin
  b.Clear;
  FNHeaders := 0;
  FChunked := false;
  FChunkedBody := '';
  FPathMade := false;
  FPath := '';
  FKeepAlive := true;
  FMethod := Add(HttpValue(h, ':method'));
  FIsHead := HttpValue(h, ':method') = 'HEAD';
  target := HttpValue(h, ':path');
  host := HttpValue(h, ':authority');
  FTarget := Add(target);
  FVersion := Add(Version);
  if Length(h) > HttpLimits.MaxHeaders then
    exit(hpHeadTooLarge);
  if host <> '' then
    AddLine('host', host);
  cookie := -1;
  for i := 0 to High(h) do
    if h[i].Name[1] = ':' then
      continue
    else if (h[i].Name = 'host') and (host <> '') then
      continue                     { (:authority says it) }
    else if h[i].Name <> 'cookie' then
      AddLine(h[i].Name, h[i].Value)
    else if cookie < 0 then
      cookie := i;
  if cookie >= 0 then
  begin
    { one header again (RFC 9113, 8.2.3) }
    AddLine('cookie', h[cookie].Value);
    for i := cookie + 1 to High(h) do
      if h[i].Name = 'cookie' then
      begin
        b.Add('; ');
        b.Add(h[i].Value);
      end;
    FValues[FNHeaders - 1].Len := b.Count - FValues[FNHeaders - 1].Off;
  end;
  FBodySpan := Add(Content);
  FOwn := b.Take;
  FBuf := PAnsiChar(FOwn);
  ResetAnswer;
  { what HttpParseRequest refuses in a target (and CONNECT, which has none) }
  if (target = '') or ((target[1] <> '/') and (target <> '*')) then
    exit(hpBad);
  for i := 1 to Length(target) do
    if Ord(target[i]) <= 32 then
      exit(hpBad);
  Result := hpOk;
end;

{ the answer, on its stream }
procedure THttpContext.Answer2;
var
  h: THttpHeaders;
  n, i, start, colon: Integer;
  line, name: string;
  noBody: Boolean;

  procedure Put2(const Name, Value: string);
  begin
    if n = Length(h) then
      SetLength(h, n * 2 + 8);
    h[n] := HttpHeader(Name, Value);
    n := n + 1;
  end;

begin
  n := 0;
  noBody := (FStatus = 204) or (FStatus = 304);
  if not noBody then
  begin
    if FContentType <> '' then
      Put2('content-type', Trim(FContentType));
    Put2('content-length', IntToStr(BodyLength));
  end;
  { the program's lines, each 'Name: value' and CRLF }
  start := 0;
  for i := 0 to FHdrLen - 2 do
    if (FHdr[i] = #13) and (FHdr[i + 1] = #10) then
    begin
      line := SpanToString(FHdr[start..i - 1]);
      start := i + 2;
      colon := Pos(':', line);
      name := LowerCase(Copy(line, 1, colon - 1));
      case name of
        { about an HTTP/1.1 connection: not said here }
        'connection', 'keep-alive', 'proxy-connection', 'transfer-encoding', 'upgrade': ;
        'content-length': ;            { (said already) }
      else
        Put2(name, Trim(Copy(line, colon + 1, Length(line) - colon)));
      end;
    end;
  SetLength(h, n);
  if FLoopStream <> nil then
  begin
    FLoopStream.SendHeaders(FStatus, h, not SendsBody);
    if SendsBody then
      FLoopStream.Write(GetResponseBody, true);
  end
  else if SendsBody then
  begin
    FStream.SendHeaders(FStatus, h);
    FStream.Write(GetResponseBody, true);
  end
  else
    FStream.SendHeaders(FStatus, h, true);
end;

{ One request that is a stream, in its task. }
procedure ServeStream(S: THttpStream; Tls: TTlsStream; const Handler, After: THttpHandler);
var
  ctx: THttpContext;
  res: THttpParse;
  body: THttp2Buffer;
  part: string;
  late: Boolean;
begin
  ctx := THttpContext.Create;
  try
    ctx.FStream := S;
    ctx.FTls := Tls;
    res := hpOk;
    body.Clear;
    S.TimeoutMs := HttpLimits.RequestTimeoutMs;
    late := false;
    try
      part := S.Read;
      while part <> '' do
      begin
        if Length(part) > HttpLimits.MaxBodyBytes - body.Count then
        begin
          res := hpBodyTooLarge;
          break;
        end;
        body.Add(part);
        part := S.Read;
      end;
    except
      on E: EHttpStreamTimeout do
        late := true;
    end;
    if res = hpOk then
      res := ctx.FromStream(S.Headers, S.Version, body.Take);
    if late then
      ctx.Text(408, HttpStatusText(408) + #10)
    else if res = hpOk then
      Handler(ctx)
    else
      BadRequest(ctx, res);
    if ctx.FStatus < 200 then
      raise Exception.Create('nethttp: an answer with the status ' + IntToStr(ctx.FStatus) +
                             ' over ' + S.Version);
    ctx.Answer2;
    if Assigned(After) then After(ctx);
    if ctx.FClose and (res = hpOk) then
      S.CloseConnection;
  finally
    ctx.FTls := nil;
    ctx.Free;
  end;
end;

type
  { (as THttpLoopBinding) }
  THttpStreamBinding = class
    Handler, After: THttpHandler;
    procedure Serve(S: THttp2Stream);
  end;

procedure THttpStreamBinding.Serve(S: THttp2Stream);
begin
  ServeStream(S, S.Connection.Tls, Handler, After);
end;

{ what a nethttp server says to nethttp2 of its limits }
function Settings2: THttp2Settings;
begin
  Result := Http2DefaultSettings;
  Result.MaxHeaderListSize := HttpLimits.MaxHeadBytes;
  Result.IdleTimeoutMs := HttpLimits.IdleTimeoutMs;
  Result.StallTimeoutMs := HttpLimits.RequestTimeoutMs;
end;

{ the rest of a connection that turned out to be HTTP/2 }
function ServeHttp2(Sock: TSocket; Tls: TTlsStream; Handler, After: THttpHandler;
                    const Start: string): async;
var
  b: THttpStreamBinding;
begin
  b := THttpStreamBinding.Create;
  b.Handler := Handler;
  b.After := After;
  { (the connection frees b, after the last handler) }
  await Http2ServeConn(Sock, Tls, procedure(S: THttp2Stream) => b.Serve(S), Settings2,
                       Start, b);
end;

{ ---- HTTP/2 on the loop engine ---- }

type
  { one request while it comes and while it is answered (its stream's Obj) }
  THttpLoopRequest = class
    Ctx: THttpContext;
    Body: THttp2Buffer;
    Answered: Boolean;           { (before its end: the rest is not kept) }
    destructor Destroy; override;
  end;

  THttp2Takeover = class(THttpTakeover)
    Http2: THttp2LoopConn;
    Binding: THttpLoopBinding;
    constructor Create(C: TLoopConn; B: THttpLoopBinding);
    destructor Destroy; override;
    procedure Data(C: TLoopConn); override;
    procedure Closed(C: TLoopConn); override;
    procedure OnHeaders(S: THttp2LoopStream);
    procedure OnData(S: THttp2LoopStream; const Part: string);
    procedure OnEnd(S: THttp2LoopStream);
    procedure OnSent(S: THttp2LoopStream);
    procedure OnClose(S: THttp2LoopStream);
  end;

destructor THttpLoopRequest.Destroy;
begin
  if Ctx <> nil then
    if Ctx.FInPump then
      { (the answer under way ended the stream: Answer frees it) }
      Ctx.FOrphan := true
    else if Ctx.FDeferred then
    begin
      Ctx.FOrphan := true;       { Complete frees it }
      Ctx.FConn := nil;
      Ctx.FLoopStream := nil;
    end
    else
      Ctx.Free;
  inherited Destroy;
end;

{ sends Ctx's answer. Ctx may be over when this returns. }
procedure Answer2Loop(Ctx: THttpContext; Shut: Boolean);
var
  h: THttp2LoopConn;
begin
  h := Ctx.FLoopStream.Connection;
  if Ctx.FStatus < 200 then
    raise Exception.Create('nethttp: an answer with the status ' + IntToStr(Ctx.FStatus) +
                           ' over HTTP/2');
  THttpLoopRequest(Ctx.FLoopStream.Obj).Answered := true;
  Ctx.FInPump := true;
  Ctx.Answer2;
  if Assigned(Ctx.FAfter) then Ctx.FAfter(Ctx);
  Shut := Shut and Ctx.FClose;
  Ctx.FInPump := false;
  if Ctx.FOrphan then
    Ctx.Free;
  if Shut then
    h.Shutdown;
end;

procedure Complete2(Ctx: THttpContext);
begin
  Answer2Loop(Ctx, true);
end;

constructor THttp2Takeover.Create(C: TLoopConn; B: THttpLoopBinding);
var
  e: THttp2LoopEvents;
begin
  inherited Create;
  Binding := B;
  e.OnHeaders := procedure(S: THttp2LoopStream) => OnHeaders(S);
  e.OnData := procedure(S: THttp2LoopStream; const Part: string) => OnData(S, Part);
  e.OnEnd := procedure(S: THttp2LoopStream) => OnEnd(S);
  e.OnSent := procedure(S: THttp2LoopStream) => OnSent(S);
  e.OnClose := procedure(S: THttp2LoopStream) => OnClose(S);
  Http2 := THttp2LoopConn.Create(C, e, Settings2);
end;

destructor THttp2Takeover.Destroy;
begin
  Http2.Free;
  inherited Destroy;
end;

procedure THttp2Takeover.Data(C: TLoopConn);
begin
  Http2.Data;
end;

procedure THttp2Takeover.Closed(C: TLoopConn);
begin
  Http2.Closed;
end;

procedure THttp2Takeover.OnHeaders(S: THttp2LoopStream);
var
  r: THttpLoopRequest;
begin
  r := THttpLoopRequest.Create;
  r.Body.Clear;
  S.Obj := r;
end;

{ the context of S's request, as far as its headers and body go }
procedure MakeContext(T: THttp2Takeover; S: THttp2LoopStream; R: THttpLoopRequest;
                      out Res: THttpParse);
begin
  R.Ctx := THttpContext.Create;
  R.Ctx.FLoopStream := S;
  R.Ctx.FConn := T.Http2.Conn;
  R.Ctx.FHandler := T.Binding.Handler;
  R.Ctx.FAfter := T.Binding.After;
  Res := R.Ctx.FromStream(S.Headers, 'HTTP/2', R.Body.Take);
end;

procedure THttp2Takeover.OnData(S: THttp2LoopStream; const Part: string);
var
  r: THttpLoopRequest;
  res: THttpParse;
begin
  r := THttpLoopRequest(S.Obj);
  if r.Answered then
    exit;
  if Length(Part) <= HttpLimits.MaxBodyBytes - r.Body.Count then
  begin
    r.Body.Add(Part);
    exit;
  end;
  r.Body.Clear;
  MakeContext(Self, S, r, res);
  BadRequest(r.Ctx, hpBodyTooLarge);
  Answer2Loop(r.Ctx, false);
end;

procedure THttp2Takeover.OnEnd(S: THttp2LoopStream);
var
  r: THttpLoopRequest;
  res: THttpParse;
begin
  r := THttpLoopRequest(S.Obj);
  if r.Answered then
    exit;
  MakeContext(Self, S, r, res);
  if res <> hpOk then
    BadRequest(r.Ctx, res)
  else
  begin
    r.Ctx.FInPump := true;
    Binding.Handler(r.Ctx);
    r.Ctx.FInPump := false;
    if r.Ctx.FDeferred then
      exit;
  end;
  Answer2Loop(r.Ctx, res = hpOk);
end;

{ answered before the request's end: the peer need not send the rest }
procedure THttp2Takeover.OnSent(S: THttp2LoopStream);
begin
  S.Cancel(H2NoError);
end;

procedure THttp2Takeover.OnClose(S: THttp2LoopStream);
begin
  S.Obj.Free;
  S.Obj := nil;
end;

{ C, of which only the first bytes came, is HTTP/2 (and is served as that
  now). Wait: it may be, when more came. }
function LoopIsHttp2(C: TLoopConn; B: THttpLoopBinding; out Wait: Boolean): Boolean;
var
  whole: Boolean;
  t: THttp2Takeover;
begin
  Wait := false;
  if C.InCount = 0 then
    exit(false);
  if C.Codec is TTlsLoopCodec then
    Result := TTlsLoopCodec(C.Codec).Engine.NegotiatedAlpn = 'h2'
  else
  begin
    Result := HttpLimits.Http2 and StartsHttp2(C.InPtr, C.InCount, whole);
    if Result and not whole then
    begin
      Wait := true;
      exit(false);
    end;
  end;
  if Result then
  begin
    t := THttp2Takeover.Create(C, B);
    C.Obj := t;
    t.Data(C);
  end;
end;

{ ---- serving on netasync ---- }

const
{$IFDEF MSWINDOWS}
  EINTR_ = 10004;              { WSAEINTR }
  EAGAIN_ = 10035;             { WSAEWOULDBLOCK }
  MSG_NOSIGNAL_ = 0;
{$ELSE}
  EINTR_ = 4;
{$IFDEF DARWIN}
  EAGAIN_ = 35;
  MSG_NOSIGNAL_ = 0;           { (NetAccept's sockets have SO_NOSIGPIPE) }
{$ELSE}
  EAGAIN_ = 11;
  MSG_NOSIGNAL_ = $4000;
{$ENDIF}
{$ENDIF}

{$IFDEF MSWINDOWS}
function WSAGetLastError: LongInt; cdecl; external 'ws2_32' name 'WSAGetLastError';
{ Winsock: a SOCKET is pointer-sized, recv and send return an int }
function ws_recv(s: Int64; buf: Pointer; len: LongInt; flags: LongInt): LongInt; cdecl;
  external 'ws2_32' name 'recv';
function ws_send(s: Int64; buf: Pointer; len: LongInt; flags: LongInt): LongInt; cdecl;
  external 'ws2_32' name 'send';

{ the last socket error (Winsock keeps it per thread, not in errno) }
function c_errno: LongInt;
begin
  Result := WSAGetLastError;
end;

function c_recv(s: LongInt; buf: Pointer; len: Int64; flags: LongInt): Int64;
begin
  Result := ws_recv(s, buf, LongInt(len), flags);
end;

function c_send(s: LongInt; buf: Pointer; len: Int64; flags: LongInt): Int64;
begin
  Result := ws_send(s, buf, LongInt(len), flags);
end;
{$ELSE}
var
  c_errno: LongInt; external 'c' name 'errno';

function c_recv(s: LongInt; buf: Pointer; len: Int64; flags: LongInt): Int64; cdecl; external 'c' name 'recv';
function c_send(s: LongInt; buf: Pointer; len: Int64; flags: LongInt): Int64; cdecl; external 'c' name 'send';
{$ENDIF}

{ every byte, parking the task on EAGAIN (no task per call); false: the
  peer is gone, or RequestTimeoutMs passed without progress }
function SendAll(Sock: TSocket; P: PAnsiChar; Len: Integer): Boolean;
var
  off: Integer;
  n: Int64;
  e, bits: Integer;
begin
  off := 0;
  unsafe
    while off < Len do
    begin
      n := c_send(Sock, P + off, Len - off, MSG_NOSIGNAL_);
      if n > 0 then
      begin
        off := off + Integer(n);
        continue;
      end;
      e := c_errno;
      if (n < 0) and (e = EINTR_) then
        continue;
      if (n < 0) and (e = EAGAIN_) then
      begin
        bits := NetWaitFdUntil(Sock, false, true, HttpLimits.RequestTimeoutMs);
        if (bits and NW_TIMEOUT) <> 0 then
          exit(false);
        continue;
      end;
      exit(false);
    end;
  end;
  Result := true;
end;

function HttpServeConn(Sock: TSocket; Handler: THttpHandler; After: THttpHandler): async;
var
  ctx: THttpContext;
  buf: PAnsiChar;
  cap, len, start, used, e, bits, wait: Integer;
  n: Int64;
  res: THttpParse;
  resp, start2: string;
  peerGone, first, whole, http2: Boolean;
begin
  NetSetNoDelay(Sock);
  ctx := THttpContext.Create;
  ctx.FResumable := true;
  ctx.FSocket := Sock;
  cap := 0;
  buf := nil;
  len := 0;
  first := HttpLimits.Http2;     { it may still turn out to be HTTP/2 }
  http2 := false;
  unsafe
    start := 0;                   { the pipelined bytes before it are done with }
    peerGone := false;
    try
      while true do
      begin
        if first and (len > 0) then
        begin
          first := StartsHttp2(buf, len, whole);
          http2 := first and whole;
          if http2 then
          begin
            SetLength(start2, len);
            Move(buf^, start2[1], len);
            break;
          end;
        end;
        if (len > start) and not first then
          res := HttpParseRequest(buf + start, len - start, ctx, used)
        else
          res := hpIncomplete;
        if res = hpIncomplete then
        begin
          if peerGone then
            exit;                 { (with half a request, or none) }
          if start > 0 then
          begin
            { move what is left down, once per receive (not per request) }
            len := len - start;
            if len > 0 then
              Move((buf + start)^, buf^, len);
            start := 0;
          end;
          if len = cap then
          begin
            if cap = 0 then cap := 4096 else cap := cap * 2;
            ReallocMem(buf, cap);
          end;
          n := c_recv(Sock, buf + len, cap - len, 0);
          if n > 0 then
          begin
            len := len + Integer(n);
            continue;
          end;
          if n = 0 then
          begin
            peerGone := true;
            continue;
          end;
          e := c_errno;
          if e = EINTR_ then
            continue;
          if e <> EAGAIN_ then
            exit;
          if len = 0 then
          begin
            { idle: no buffer (and a small context) while waiting }
            FreeMem(buf);
            buf := nil;
            cap := 0;
            ctx.Shrink;
            wait := HttpLimits.IdleTimeoutMs;
          end
          else
            wait := HttpLimits.RequestTimeoutMs;
          if wait > 0 then
            bits := NetWaitFdUntil(Sock, true, false, wait)
          else
            bits := NetWaitFd(Sock, true, false);
          if (bits and NW_TIMEOUT) <> 0 then
            exit;
          continue;
        end;
        if res <> hpOk then
        begin
          BadRequest(ctx, res);
          resp := ctx.Response;
          SendAll(Sock, PAnsiChar(resp), Length(resp));
          if Assigned(After) then After(ctx);
          exit;
        end;
        Handler(ctx);
        if ctx.SendsBody and (ctx.BodyLength >= 16384) then
        begin
          { a big body goes from where it is, after its head }
          resp := ctx.ResponseHead;
          if not SendAll(Sock, PAnsiChar(resp), Length(resp)) then
            exit;
          if not SendAll(Sock, ctx.BodyPtr, ctx.BodyLength) then
            exit;
        end
        else
        begin
          resp := ctx.Response;
          if not SendAll(Sock, PAnsiChar(resp), Length(resp)) then
            exit;
        end;
        if Assigned(After) then After(ctx);
        if Upgrading(ctx) then
        begin
          { the connection is the upgrade's: it gets what came after the
            request, and the socket closes (finally) when it returns }
          start := start + used;
          SetLength(ctx.FPending, len - start);
          if len > start then
            Move((buf + start)^, ctx.FPending[1], len - start);
          ctx.FUpgraded(ctx);
          exit;
        end;
        if not ctx.KeepAlive then
          exit;
        { the next request: what followed this one }
        start := start + used;
      end;
    finally
      if buf <> nil then
        FreeMem(buf);
      ctx.Free;
      if not http2 then
        NetClose(Sock);
    end
  end;
  if http2 then
    await ServeHttp2(Sock, nil, Handler, After, start2);
end;

function HttpLaunch(Sock: TSocket; Handler: THttpHandler; After: THttpHandler): async;
begin
  { on the pool: a task started any other way stays on this thread }
  await Pool.Run(HttpServeConn(Sock, Handler, After));
end;

procedure HttpDropped(E: Exception);
begin
  { a connection that broke: nothing to answer }
end;

function HttpServeAsync(Listener: TSocket; Handler: THttpHandler; After: THttpHandler;
                        OnPool: Boolean): async;
begin
  while true do
    if OnPool then
      detached(HttpDropped) HttpLaunch(NetAcceptDirect(Listener), Handler, After)
    else
      detached(HttpDropped) HttpServeConn(NetAcceptDirect(Listener), Handler, After);
end;

function TlsSendAll(Tls: TTlsStream; P: PAnsiChar; Len: Integer): Boolean;
begin
  Result := true;
  if Len <= 0 then
    exit;
  try
    Tls.WritePtr(P, Len);
  except
    on ENetError do
      Result := false;
  end;
end;

function HttpsServeConn(Sock: TSocket; TlsConfig: TTlsServerConfig;
                        Handler: THttpHandler; After: THttpHandler): async;
var
  tls: TTlsStream;
  ctx: THttpContext;
  buf: PAnsiChar;
  cap, len, start, used, got, bits, wait: Integer;
  res: THttpParse;
  resp: string;
  peerGone: Boolean;
begin
  NetSetNoDelay(Sock);
  try
    tls := TlsAcceptDirect(Sock, TlsConfig, true);
  except
    on ENetError do
      exit;
  end;
  if tls.Alpn = 'h2' then
  begin
    await ServeHttp2(Sock, tls, Handler, After, '');
    exit;
  end;
  ctx := THttpContext.Create;
  ctx.FResumable := true;
  ctx.FSocket := Sock;
  ctx.FTls := tls;
  cap := 0;
  buf := nil;
  len := 0;
  start := 0;
  peerGone := false;
  unsafe
    try
      while true do
      begin
        if len > start then
          res := HttpParseRequest(buf + start, len - start, ctx, used)
        else
          res := hpIncomplete;
        if res = hpIncomplete then
        begin
          if peerGone then
            exit;
          if start > 0 then
          begin
            len := len - start;
            if len > 0 then
              Move((buf + start)^, buf^, len);
            start := 0;
          end;
          if (len = 0) and (tls.Engine.PeekPlaintextCount = 0) then
          begin
            if buf <> nil then
            begin
              FreeMem(buf);
              buf := nil;
              cap := 0;
            end;
            ctx.Shrink;
            wait := HttpLimits.IdleTimeoutMs;
            if wait > 0 then
            begin
              bits := NetWaitFdUntil(Sock, true, false, wait);
              if (bits and NW_TIMEOUT) <> 0 then
                exit;
            end;
          end;
          if len = cap then
          begin
            if cap = 0 then cap := 4096 else cap := cap * 2;
            ReallocMem(buf, cap);
          end;
          try
            got := tls.ReadInto(buf + len, cap - len);
          except
            on ENetError do
              exit;
          end;
          if got > 0 then
          begin
            len := len + got;
            continue;
          end;
          peerGone := true;
          continue;
        end;
        if res <> hpOk then
        begin
          BadRequest(ctx, res);
          resp := ctx.Response;
          TlsSendAll(tls, PAnsiChar(resp), Length(resp));
          if Assigned(After) then After(ctx);
          exit;
        end;
        Handler(ctx);
        if ctx.SendsBody and (ctx.BodyLength >= 16384) then
        begin
          resp := ctx.ResponseHead;
          if not TlsSendAll(tls, PAnsiChar(resp), Length(resp)) then
            exit;
          if not TlsSendAll(tls, ctx.BodyPtr, ctx.BodyLength) then
            exit;
        end
        else
        begin
          resp := ctx.Response;
          if not TlsSendAll(tls, PAnsiChar(resp), Length(resp)) then
            exit;
        end;
        if Assigned(After) then After(ctx);
        if Upgrading(ctx) then
        begin
          start := start + used;
          SetLength(ctx.FPending, len - start);
          if len > start then
            Move((buf + start)^, ctx.FPending[1], len - start);
          ctx.FUpgraded(ctx);
          exit;
        end;
        if not ctx.KeepAlive then
          exit;
        start := start + used;
      end;
    finally
      if buf <> nil then
        FreeMem(buf);
      try
        tls.CloseNotify;
      except
      end;
      ctx.Free;
      tls.Free;
    end
  end;
end;

function HttpsLaunch(Sock: TSocket; TlsConfig: TTlsServerConfig;
                     Handler: THttpHandler; After: THttpHandler): async;
begin
  await Pool.Run(HttpsServeConn(Sock, TlsConfig, Handler, After));
end;

function HttpsServeAsync(Listener: TSocket; TlsConfig: TTlsServerConfig;
                         Handler: THttpHandler; After: THttpHandler;
                         OnPool: Boolean): async;
begin
  if TlsConfig = nil then
    raise ETlsError.Create('nethttp: HttpsServeAsync requires a TTlsServerConfig');
  while true do
    if OnPool then
      detached(HttpDropped) HttpsLaunch(NetAcceptDirect(Listener), TlsConfig, Handler, After)
    else
      detached(HttpDropped) HttpsServeConn(NetAcceptDirect(Listener), TlsConfig, Handler, After);
end;

{ ---- HTTP/1.1 & HTTPS Client ---- }

procedure THttpClientOptions.AddHeader(const Name, Value: string);
var
  n: Integer;
begin
  n := Length(Headers);
  SetLength(Headers, n + 1);
  Headers[n].Name := Name;
  Headers[n].Value := Value;
end;

function THttpClientResponse.Header(const Name: string): string;
var
  i: Integer;
begin
  for i := 0 to High(Headers) do
    if SameText(Headers[i].Name, Name) then
      exit(Headers[i].Value);
  Result := '';
end;

function THttpClientResponse.HasHeader(const Name: string): Boolean;
var
  i: Integer;
begin
  for i := 0 to High(Headers) do
    if SameText(Headers[i].Name, Name) then
      exit(true);
  Result := false;
end;

function HttpDefaultClientOptions: THttpClientOptions;
begin
  Result.Headers := nil;
  Result.ContentType := '';
  Result.TlsConfig := nil;
  Result.FollowRedirects := true;
  Result.MaxRedirects := 5;
end;

procedure ParseHttpUrl(const Url: string; out IsHttps: Boolean;
                       out Host: string; out Port: Integer; out Target: string);
var
  rest, hostPort: string;
  p, hashPos: Integer;
begin
  if SameText(Copy(Url, 1, 8), 'https://') then
  begin
    IsHttps := true;
    Port := 443;
    rest := Copy(Url, 9, MaxInt);
  end
  else if SameText(Copy(Url, 1, 7), 'http://') then
  begin
    IsHttps := false;
    Port := 80;
    rest := Copy(Url, 8, MaxInt);
  end
  else
    raise EHttpError.Create('nethttp: unsupported URL scheme in ' + Url);

  hashPos := Pos('#', rest);
  if hashPos > 0 then
    rest := Copy(rest, 1, hashPos - 1);

  p := Pos('/', rest);
  if p = 0 then
  begin
    hostPort := rest;
    Target := '/';
  end
  else
  begin
    hostPort := Copy(rest, 1, p - 1);
    Target := Copy(rest, p, MaxInt);
  end;

  p := Pos(':', hostPort);
  if p > 0 then
  begin
    Host := Copy(hostPort, 1, p - 1);
    Port := StrToIntDef(Copy(hostPort, p + 1, MaxInt), -1);
    if (Port <= 0) or (Port > 65535) then
      raise EHttpError.Create('nethttp: invalid port in ' + Url);
  end
  else
    Host := hostPort;

  if Host = '' then
    raise EHttpError.Create('nethttp: missing host in ' + Url);
end;

function ResolveRedirectUrl(const BaseUrl, Location: string): string;
var
  isHttps: Boolean;
  host, target, scheme, portPart: string;
  port: Integer;
begin
  if SameText(Copy(Location, 1, 7), 'http://') or
     SameText(Copy(Location, 1, 8), 'https://') then
    exit(Location);
  ParseHttpUrl(BaseUrl, isHttps, host, port, target);
  if isHttps then
  begin
    scheme := 'https://';
    if port = 443 then portPart := '' else portPart := ':' + IntToStr(port);
  end
  else
  begin
    scheme := 'http://';
    if port = 80 then portPart := '' else portPart := ':' + IntToStr(port);
  end;
  if (Location <> '') and (Location[1] = '/') then
    Result := scheme + host + portPart + Location
  else
    Result := scheme + host + portPart + '/' + Location;
end;

function HasOptHeader(const Headers: THttpHeaderArray; const Name: string): Boolean;
var
  i: Integer;
begin
  for i := 0 to High(Headers) do
    if SameText(Headers[i].Name, Name) then
      exit(true);
  Result := false;
end;

function ClientHasToken(const Value, Token: string): Boolean;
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

function ParseHexChunkSize(const Line: string; out Size: Integer): Boolean;
var
  s: string;
  semi, i, d: Integer;
  v: Int64;
  ch: AnsiChar;
begin
  Result := false;
  Size := 0;
  s := Line;
  semi := Pos(';', s);
  if semi > 0 then
    s := Copy(s, 1, semi - 1);
  s := Trim(s);
  if s = '' then
    exit;
  v := 0;
  for i := 1 to Length(s) do
  begin
    ch := s[i];
    if (ch >= '0') and (ch <= '9') then d := Ord(ch) - Ord('0')
    else if (ch >= 'a') and (ch <= 'f') then d := Ord(ch) - Ord('a') + 10
    else if (ch >= 'A') and (ch <= 'F') then d := Ord(ch) - Ord('A') + 10
    else exit;
    v := (v shl 4) or d;
    if v > HttpLimits.MaxBodyBytes then
      raise EHttpError.Create('nethttp: chunked response exceeds MaxBodyBytes');
  end;
  Size := Integer(v);
  Result := true;
end;

function ClientRecvSome(Sock: TSocket; Tls: TTlsStream): string;
var
  buf: array[0..16383] of AnsiChar;
  n: LongInt;
begin
  if Tls <> nil then
    n := Tls.ReadInto(@buf[0], SizeOf(buf))
  else
    n := NetReadIntoDirect(Sock, @buf[0], SizeOf(buf));
  if n <= 0 then
    exit('');
  SetLength(Result, Integer(n));
  unsafe
    Move(buf[0], Result[1], Integer(n))
  end;
end;

procedure ClientSendAll(Sock: TSocket; Tls: TTlsStream; const Data: string);
begin
  if Data = '' then
    exit;
  if Tls <> nil then
    Tls.WritePtr(@Data[1], Length(Data))
  else
    NetSendPtrDirect(Sock, @Data[1], Length(Data));
end;

function HttpSingleRequest(const Method, Url, Body: string;
                           const Opts: THttpClientOptions): async THttpClientResponse;
var
  isHttps, isChunked, hasNoBody: Boolean;
  host, target, hostHdr, req, raw, headPart, line, rest, chunkOut, chunkPiece: string;
  port, headEnd, sp1, sp2, colon, hdrCount, i, clVal, chunkSize, crlfPos, curPos: Integer;
  sock: TSocket;
  tls: TTlsStream;
  res: THttpClientResponse;
begin
  ParseHttpUrl(Url, isHttps, host, port, target);
  FillChar(res, SizeOf(res), 0);
  res.FinalUrl := Url;
  res.IsTls := isHttps;

  if (isHttps and (port = 443)) or ((not isHttps) and (port = 80)) then
    hostHdr := host
  else
    hostHdr := host + ':' + IntToStr(port);

  req := Method + ' ' + target + ' HTTP/1.1'#13#10;
  if not HasOptHeader(Opts.Headers, 'Host') then
    req := req + 'Host: ' + hostHdr + #13#10;
  if not HasOptHeader(Opts.Headers, 'User-Agent') then
    req := req + 'User-Agent: p3-nethttp/1.0'#13#10;
  if not HasOptHeader(Opts.Headers, 'Connection') then
    req := req + 'Connection: close'#13#10;
  if (Opts.ContentType <> '') and not HasOptHeader(Opts.Headers, 'Content-Type') then
    req := req + 'Content-Type: ' + Opts.ContentType + #13#10;
  for i := 0 to High(Opts.Headers) do
    req := req + Opts.Headers[i].Name + ': ' + Opts.Headers[i].Value + #13#10;
  if not HasOptHeader(Opts.Headers, 'Content-Length') and
     not HasOptHeader(Opts.Headers, 'Transfer-Encoding') and
     ((Body <> '') or SameText(Method, 'POST') or SameText(Method, 'PUT') or SameText(Method, 'PATCH')) then
    req := req + 'Content-Length: ' + IntToStr(Length(Body)) + #13#10;
  req := req + #13#10;

  sock := InvalidSocket;
  tls := nil;
  if isHttps then
  begin
    tls := await TlsConnect(host, port, Opts.TlsConfig);
    res.TlsCipherSuite := tls.CipherSuite;
    res.TlsAlpn := tls.Alpn;
  end
  else
  begin
    sock := await NetConnect(host, port);
    NetSetNoDelay(sock);
  end;

  try
    ClientSendAll(sock, tls, req);
    if Body <> '' then
      ClientSendAll(sock, tls, Body);

    raw := '';
    headEnd := 0;
    while headEnd = 0 do
    begin
      chunkPiece := ClientRecvSome(sock, tls);
      if chunkPiece = '' then
        raise EHttpError.Create('nethttp: server closed connection before response headers');
      raw := raw + chunkPiece;
      headEnd := Pos(#13#10#13#10, raw);
      if (headEnd = 0) and (Length(raw) > HttpLimits.MaxHeadBytes) then
        raise EHttpError.Create('nethttp: response headers exceed MaxHeadBytes');
    end;

    headPart := Copy(raw, 1, headEnd - 1);
    raw := Copy(raw, headEnd + 4, MaxInt);

    { Parse status line }
    crlfPos := Pos(#13#10, headPart);
    if crlfPos = 0 then
    begin
      line := headPart;
      rest := '';
    end
    else
    begin
      line := Copy(headPart, 1, crlfPos - 1);
      rest := Copy(headPart, crlfPos + 2, MaxInt);
    end;
    sp1 := Pos(' ', line);
    if (sp1 < 6) or (Copy(line, 1, 5) <> 'HTTP/') then
      raise EHttpError.Create('nethttp: invalid HTTP status line: ' + line);
    res.Version := Copy(line, 1, sp1 - 1);
    line := TrimLeft(Copy(line, sp1 + 1, MaxInt));
    sp2 := Pos(' ', line);
    if sp2 = 0 then
    begin
      res.Status := StrToIntDef(line, -1);
      res.StatusText := '';
    end
    else
    begin
      res.Status := StrToIntDef(Copy(line, 1, sp2 - 1), -1);
      res.StatusText := Copy(line, sp2 + 1, MaxInt);
    end;
    if (res.Status < 100) or (res.Status > 999) then
      raise EHttpError.Create('nethttp: invalid HTTP status code');

    { Parse headers }
    hdrCount := 0;
    while rest <> '' do
    begin
      crlfPos := Pos(#13#10, rest);
      if crlfPos = 0 then
      begin
        line := rest;
        rest := '';
      end
      else
      begin
        line := Copy(rest, 1, crlfPos - 1);
        rest := Copy(rest, crlfPos + 2, MaxInt);
      end;
      if line = '' then
        continue;
      colon := Pos(':', line);
      if colon <= 1 then
        raise EHttpError.Create('nethttp: malformed response header');
      SetLength(res.Headers, hdrCount + 1);
      res.Headers[hdrCount].Name := Trim(Copy(line, 1, colon - 1));
      res.Headers[hdrCount].Value := Trim(Copy(line, colon + 1, MaxInt));
      Inc(hdrCount);
    end;

    hasNoBody := SameText(Method, 'HEAD') or
                 ((res.Status >= 100) and (res.Status < 200)) or
                 (res.Status = 204) or (res.Status = 304);
    if hasNoBody then
    begin
      res.Body := '';
      Result := res;
      exit;
    end;

    isChunked := ClientHasToken(res.Header('Transfer-Encoding'), 'chunked');
    if isChunked then
    begin
      chunkOut := '';
      curPos := 1;
      while true do
      begin
        while Pos(#13#10, Copy(raw, curPos, MaxInt)) = 0 do
        begin
          chunkPiece := ClientRecvSome(sock, tls);
          if chunkPiece = '' then
            raise EHttpError.Create('nethttp: truncated chunk header');
          raw := raw + chunkPiece;
        end;
        crlfPos := curPos + Pos(#13#10, Copy(raw, curPos, MaxInt)) - 1;
        line := Copy(raw, curPos, crlfPos - curPos);
        curPos := crlfPos + 2;
        if not ParseHexChunkSize(line, chunkSize) then
          raise EHttpError.Create('nethttp: invalid chunk size "' + line + '"');
        if chunkSize = 0 then
        begin
          { Consume trailers up to blank line CRLF }
          while Pos(#13#10, Copy(raw, curPos, MaxInt)) <> 1 do
          begin
            crlfPos := Pos(#13#10, Copy(raw, curPos, MaxInt));
            if crlfPos = 0 then
            begin
              chunkPiece := ClientRecvSome(sock, tls);
              if chunkPiece = '' then
                break;
              raw := raw + chunkPiece;
            end
            else
              curPos := curPos + crlfPos + 1;
          end;
          break;
        end;
        if Length(chunkOut) + chunkSize > HttpLimits.MaxBodyBytes then
          raise EHttpError.Create('nethttp: chunked response body exceeds MaxBodyBytes');
        while Length(raw) - curPos + 1 < chunkSize + 2 do
        begin
          chunkPiece := ClientRecvSome(sock, tls);
          if chunkPiece = '' then
            raise EHttpError.Create('nethttp: truncated chunk body');
          raw := raw + chunkPiece;
        end;
        chunkOut := chunkOut + Copy(raw, curPos, chunkSize);
        if Copy(raw, curPos + chunkSize, 2) <> #13#10 then
          raise EHttpError.Create('nethttp: missing CRLF after chunk payload');
        curPos := curPos + chunkSize + 2;
        if curPos > 32768 then
        begin
          raw := Copy(raw, curPos, MaxInt);
          curPos := 1;
        end;
      end;
      res.Body := chunkOut;
    end
    else if res.HasHeader('Content-Length') then
    begin
      clVal := StrToIntDef(Trim(res.Header('Content-Length')), -1);
      if (clVal < 0) or (clVal > HttpLimits.MaxBodyBytes) then
        raise EHttpError.Create('nethttp: invalid or oversized Content-Length');
      while Length(raw) < clVal do
      begin
        chunkPiece := ClientRecvSome(sock, tls);
        if chunkPiece = '' then
          raise EHttpError.Create('nethttp: truncated response body');
        raw := raw + chunkPiece;
      end;
      res.Body := Copy(raw, 1, clVal);
    end
    else
    begin
      while true do
      begin
        chunkPiece := ClientRecvSome(sock, tls);
        if chunkPiece = '' then
          break;
        if Length(raw) + Length(chunkPiece) > HttpLimits.MaxBodyBytes then
          raise EHttpError.Create('nethttp: response body exceeds MaxBodyBytes');
        raw := raw + chunkPiece;
      end;
      res.Body := raw;
    end;

    Result := res;
  finally
    if tls <> nil then
    begin
      try
        tls.CloseNotify;
      except
      end;
      tls.Free;
    end
    else if sock <> InvalidSocket then
      NetClose(sock);
  end;
end;

function HttpRequest(const Method, Url: string; const Body: string;
                     const Opts: THttpClientOptions): async THttpClientResponse;
var
  curMethod, curUrl, curBody, loc: string;
  curOpts: THttpClientOptions;
  hops, maxHops: Integer;
  res: THttpClientResponse;
begin
  curMethod := UpperCase(Method);
  curUrl := Url;
  curBody := Body;
  curOpts := Opts;
  if curOpts.MaxRedirects = 0 then
    maxHops := 5
  else if curOpts.MaxRedirects < 0 then
    maxHops := 0
  else
    maxHops := curOpts.MaxRedirects;

  hops := 0;
  while true do
  begin
    res := await HttpSingleRequest(curMethod, curUrl, curBody, curOpts);
    if not curOpts.FollowRedirects or (hops >= maxHops) or
       not ((res.Status = 301) or (res.Status = 302) or (res.Status = 303) or
            (res.Status = 307) or (res.Status = 308)) then
      exit(res);
    loc := res.Header('Location');
    if loc = '' then
      exit(res);
    curUrl := ResolveRedirectUrl(curUrl, loc);
    if (res.Status = 303) or
       (((res.Status = 301) or (res.Status = 302)) and (curMethod = 'POST')) then
    begin
      curMethod := 'GET';
      curBody := '';
      curOpts.ContentType := '';
    end;
    Inc(hops);
  end;
end;

function HttpRequest(const Method, Url: string; const Body: string;
                     TlsConfig: TTlsClientConfig): async THttpClientResponse;
var
  opts: THttpClientOptions;
begin
  opts := HttpDefaultClientOptions;
  opts.TlsConfig := TlsConfig;
  Result := await HttpRequest(Method, Url, Body, opts);
end;

function HttpGet(const Url: string;
                 TlsConfig: TTlsClientConfig): async THttpClientResponse;
begin
  Result := await HttpRequest('GET', Url, '', TlsConfig);
end;

function HttpPost(const Url, ContentType, Body: string;
                  TlsConfig: TTlsClientConfig): async THttpClientResponse;
var
  opts: THttpClientOptions;
begin
  opts := HttpDefaultClientOptions;
  opts.ContentType := ContentType;
  opts.TlsConfig := TlsConfig;
  Result := await HttpRequest('POST', Url, Body, opts);
end;

initialization
  HttpLimits.MaxHeadBytes := 16384;
  HttpLimits.MaxHeaders := 100;
  HttpLimits.MaxBodyBytes := 8 * 1024 * 1024;
  HttpLimits.IdleTimeoutMs := 75000;
  HttpLimits.RequestTimeoutMs := 30000;
  HttpLimits.Http2 := true;
  LoopFresh := TObject.Create;

{$ENDIF}

end.
