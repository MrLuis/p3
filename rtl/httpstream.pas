{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* httpstream - one HTTP request and its answer, whatever carries them. Needs
   --mode=objfpc.

   A THttpStream is what the versions of HTTP have in common: headers, a body
   that is read and written in pieces, both at once, and trailers. nethttp2's
   THttp2Stream is one. What is written for THttpStream does not know what is
   below it: a TGrpcServer answers any of them.

     procedure Answer(S: THttpStream);
     begin
       S.SendHeaders(200, [HttpHeader('content-type', 'text/plain')]);
       S.Write('hello ' + S.Header(':path'), true);
     end;

   A request's line is there as HTTP/2 has it, in headers whose names start
   with a colon (:method, :scheme, :authority, :path), and an answer's status
   is :status. Names are in small letters. *)
unit httpstream;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses httpstream_needs_mode_objfpc;
{$ELSE}

uses sysutils, threading;

type
  THttpHeader = record
    Name, Value: string;
    Sensitive: Boolean;        { for no table of a header compression (received: it was sent so) }
  end;
  THttpHeaders = array of THttpHeader;

  { What the methods of a stream raise. }
  EHttpStreamError = class(Exception);

  { A wait that took longer than the stream's TimeoutMs, or its DeadlineAt. }
  EHttpStreamTimeout = class(EHttpStreamError);

  { why a stream ended before its time }
  THttpBroken = (
    hbProtocol,                { an error, of an end or of the connection; and what is not below }
    hbCancelled,               { one of the ends gave it up }
    hbRefused,                 { the other end did nothing of it: it can be sent again }
    hbOverload,                { the other end finds it too much }
    hbSecurity);               { the connection is not secure enough for it }

  { A stream that ended before its time: the peer or this end cancelled it, or
    the connection ended. }
  EHttpStreamBroken = class(EHttpStreamError)
    Why: THttpBroken;
    ErrorCode: Int64;          { the number that the protocol has for it }
    ByPeer: Boolean;
    Lost: Boolean;             { its connection ended (not by this end) }
  end;

  { One request and its answer, at either end. What waits here (Headers, Read,
    Write) parks the calling task; one task may read a stream while another
    writes it, on any threads. Each raises EHttpStreamBroken once the stream was
    cancelled or the connection ended (Read: after the bytes that did come), and
    EOperationCancelled when the task's own token is cancelled, which leaves
    the stream as it is. A client frees its streams, which cancels those that
    are not over. }
  THttpStream = class
  public
    { how long Headers, Read and Write may wait without anything happening,
      in ms (0, as it is at first: any time); then they raise
      EHttpStreamTimeout, and the stream is as it was }
    TimeoutMs: Integer;
    { when any of these waits ends with EHttpStreamTimeout, whatever happened
      meanwhile, by GetTickCount64 (0, as it is at first: never) }
    DeadlineAt: Int64;
    { ---- receiving ---- }
    { the request's headers, or the answer's (waits for them) }
    function Headers: THttpHeaders; virtual; abstract;
    { one of them ('' if absent) }
    function Header(const Name: string): string;
    { the answer's status (-1: these are not an answer's headers) }
    function Status: Integer;
    { the next bytes of the body, at most Max: '' at its end. What is not
      read holds the sender back. }
    function Read(Max: Integer = MaxInt): string; virtual; abstract;
    { the rest of the body; EHttpStreamError if it is over Max bytes }
    function ReadAll(Max: Integer = 64 * 1024 * 1024): string;
    { what came after the body (once Read gave '') }
    function Trailers: THttpHeaders; virtual; abstract;
    { ---- sending ---- }
    { (a server's) the answer's status, then its headers. EndStream: it has
      no body }
    procedure SendHeaders(Status: Integer; const Headers: array of THttpHeader;
                          EndStream: Boolean = false); virtual; abstract;
    { all of Data; waits while the peer has no room for it. EndStream: the
      last (this end is done; the other may still send) }
    procedure Write(const Data: string; EndStream: Boolean = false); virtual; abstract;
    { ends it with these headers after the body }
    procedure SendTrailers(const Headers: array of THttpHeader); virtual; abstract;
    { gives it up }
    procedure Cancel; virtual; abstract;
    { cancelled when the stream is, or its connection ends. A server's handler
      runs in a scope of it. }
    function Token: TCancelToken; virtual; abstract;
    { ---- what carries it ---- }
    { as HTTP/2 }
    function Version: string; virtual; abstract;
    { its connection takes no more requests, and ends when those under way
      have }
    procedure CloseConnection; virtual; abstract;
  end;

function HttpHeader(const Name, Value: string; Sensitive: Boolean = false): THttpHeader;
{ the value of the first header with this name (in small letters), or '' }
function HttpValue(const Headers: THttpHeaders; const Name: string): string;
{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}
function HttpHeader(const Name, Value: string; Sensitive: Boolean): THttpHeader;
begin
  Result.Name := Name;
  Result.Value := Value;
  Result.Sensitive := Sensitive;
end;

function HttpValue(const Headers: THttpHeaders; const Name: string): string;
var
  i: Integer;
begin
  for i := 0 to High(Headers) do
    if Headers[i].Name = Name then
      exit(Headers[i].Value);
  Result := '';
end;

function THttpStream.Header(const Name: string): string;
begin
  Result := HttpValue(Headers, Name);
end;

function THttpStream.Status: Integer;
begin
  Result := StrToIntDef(HttpValue(Headers, ':status'), -1);
end;

function THttpStream.ReadAll(Max: Integer): string;
var
  part: string;
  n, size: Integer;
begin
  Result := Read;
  n := Length(Result);
  part := Result;
  while part <> '' do
  begin
    if n > Max then
      raise EHttpStreamError.Create('httpstream: a body over ' + IntToStr(Max) + ' bytes');
    part := Read;
    if part = '' then
      break;
    if Length(part) > Max - n then
      raise EHttpStreamError.Create('httpstream: a body over ' + IntToStr(Max) + ' bytes');
    { (grown by doubling) }
    if n + Length(part) > Length(Result) then
    begin
      size := n + Length(part);
      if size <= MaxInt div 2 then
        size := size * 2;
      SetLength(Result, size);
    end;
    unsafe
      Move(part[1], Result[n + 1], Length(part));
    end;
    n := n + Length(part);
  end;
  SetLength(Result, n);
end;
{$ENDIF}
end.
