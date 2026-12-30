(* nethttp2: the connection engine, without a network. Two engines joined in
   memory: a request with trailers both ways, a body larger than every window,
   an answer that starts before the request ends, half-closed streams, a
   cancelled stream, refused streams, GOAWAY. Then one engine against frames
   written by hand: which of them end the connection, which one stream, and
   with what error code; the limits against floods; and random frames, which
   an engine takes or refuses but survives.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nethttp2-engine.expected
   With the contracts checked: what the flow control's functions require of
   the engine (WindowSpend: no more than the window has) is not proved.
   RUN: %p3 --mode=objfpc --fcontracts %s -o %t.contracts
   RUN: %t.contracts | diff - %S/nethttp2-engine.expected
*)
{$H+}
program nethttp2_engine;
uses sysutils, nethttp2;

function H(const Name, Value: string): THttp2Header;
begin
  Result := Http2Header(Name, Value);
end;

function Request(const Method, Path: string): THttp2Headers;
begin
  Result := [H(':method', Method), H(':scheme', 'http'), H(':authority', 'x'), H(':path', Path)];
end;

function Fill(N: Integer; C: AnsiChar): string;
begin
  SetLength(Result, N);
  if N > 0 then
    FillChar(Result[1], N, C);
end;

procedure Print(const Who: string; const E: THttp2Event);
var
  i: Integer;
  s: string;
begin
  s := Who + ' ';
  case E.Kind of
    heHeaders:
      begin
        s := s + 'headers';
        if E.Trailers then
          s := s + ' (trailers)';
      end;
    heData: s := s + 'data ' + IntToStr(Length(E.Data));
    heReset: s := s + 'reset ' + Http2ErrorName(E.ErrorCode) + (if E.ByPeer then ' by peer' else ' by us');
    heWindow: s := s + 'window';
    heGoAway: s := s + 'goaway ' + Http2ErrorName(E.ErrorCode) + ' "' + E.Data + '" last';
    hePong: s := s + 'pong ' + E.Data;
    heFailed: s := s + 'FAILED ' + Http2ErrorName(E.ErrorCode) + ': ' + E.Data;
  end;
  if E.StreamId <> 0 then
    s := s + ' ' + IntToStr(E.StreamId);
  if E.EndStream then
    s := s + ' end';
  for i := 0 to High(E.Headers) do
    s := s + ' | ' + E.Headers[i].Name + '=' + E.Headers[i].Value;
  Writeln(s);
end;

{ ---- two engines ---- }

var
  Cli, Srv: THttp2Engine;

procedure Join(const CS, SS: THttp2Settings);
begin
  Cli := THttp2Engine.Create(false, CS);
  Srv := THttp2Engine.Create(true, SS);
end;

procedure Part;
begin
  Cli.Free;
  Srv.Free;
end;

{ carries bytes both ways until there are none, in pieces of Piece }
procedure Carry(Piece: Integer = MaxInt);

  procedure Move1(A, B: THttp2Engine);
  var
    s: string;
    p: Integer;
  begin
    s := A.TakeOutput;
    if Piece >= Length(s) then
      B.Receive(s)
    else
    begin
      p := 1;
      while p <= Length(s) do
      begin
        B.Receive(Copy(s, p, Piece));
        p := p + Piece;
      end;
    end;
  end;

begin
  while (Cli.OutputSize > 0) or (Srv.OutputSize > 0) do
  begin
    Move1(Cli, Srv);
    Move1(Srv, Cli);
  end;
end;

procedure Drain(E: THttp2Engine; const Who: string; Windows: Boolean = false);
var
  ev: THttp2Event;
begin
  while E.NextEvent(ev) do
  begin
    if ev.Kind = heData then
      E.Consumed(ev.StreamId, Length(ev.Data));
    if (ev.Kind <> heWindow) or Windows then
      Print(Who, ev);
  end;
end;

procedure Both(Piece: Integer = MaxInt);
begin
  Carry(Piece);
  Drain(Srv, '  server');
  Drain(Cli, '  client');
end;

procedure Exchange(Piece: Integer);
var
  id: Integer;
begin
  Writeln('exchange in pieces of ', (if Piece = MaxInt then 'any size' else IntToStr(Piece)));
  Join(Http2DefaultSettings, Http2DefaultSettings);
  id := Cli.Open(Request('POST', '/echo'), false);
  Both(Piece);
  { the answer starts before the request ends }
  Srv.SendHeaders(id, [H(':status', '100')], false);
  Srv.SendHeaders(id, [H(':status', '200'), H('content-type', 'text/plain')], false);
  Srv.SendData(id, 'first', 1, false);
  Both(Piece);
  Cli.SendData(id, 'xxhello', 3, false);
  Both(Piece);
  { the client is done; the server goes on }
  Cli.SendHeaders(id, [H('x-sum', '5')], true);
  Both(Piece);
  Writeln('  half closed: ', Cli.IsOpen(id), ' ', Srv.IsOpen(id));
  Srv.SendData(id, 'second', 1, false);
  Srv.SendHeaders(id, [H('grpc-status', '0')], true);
  Both(Piece);
  Writeln('  over: ', not Cli.IsOpen(id), ' ', not Srv.IsOpen(id), ' active ', Cli.Active, ' ', Srv.Active);
  { headers alone, both ways }
  id := Cli.Open(Request('GET', '/x'), true);
  Both(Piece);
  Srv.SendHeaders(id, [H(':status', '204')], true);
  Both(Piece);
  Writeln('  active ', Cli.Active, ' ', Srv.Active);
  { the server is done first }
  id := Cli.Open(Request('POST', '/early'), false);
  Both(Piece);
  Srv.SendHeaders(id, [H(':status', '200')], true);
  Both(Piece);
  Writeln('  sent after the answer''s end: ', Cli.SendData(id, 'rest', 1, true));
  Both(Piece);
  Writeln('  active ', Cli.Active, ' ', Srv.Active);
  Cli.Ping('12345678');
  Both(Piece);
  Part;
end;

{ 3 MB up and down at once, the receivers slower than the senders }
procedure Big;
const
  Size = 3000000;
var
  id, cSent, sSent, cGot, sGot, n, rounds, most: Integer;
  data: string;
  ev: THttp2Event;
  cWait, sWait: Integer;
begin
  Join(Http2DefaultSettings, Http2DefaultSettings);
  data := Fill(Size, 'd');
  id := Cli.Open(Request('POST', '/big'), false);
  Carry;
  Srv.SendHeaders(id, [H(':status', '200')], false);
  cSent := 0;
  sSent := 0;
  cGot := 0;
  sGot := 0;
  cWait := 0;
  sWait := 0;
  rounds := 0;
  most := 0;
  repeat
    rounds := rounds + 1;
    if cSent < Size then
    begin
      n := Cli.SendData(id, data, cSent + 1, true);
      if n > 0 then cSent := cSent + n;
    end;
    if sSent < Size then
    begin
      n := Srv.SendData(id, data, sSent + 1, true);
      if n > 0 then sSent := sSent + n;
    end;
    Carry;
    while Srv.NextEvent(ev) do
      if ev.Kind = heData then
      begin
        sGot := sGot + Length(ev.Data);
        sWait := sWait + Length(ev.Data);
      end;
    while Cli.NextEvent(ev) do
      if ev.Kind = heData then
      begin
        cGot := cGot + Length(ev.Data);
        cWait := cWait + Length(ev.Data);
      end;
    if sWait > most then most := sWait;
    if cWait > most then most := cWait;
    { each uses 50000 bytes a round }
    begin
      n := sWait;
      if n > 50000 then n := 50000;
      Srv.Consumed(id, n);
      sWait := sWait - n;
      n := cWait;
      if n > 50000 then n := 50000;
      Cli.Consumed(id, n);
      cWait := cWait - n;
    end;
  until ((cGot = Size) and (sGot = Size)) or (rounds > 5000);
  Writeln('big: ', cGot, ' down, ', sGot, ' up; never more than a window waiting: ',
          most <= 256 * 1024, '; over ', Cli.Active + Srv.Active = 0,
          '; failed ', Cli.Failed or Srv.Failed);
  Part;
end;

procedure Streams;
var
  s: THttp2Settings;
  ids: array[0..5] of Integer;
  i, k: Integer;
begin
  Writeln('streams');
  s := Http2DefaultSettings;
  s.MaxConcurrentStreams := 3;
  Join(Http2DefaultSettings, s);
  { before the client knows the limit: one too many is refused }
  for i := 0 to 3 do
    ids[i] := Cli.Open(Request('GET', '/' + IntToStr(i)), true);
  Both;
  Writeln('  a fourth now: ', Cli.Open(Request('GET', '/4'), true), ', can open ', Cli.CanOpen);
  Srv.SendHeaders(ids[0], [H(':status', '200')], true);
  Both;
  k := Cli.Open(Request('GET', '/again'), true);
  Writeln('  after one ended: ', k > 0);
  Both;
  { each side cancels one }
  Cli.Reset(ids[1], H2Cancel);
  Srv.Reset(ids[2], H2InternalError);
  Both;
  Writeln('  sending on a cancelled stream: ', Srv.SendData(ids[1], 'x', 1, true), ' ',
          Srv.SendHeaders(ids[1], [H(':status', '200')], true));
  { the server leaves: what it has goes on }
  Srv.GoAway(H2NoError, 'bye');
  Both;
  Writeln('  can open ', Cli.CanOpen);
  Srv.SendHeaders(k, [H(':status', '200')], true);
  Both;
  Writeln('  active ', Cli.Active, ' ', Srv.Active);
  Part;
end;

procedure CrossedGoAway;
var
  a, b, c: Integer;
begin
  Writeln('a request that crosses GOAWAY');
  Join(Http2DefaultSettings, Http2DefaultSettings);
  a := Cli.Open(Request('GET', '/served'), true);
  Carry;
  Srv.GoAway(H2NoError);
  b := Cli.Open(Request('POST', '/late'), false);
  Cli.SendData(b, 'body', 1, true);
  { one that is also given up before GOAWAY arrives }
  c := Cli.Open(Request('POST', '/given-up'), false);
  Cli.SendData(c, 'body', 1, false);
  Cli.Reset(c, H2Cancel);
  Both;
  Srv.SendHeaders(a, [H(':status', '200')], true);
  Both;
  Writeln('  failed ', Srv.Failed, ' ', Cli.Failed, ' active ', Cli.Active, ' ', Srv.Active);
  Part;
end;

{ a body whose bytes nobody can keep: the stream is cancelled, the
  connection's window must come back }
procedure CancelledBodies;
var
  round, id: Integer;
  ev: THttp2Event;
  s: THttp2Settings;
  data: string;
begin
  s := Http2DefaultSettings;
  s.MaxResets := 1000000;
  s.StreamWindow := 65535;
  s.ConnectionWindow := 65535;
  Join(s, s);
  data := Fill(60000, 'z');
  for round := 1 to 200 do
  begin
    id := Cli.Open(Request('POST', '/'), false);
    Cli.SendData(id, data, 1, false);
    Srv.Receive(Cli.TakeOutput);
    while Srv.NextEvent(ev) do
      if ev.Kind = heData then
      begin
        if round mod 2 = 0 then
          Srv.Reset(id, H2Cancel);       { before the bytes are used }
        Srv.Consumed(id, Length(ev.Data));
      end;
    Cli.Reset(id, H2Cancel);
    Carry;
    while Cli.NextEvent(ev) do ;
    while Srv.NextEvent(ev) do ;
  end;
  id := Cli.Open(Request('POST', '/'), false);
  Writeln('cancelled bodies: room after 200: ', Cli.Room(id) > 30000, ', failed ',
          Cli.Failed or Srv.Failed);
  Part;
end;

{ three streams share the connection's window: together they send no more
  than it, however much room each has; the rest when it came back }
procedure SharedWindow;
var
  ss: THttp2Settings;
  data: string;
  id: array[0..2] of Integer;
  sent: array[0..2] of Integer;
  i, turns, n: Integer;
begin
  ss := Http2DefaultSettings;
  ss.StreamWindow := 200000;
  ss.ConnectionWindow := 100000;
  Join(Http2DefaultSettings, ss);
  Both;                              { (the SETTINGS came) }
  data := Fill(60000, 'w');
  Write('one window for three streams:');
  for i := 0 to 2 do
  begin
    id[i] := Cli.Open(Request('POST', '/w'), false);
    sent[i] := Cli.SendData(id[i], data, 1, true);
    Write(' ', sent[i]);
  end;
  turns := 0;
  while (sent[0] + sent[1] + sent[2] < 180000) and (turns < 10) do
  begin
    Carry;
    for i := 0 to 2 do
      if sent[i] < 60000 then
      begin
        n := Cli.SendData(id[i], data, sent[i] + 1, true);
        sent[i] := sent[i] + n;
      end;
    turns := turns + 1;
  end;
  Carry;
  Writeln('; then the rest: ', sent[0] + sent[1] + sent[2], '; failed ', Cli.Failed or Srv.Failed);
  Part;
end;

procedure LargeHeaders;
var
  id: Integer;
  a: THttp2Headers;
  ev: THttp2Event;
begin
  Writeln('large headers');
  Join(Http2DefaultSettings, Http2DefaultSettings);
  { more than one frame: CONTINUATION }
  a := Request('GET', '/');
  SetLength(a, 5);
  a[4] := H('x-big', Fill(40000, '~'));
  id := Cli.Open(a, true);
  Carry(1000);
  while Srv.NextEvent(ev) do
    if ev.Kind = heHeaders then
      Writeln('  got ', Http2Value(ev.Headers, 'x-big') = a[4].Value, ' end ', ev.EndStream);
  Srv.SendHeaders(id, [H(':status', '200'), a[4]], false);
  Srv.SendHeaders(id, [a[4]], true);
  Carry;
  while Cli.NextEvent(ev) do
    if ev.Kind = heHeaders then
      Writeln('  got ', Http2Value(ev.Headers, 'x-big') = a[4].Value, ' trailers ', ev.Trailers);
  { more than the server takes: 431, the program does not see it }
  a[4].Value := Fill(66000, 'a');
  Cli.Open(a, true);
  Both;
  Cli.Open(a, false);
  Both;
  Writeln('  the next: ', Cli.Open(Request('GET', '/next'), true) > 0);
  Both;
  Part;
end;

procedure Misuse;
var
  id: Integer;

  procedure Try1(const What: string; const A: array of THttp2Header; EndStream: Boolean);
  begin
    try
      Srv.SendHeaders(id, A, EndStream);
      Writeln('  ', What, ': taken');
    except
      on E: EHttp2Error do Writeln('  ', What, ': ', E.Message);
    end;
  end;

begin
  Writeln('misuse');
  Join(Http2DefaultSettings, Http2DefaultSettings);
  try
    Cli.Open([H(':method', 'GET')], true);
  except
    on E: EHttp2Error do Writeln('  ', E.Message);
  end;
  id := Cli.Open(Request('GET', '/'), true);
  Carry;
  Drain(Srv, '  server');
  try
    Srv.SendData(id, 'x', 1, true);
  except
    on E: EHttp2Error do Writeln('  ', E.Message);
  end;
  Try1('no status', [H('a', 'b')], true);
  Try1('a line break', [H(':status', '200'), H('a', 'b'#13#10'c: d')], true);
  Try1('upper case', [H(':status', '200'), H('Content-Type', 'x')], true);
  Try1('connection', [H(':status', '200'), H('connection', 'close')], true);
  Try1('interim, end', [H(':status', '103')], true);
  Try1('good', [H(':status', '200')], false);
  Try1('second headers', [H('a', 'b')], false);
  Try1('status in trailers', [H(':status', '200')], true);
  Part;
end;

{ a program that says it used more than came: the peer still gets no more
  room than the window has }
procedure UsedTooMuch;
var
  ss: THttp2Settings;
  id: Integer;
begin
  ss := Http2DefaultSettings;
  ss.StreamWindow := 100000;
  ss.ConnectionWindow := 1000000;
  Join(Http2DefaultSettings, ss);
  Both;
  id := Cli.Open(Request('POST', '/w'), false);
  Cli.SendData(id, Fill(60000, 'w'), 1, false);
  Carry;
  Srv.Consumed(id, 90000);
  Srv.Consumed(id, 90000);
  Carry;
  Writeln('used more than came: room ', Cli.Room(id), ' of 100000; failed ',
    Cli.Failed or Srv.Failed);
  Part;
end;

{ ---- one engine against frames written by hand ---- }

function U32(V: Int64): string;
begin
  Result := Chr((V shr 24) and 255) + Chr((V shr 16) and 255) + Chr((V shr 8) and 255) + Chr(V and 255);
end;

function Fr(Kind, Flags, Id: Integer; const P: string): string;
begin
  Result := Copy(U32(Length(P)), 2, 3) + Chr(Kind) + Chr(Flags) + U32(Id) + P;
end;

const
  Data = 0; Hdrs = 1; Prio = 2; Rst = 3; Sett = 4; Push = 5; Ping = 6; Away = 7; Win = 8; Cont = 9;
  Fin = 1; Ack = 1; Whole = 4; Padded = 8; WithPrio = 32;
  { :method GET, :scheme http, :path / }
  Get = #$82#$86#$84;
  Post = #$83#$86#$84;

function Lit(const Name, Value: string): string;
begin
  Result := #0 + Chr(Length(Name)) + Name + Chr(Length(Value)) + Value;
end;

{ what a server makes of these frames, after a client's preface }
procedure Server(const What, Frames: string);
var
  e, peer: THttp2Engine;
  ev: THttp2Event;
  s: string;
begin
  e := THttp2Engine.Create(true, Http2DefaultSettings);
  { (the client engine only reads what the server says) }
  peer := THttp2Engine.Create(false, Http2DefaultSettings);
  peer.TakeOutput;
  e.Receive(Http2Preface + Fr(Sett, 0, 0, ''));
  e.TakeOutput;
  while e.NextEvent(ev) do ;
  e.Receive(Frames);
  Writeln(What, ':');
  while e.NextEvent(ev) do
    if ev.Kind <> heWindow then
      Print('   ', ev);
  { the frames it answers with }
  s := e.TakeOutput;
  while s <> '' do
  begin
    case Ord(s[4]) of
      Rst: Writeln('    -> RST_STREAM ', Ord(s[9]), ' ', Http2ErrorName(Ord(s[13])));
      Away: Writeln('    -> GOAWAY ', Http2ErrorName(Ord(s[17])), ' last ', Ord(s[13]));
      Ping: Writeln('    -> PING ', (if Ord(s[5]) = 1 then 'answer ' else ''), Copy(s, 10, 8));
      Sett: Writeln('    -> SETTINGS', (if Ord(s[5]) = 1 then ' answer' else ''));
      Win: Writeln('    -> WINDOW_UPDATE ', Ord(s[9]));
      Hdrs: Writeln('    -> HEADERS ', Ord(s[9]));
    end;
    Delete(s, 1, 9 + Ord(s[1]) * 65536 + Ord(s[2]) * 256 + Ord(s[3]));
  end;
  e.Free;
  peer.Free;
end;

procedure Scripts;
var
  e: THttp2Engine;
  open, done: string;
begin
  Writeln('--- scripts');
  { the connection's start }
  e := THttp2Engine.Create(true, Http2DefaultSettings);
  e.Receive('GET / HTTP/1.1'#13#10);
  Writeln('HTTP/1.1: ', e.ErrorText);
  e.Free;
  e := THttp2Engine.Create(true, Http2DefaultSettings);
  e.Receive(Http2Preface + Fr(Ping, 0, 0, '12345678'));
  Writeln('no SETTINGS: ', e.ErrorText);
  e.Free;
  e := THttp2Engine.Create(true, Http2DefaultSettings);
  e.Receive(Http2Preface + Fr(Sett, Ack, 0, ''));
  Writeln('only an answer: ', e.ErrorText);
  e.Free;

  open := Fr(Hdrs, Whole, 1, Post);
  done := Fr(Hdrs, Whole + Fin, 1, Get);
  { frames }
  Server('PING', Fr(Ping, 0, 0, 'abcdefgh'));
  Server('PING on a stream', Fr(Ping, 0, 1, 'abcdefgh'));
  Server('PING of 7', Fr(Ping, 0, 0, 'abcdefg'));
  Server('an unknown frame', Fr(77, 255, 3, 'whatever') + Fr(Ping, 0, 0, 'abcdefgh'));
  Server('a frame too long', #0#$40#1#0#0#0#0#0#1);
  Server('SETTINGS of 5', Fr(Sett, 0, 0, '12345'));
  Server('SETTINGS on a stream', Fr(Sett, 0, 1, ''));
  Server('SETTINGS answer with bytes', Fr(Sett, Ack, 0, #0#1#0#0#0#0));
  Server('ENABLE_PUSH 2', Fr(Sett, 0, 0, #0#2#0#0#0#2));
  Server('window of 2^31', Fr(Sett, 0, 0, #0#4#$80#0#0#0));
  Server('frame size 16383', Fr(Sett, 0, 0, #0#5#0#0#$3F#$FF));
  Server('an unknown setting', Fr(Sett, 0, 0, #$12#$34#0#0#0#1));
  Server('PUSH_PROMISE', open + Fr(Push, Whole, 1, #0#0#0#2 + Get));
  Server('GOAWAY of 7', Fr(Away, 0, 0, '1234567'));
  Server('GOAWAY', Fr(Away, 0, 0, #0#0#0#0#0#0#0#0'done'));
  { streams }
  Server('a request', done);
  Server('padding and priority', Fr(Hdrs, Whole + Fin + Padded + WithPrio, 1, #3#0#0#0#0#9 + Get + #0#0#0));
  Server('padding over the frame', Fr(Hdrs, Whole + Fin + Padded, 1, #9 + Get));
  Server('stream 0', Fr(Hdrs, Whole, 0, Get));
  Server('an even stream', Fr(Hdrs, Whole, 2, Get));
  Server('a number that goes back', Fr(Hdrs, Whole + Fin, 5, Get) + Fr(Hdrs, Whole + Fin, 3, Get));
  Server('DATA on an idle stream', Fr(Data, 0, 1, 'x'));
  Server('RST_STREAM on an idle stream', Fr(Rst, 0, 1, U32(0)));
  Server('WINDOW_UPDATE on an idle stream', Fr(Win, 0, 1, U32(9)));
  Server('PRIORITY on an idle stream', Fr(Prio, 0, 1, #0#0#0#0#0));
  Server('PRIORITY of 4', open + Fr(Prio, 0, 1, #0#0#0#0));
  Server('a stream that depends on itself', open + Fr(Prio, 0, 1, #0#0#0#1#0));
  Server('DATA after the end', done + Fr(Data, 0, 1, 'x'));
  Server('HEADERS after the end', done + Fr(Hdrs, Whole + Fin, 1, Get));
  Server('WINDOW_UPDATE after the end', done + Fr(Win, 0, 1, U32(9)));
  Server('DATA after RST_STREAM', open + Fr(Rst, 0, 1, U32(8)) + Fr(Data, 0, 1, 'x'));
  Server('HEADERS after RST_STREAM', open + Fr(Rst, 0, 1, U32(8)) + Fr(Hdrs, Whole, 1, Post));
  Server('RST_STREAM of 3', open + Fr(Rst, 0, 1, '123'));
  Server('DATA padding over the frame', open + Fr(Data, Padded, 1, #5'1234'));
  Server('DATA with padding', open + Fr(Data, Padded + Fin, 1, #3'abc'#0#0#0));
  { windows }
  Server('WINDOW_UPDATE of 0', Fr(Win, 0, 0, U32(0)));
  Server('WINDOW_UPDATE of 0 on a stream', open + Fr(Win, 0, 1, U32(0)));
  Server('a window over 2^31-1', Fr(Win, 0, 0, U32($7FFFFFFF)));
  Server('a stream''s window over 2^31-1', open + Fr(Win, 0, 1, U32($7FFFFFFF)));
  Server('WINDOW_UPDATE of 3', Fr(Win, 0, 0, '123'));
  { header blocks }
  Server('CONTINUATION', Fr(Hdrs, Fin, 1, #$82) + Fr(Cont, 0, 1, #$86) + Fr(Cont, Whole, 1, #$84));
  Server('CONTINUATION of another stream', Fr(Hdrs, Fin, 1, #$82) + Fr(Cont, Whole, 3, #$86#$84));
  Server('a frame inside a block', Fr(Hdrs, Fin, 1, #$82) + Fr(Ping, 0, 0, 'abcdefgh'));
  Server('CONTINUATION alone', open + Fr(Cont, Whole, 1, #$84));
  Server('a block that is not HPACK', Fr(Hdrs, Whole + Fin, 1, #$80));
  { messages }
  Server('no :path', Fr(Hdrs, Whole + Fin, 1, #$82#$86));
  Server('two :method', Fr(Hdrs, Whole + Fin, 1, Get + #$82));
  Server(':status in a request', Fr(Hdrs, Whole + Fin, 1, Get + #$88));
  Server('an unknown pseudo-header', Fr(Hdrs, Whole + Fin, 1, Get + Lit(':x', 'y')));
  Server('a pseudo-header last', Fr(Hdrs, Whole + Fin, 1, #$82#$86 + Lit('a', 'b') + #$84));
  Server('an empty :path', Fr(Hdrs, Whole + Fin, 1, #$82#$86 + Lit(':path', '')));
  Server('an upper case name', Fr(Hdrs, Whole + Fin, 1, Get + Lit('Abc', 'x')));
  Server('a line break in a value', Fr(Hdrs, Whole + Fin, 1, Get + Lit('a', 'x'#13#10'y')));
  Server('connection', Fr(Hdrs, Whole + Fin, 1, Get + Lit('connection', 'close')));
  Server('te: gzip', Fr(Hdrs, Whole + Fin, 1, Get + Lit('te', 'gzip')));
  Server('te: trailers', Fr(Hdrs, Whole + Fin, 1, Get + Lit('te', 'trailers')));
  Server('CONNECT', Fr(Hdrs, Whole, 1, Lit(':method', 'CONNECT') + Lit(':authority', 'a:1')));
  Server('CONNECT with a path', Fr(Hdrs, Whole, 1, Lit(':method', 'CONNECT') + Lit(':authority', 'a:1') + #$84));
  Server('content-length short', Fr(Hdrs, Whole, 1, Post + Lit('content-length', '5')) + Fr(Data, Fin, 1, 'abcd'));
  Server('content-length long', Fr(Hdrs, Whole, 1, Post + Lit('content-length', '3')) + Fr(Data, 0, 1, 'abcd'));
  Server('content-length right', Fr(Hdrs, Whole, 1, Post + Lit('content-length', '4')) + Fr(Data, Fin, 1, 'abcd'));
  Server('content-length, no body', Fr(Hdrs, Whole + Fin, 1, Post + Lit('content-length', '4')));
  Server('content-length +4', Fr(Hdrs, Whole, 1, Post + Lit('content-length', '+4')));
  Server('trailers', open + Fr(Hdrs, Whole + Fin, 1, Lit('a', 'b')));
  Server('trailers that do not end', open + Fr(Hdrs, Whole, 1, Lit('a', 'b')));
  Server('a pseudo-header in trailers', open + Fr(Hdrs, Whole + Fin, 1, #$82));
end;

{ ---- a client against a server's frames ---- }

procedure Client(const What, Frames: string; const Method: string = 'GET');
var
  e: THttp2Engine;
  ev: THttp2Event;
begin
  e := THttp2Engine.Create(false, Http2DefaultSettings);
  e.Open(Request(Method, '/'), true);
  e.Receive(Fr(Sett, 0, 0, ''));
  while e.NextEvent(ev) do ;
  e.Receive(Frames);
  Writeln(What, ':');
  while e.NextEvent(ev) do
    if ev.Kind <> heWindow then
      Print('   ', ev);
  e.Free;
end;

procedure ClientScripts;
begin
  Writeln('--- a client');
  Client('an answer', Fr(Hdrs, Whole, 1, #$88) + Fr(Data, Fin, 1, 'body'));
  Client('interim, then the answer', Fr(Hdrs, Whole, 1, Lit(':status', '103')) + Fr(Hdrs, Whole + Fin, 1, #$88));
  Client('interim and no more', Fr(Hdrs, Whole + Fin, 1, Lit(':status', '103')));
  Client('no :status', Fr(Hdrs, Whole + Fin, 1, Lit('a', 'b')));
  Client('DATA first', Fr(Data, 0, 1, 'x'));
  Client('HEAD with a length', Fr(Hdrs, Whole + Fin, 1, #$88 + Lit('content-length', '1000')), 'HEAD');
  Client('HEAD with a body', Fr(Hdrs, Whole, 1, #$88) + Fr(Data, Fin, 1, 'x'), 'HEAD');
  Client('204 with a body', Fr(Hdrs, Whole, 1, #$89) + Fr(Data, Fin, 1, 'x'));
  Client('an answer nobody asked for', Fr(Hdrs, Whole + Fin, 3, #$88));
  Client('a pushed stream', Fr(Push, Whole, 1, #0#0#0#2 + Get));
  Client('GOAWAY before us', Fr(Away, 0, 0, U32(0) + U32(0)));
  Client('GOAWAY after us', Fr(Away, 0, 0, U32(1) + U32(11) + 'calm') + Fr(Hdrs, Whole + Fin, 1, #$88));
  Client('ENABLE_PUSH 1', Fr(Sett, 0, 0, #0#2#0#0#0#1));
end;

{ ---- floods ---- }

{ how many times Frames can be sent before the engine ends the connection;
  Reads: the other end takes the answers }
procedure Flood(const What: string; Times: Integer; Reads: Boolean; Kind: Integer);
var
  e: THttp2Engine;
  ev: THttp2Event;
  i, id: Integer;
  s: string;
begin
  e := THttp2Engine.Create(true, Http2DefaultSettings);
  e.Receive(Http2Preface + Fr(Sett, 0, 0, ''));
  e.TakeOutput;
  if Kind = 4 then
    e.Receive(Fr(Hdrs, 0, 1, Get));
  if Kind = 5 then
    e.Receive(Fr(Hdrs, Whole, 1, Post));
  i := 0;
  while (i < Times) and not e.Failed do
  begin
    i := i + 1;
    id := i * 2 - 1;
    case Kind of
      1: s := Fr(Ping, 0, 0, '12345678');
      2: s := Fr(Sett, 0, 0, '');
      3: s := Fr(Hdrs, Whole + Fin, id, Get) + Fr(Rst, 0, id, U32(8));
      4: s := Fr(Cont, 0, 1, '');
      5: s := Fr(Data, 0, 1, '');
      6: s := Fr(Hdrs, Whole + Fin, id, #$82);      { not valid }
      7: s := Fr(Hdrs, Whole + Fin, id, Get);       { more than allowed at once }
    end;
    e.Receive(s);
    if Kind = 8 then
    begin
      { a client that behaves: cancels one in three }
      e.Receive(Fr(Hdrs, Whole + Fin, id, Get));
      if i mod 3 = 0 then
        e.Receive(Fr(Rst, 0, id, U32(8)))
      else
        e.SendHeaders(id, [H(':status', '200')], true);
    end;
    while e.NextEvent(ev) do ;
    if Reads then
      e.TakeOutput;
  end;
  Writeln('flood of ', What, ': ', (if e.Failed then 'over after ' + IntToStr(i) + ', ' +
    Http2ErrorName(e.ErrorCode) + ' ' + e.ErrorText else 'goes on'));
  e.Free;
end;

{ ---- random frames ---- }

var
  Seed: Cardinal = 4711;

function Rnd(N: Integer): Integer;
begin
  Seed := Cardinal((QWord(Seed) * 1103515245 + 12345) and $7FFFFFFF);
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

procedure RandomFrames;
var
  round, i, k, failures, seen: Integer;
  e: THttp2Engine;
  ev: THttp2Event;
  s, p: string;
  isServer: Boolean;
begin
  failures := 0;
  seen := 0;
  for round := 1 to 3000 do
  begin
    isServer := round mod 3 <> 0;
    e := THttp2Engine.Create(isServer, Http2DefaultSettings);
    if isServer then
      e.Receive(Http2Preface + Fr(Sett, 0, 0, ''))
    else
    begin
      e.Open(Request('GET', '/'), false);
      e.Receive(Fr(Sett, 0, 0, ''));
    end;
    for i := 1 to 30 do
    begin
      case Rnd(4) of
        0: p := (if isServer then Post else #$88);
        1: p := U32(Rnd(100000));
        2: p := Get + Lit('a', 'b');
      else
        SetLength(p, Rnd(20));
        for k := 1 to Length(p) do
          p[k] := Chr(Rnd(256));
      end;
      s := Fr(Rnd(11), Rnd(4) * Fin + Rnd(2) * Whole + Rnd(8) div 7 * Padded, Rnd(5) * 2 + Rnd(20) div 19 + 1, p);
      if Rnd(30) = 0 then
        s[1 + Rnd(Length(s))] := Chr(Rnd(256));
      if Rnd(60) = 0 then
        SetLength(s, Rnd(Length(s)));
      e.Receive(s);
      while e.NextEvent(ev) do
      begin
        seen := seen + 1;
        if ev.Kind = heData then
          e.Consumed(ev.StreamId, Length(ev.Data));
        if isServer and (ev.Kind = heHeaders) and (Rnd(2) = 0) then
          if e.SendHeaders(ev.StreamId, [H(':status', '200')], false) then
            e.SendData(ev.StreamId, 'answer', 1, Rnd(2) = 0);
      end;
    end;
    if e.Failed then
      failures := failures + 1;
    if (e.Active < 0) or (e.Active > 6) then
      Writeln('random frames: ', e.Active, ' streams');
    e.Free;
  end;
  Writeln('random frames: some connections ended: ', failures > 0, ', some went on: ',
          failures < 3000, ', events: ', seen > 0);
end;

begin
  Exchange(MaxInt);
  Exchange(1);
  Big;
  Streams;
  CrossedGoAway;
  CancelledBodies;
  SharedWindow;
  UsedTooMuch;
  LargeHeaders;
  Misuse;
  Scripts;
  ClientScripts;
  Flood('PING, answers not read', 100000, false, 1);
  Flood('PING, answers read', 100000, true, 1);
  Flood('SETTINGS', 100000, false, 2);
  Flood('streams reset at once', 100000, true, 3);
  Flood('empty CONTINUATION', 100000, true, 4);
  Flood('empty DATA', 100000, true, 5);
  Flood('requests that are not valid', 100000, true, 6);
  Flood('requests over the limit', 100000, true, 7);
  Flood('requests, some cancelled', 20000, true, 8);
  RandomFrames;
end.
