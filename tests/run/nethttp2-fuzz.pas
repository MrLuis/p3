(* nethttp2's HPACK and its engine against random input, from a fixed seed (an
   argument: another; a second one: how many rounds). Header lists survive
   encoding and decoding with changing table sizes; bytes that are not HPACK
   are refused or decoded, and nothing else; two engines that talk through
   random pieces of random size get exactly what the other sent, within the
   windows; and an engine that is sent a changed conversation, or noise after
   a valid start, never raises, never says more about a stream after its end,
   and says nothing more once it failed.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nethttp2-fuzz.expected
*)
{$H+}
program nethttp2_fuzz;
uses sysutils, nethttp2;

var
  Seed: QWord = 20261230;

function Rnd(N: Integer): Integer;
begin
  { xorshift }
  Seed := Seed xor (Seed shl 13);
  Seed := Seed xor (Seed shr 7);
  Seed := Seed xor (Seed shl 17);
  Result := Integer((Seed shr 11) mod QWord(N));
end;

function RndText(Max: Integer; Any: Boolean): string;
var
  i: Integer;
begin
  SetLength(Result, Rnd(Max + 1));
  for i := 1 to Length(Result) do
    if Any then
      Result[i] := Chr(Rnd(256))
    else
      Result[i] := Chr(Ord('a') + Rnd(26));
end;

function RndHeaders(Any: Boolean): THttp2Headers;
const
  Names: array[0..5] of string = ('accept', 'cookie', 'content-type', 'x-long', 'authorization', 'etag');
var
  i, n: Integer;
  name: string;
begin
  n := Rnd(12);
  SetLength(Result, n);
  for i := 0 to n - 1 do
  begin
    if Rnd(2) = 0 then
      name := Names[Rnd(6)]
    else
      name := 'x-' + RndText(4, false);
    case Rnd(4) of
      0: Result[i] := Http2Header(name, RndText(300, Any), Rnd(5) = 0);
      1: Result[i] := Http2Header(name, '');
    else
      Result[i] := Http2Header(name, IntToStr(Rnd(20)));
    end;
  end;
end;

function SameHeaders(const A, B: THttp2Headers): Boolean;
var
  i: Integer;
begin
  Result := Length(A) = Length(B);
  if Result then
    for i := 0 to High(A) do
      if (A[i].Name <> B[i].Name) or (A[i].Value <> B[i].Value) then
        exit(false);
end;

{ a few bytes changed, taken out, put in or doubled }
function Mutate(const S: string): string;
var
  i, p, n: Integer;
begin
  Result := S;
  for i := 0 to Rnd(4) do
  begin
    if Result = '' then
      exit;
    p := Rnd(Length(Result)) + 1;
    n := Rnd(12) + 1;
    case Rnd(5) of
      0: Result[p] := Chr(Rnd(256));
      1: Result[p] := Chr(Ord(Result[p]) xor (1 shl Rnd(8)));
      2: Delete(Result, p, n);
      3: Insert(RndText(n, true), Result, p);
      4: Insert(Copy(Result, p, n * 8), Result, Rnd(Length(Result)) + 1);
    end;
  end;
end;

procedure Hpack(Rounds: Integer);
var
  enc: THpackEncoder;
  dec: THpackDecoder;
  h, back: THttp2Headers;
  i, j, wrong, refused, taken: Integer;
  block: string;
begin
  wrong := 0;
  refused := 0;
  taken := 0;
  for i := 1 to Rounds do
  begin
    enc := THpackEncoder.Create;
    dec := THpackDecoder.Create;
    dec.MaxListSize := 1000000;
    for j := 1 to 20 do
    begin
      if Rnd(6) = 0 then
        { (the receiver's SETTINGS, of a table no larger than it keeps) }
        enc.SetPeerTableSize(Rnd(4097));
      h := RndHeaders(true);
      if (dec.Decode(enc.Encode(h), back) <> hrOk) or not SameHeaders(h, back) then
        wrong := wrong + 1;
    end;
    { and now with errors: the first ends it }
    for j := 1 to 20 do
    begin
      if Rnd(4) = 0 then
        block := RndText(60, true)
      else
        block := Mutate(enc.Encode(RndHeaders(true)));
      if dec.Decode(block, back) = hrBad then
      begin
        refused := refused + 1;
        break;
      end;
      taken := taken + 1;
    end;
    dec.Free;
    enc.Free;
  end;
  Writeln('HPACK: wrong ', wrong, ', refused some ', refused > 0, ', took some ', taken > 0);
end;

{ ---- two engines ---- }

const
  MaxStreams = 401;

type
  { what one end sent on a stream, and what came of it at the other }
  TSide = record
    Sent, Got: Int64;
    Owed: Integer;                  { got, and not said to be used yet }
    SentSum, GotSum: Cardinal;
    Ended, GotEnd, Cut: Boolean;
  end;

  TTalk = class
    Client, Server: THttp2Engine;
    Up, Down: array[0..MaxStreams - 1] of TSide;    { by (id - 1) / 2 }
    Answered: array[0..MaxStreams - 1] of Boolean;
    Known: array[0..MaxStreams - 1] of Boolean;
    Count: Integer;
    ToServer, ToClient: string;
    Record_: string;                { what the client said, all of it }
    Bad: string;
    constructor Create;
    destructor Destroy; override;
    procedure Step;
    procedure Finish;
    procedure Hear(E: THttp2Engine; IsServer: Boolean);
    procedure Send(E: THttp2Engine; I: Integer; var S: TSide);
    procedure Pass(All: Boolean);
    procedure Use(All: Boolean);
    procedure Long;
  end;

function Settings: THttp2Settings;
begin
  Result := Http2DefaultSettings;
  Result.MaxConcurrentStreams := 1 + Rnd(20);
  Result.StreamWindow := 65535 + Rnd(100000);
  { (either of the two is the one that runs out) }
  Result.ConnectionWindow := 65535 + Rnd(2) * 400000 + Rnd(100000);
  Result.MaxFrameSize := 16384 + Rnd(3) * 1000;
  Result.MaxResets := 100000;
  Result.MaxIdleFrames := 100000;
end;

constructor TTalk.Create;
var
  i: Integer;
  none: TSide;
begin
  FillChar(none, SizeOf(none), 0);
  for i := 0 to MaxStreams - 1 do
  begin
    Up[i] := none;
    Down[i] := none;
    Answered[i] := false;
    Known[i] := false;
  end;
  Client := THttp2Engine.Create(false, Settings);
  Server := THttp2Engine.Create(true, Settings);
end;

destructor TTalk.Destroy;
begin
  Client.Free;
  Server.Free;
  inherited Destroy;
end;

procedure AddTo(var Sum: Cardinal; const S: string; From, N: Integer);
var
  i: Integer;
begin
  for i := From to From + N - 1 do
    Sum := (Sum shl 5) xor (Sum shr 27) xor Cardinal(Ord(S[i]));
end;

procedure TTalk.Hear(E: THttp2Engine; IsServer: Boolean);
var
  ev: THttp2Event;
  i: Integer;

  procedure Take(var S: TSide);
  begin
    if S.GotEnd then
      Bad := 'something after the end';
    if S.Got = 0 then
      S.Owed := 0;
    if ev.Kind = heData then
    begin
      S.Got := S.Got + Length(ev.Data);
      AddTo(S.GotSum, ev.Data, 1, Length(ev.Data));
      S.Owed := S.Owed + Length(ev.Data);
    end;
    if ev.EndStream then
      S.GotEnd := true;
  end;

begin
  while E.NextEvent(ev) do
  begin
    i := (ev.StreamId - 1) div 2;
    case ev.Kind of
      heHeaders, heData:
        if IsServer then
        begin
          if (ev.Kind = heHeaders) and not ev.Trailers then
            Known[i] := true;
          Take(Up[i]);
        end
        else
          Take(Down[i]);
      heReset:
        begin
          Up[i].Cut := true;
          Down[i].Cut := true;
        end;
      heFailed: Bad := 'failed: ' + ev.Data;
    end;
  end;
end;

procedure TTalk.Send(E: THttp2Engine; I: Integer; var S: TSide);
var
  data: string;
  n: Integer;
  last: Boolean;
begin
  if S.Ended or S.Cut or not E.IsOpen(I * 2 + 1) then
    exit;
  if Rnd(40) = 0 then
  begin
    if E.SendHeaders(I * 2 + 1, [Http2Header('x-end', RndText(20, false))], true) then
      S.Ended := true;
    exit;
  end;
  data := RndText(40000, true);
  last := Rnd(20) = 0;
  n := E.SendData(I * 2 + 1, data, 1, last);
  if n < 0 then
    exit;
  AddTo(S.SentSum, data, 1, n);
  S.Sent := S.Sent + n;
  if last and (n = Length(data)) then
    S.Ended := true;
end;

{ some of what is on its way arrives, in pieces of any size }
procedure TTalk.Pass(All: Boolean);

  procedure Some(var Way: string; E: THttp2Engine; IsServer: Boolean);
  var
    n: Integer;
  begin
    while Way <> '' do
    begin
      if Rnd(3) = 0 then
        n := Rnd(20) + 1
      else
        n := Rnd(50000) + 1;
      E.Receive(Copy(Way, 1, n));
      Delete(Way, 1, n);
      Hear(E, IsServer);
      if not All and (Rnd(3) = 0) then
        exit;
    end;
  end;

var
  out_: string;
begin
  out_ := Client.TakeOutput;
  ToServer := ToServer + out_;
  Record_ := Record_ + out_;
  ToClient := ToClient + Server.TakeOutput;
  Some(ToServer, Server, true);
  Some(ToClient, Client, false);
end;

{ the programs of both ends use some of what they got (or all of it) }
procedure TTalk.Use(All: Boolean);

  procedure One(E: THttp2Engine; I: Integer; var S: TSide);
  var
    n: Integer;
  begin
    if S.Owed = 0 then
      exit;
    n := S.Owed;
    if not All then
      n := Rnd(n + 1);
    E.Consumed(I * 2 + 1, n);
    S.Owed := S.Owed - n;
  end;

var
  i: Integer;
begin
  for i := 0 to Count - 1 do
    if All or (Rnd(4) = 0) then
    begin
      One(Server, i, Up[i]);
      One(Client, i, Down[i]);
    end;
end;

{ one stream alone, with more than any window both ways: it must not need
  more turns than windows }
procedure TTalk.Long;
const
  Size = 1500000;
var
  id, i, turns, up_, down_: Integer;
  data: string;
begin
  id := Client.Open([Http2Header(':method', 'POST'), Http2Header(':scheme', 'http'),
                     Http2Header(':path', '/long')], false);
  if (id = 0) or (Count = MaxStreams) then
  begin
    Bad := 'no room for a stream after all the others';
    exit;
  end;
  i := Count;
  Count := Count + 1;
  SetLength(data, Size);
  FillChar(data[1], Size, 'l');
  Pass(true);
  Server.SendHeaders(id, [Http2Header(':status', '200')], false);
  Answered[i] := true;
  up_ := 0;
  down_ := 0;
  turns := 0;
  while ((up_ < Size) or (down_ < Size)) and (Bad = '') do
  begin
    if up_ < Size then
      up_ := up_ + Client.SendData(id, data, up_ + 1, true);
    if down_ < Size then
      down_ := down_ + Server.SendData(id, data, down_ + 1, true);
    Pass(true);
    Use(true);
    turns := turns + 1;
    if turns > 200 then
      Bad := 'a long stream that does not go on';
  end;
  Pass(true);
  if (Bad = '') and ((Up[i].Got <> Size) or (Down[i].Got <> Size) or
                     not Up[i].GotEnd or not Down[i].GotEnd) then
    Bad := 'a long stream came out different';
  if (Bad = '') and ((Client.Active <> 0) or (Server.Active <> 0)) then
    Bad := 'the long stream is left';
end;

procedure TTalk.Step;
var
  i, id: Integer;
  ended: Boolean;
  h: THttp2Headers;
begin
  case Rnd(10) of
    0, 1:
      if (Count < MaxStreams - 1) and Client.CanOpen then
      begin
        ended := Rnd(3) = 0;
        h := [Http2Header(':method', 'POST'), Http2Header(':scheme', 'http'),
              Http2Header(':path', '/' + RndText(200, false)),
              Http2Header('x-a', RndText(Rnd(30000) + 1, false))];
        id := Client.Open(h, ended);
        if id <> Count * 2 + 1 then
          Bad := 'the stream ' + IntToStr(id);
        Up[Count].Ended := ended;
        Count := Count + 1;
      end;
    2, 3, 4:
      if Count > 0 then
      begin
        i := Count - 1 - Rnd(Count) mod 20;
        if i >= 0 then
          Send(Client, i, Up[i]);
      end;
    5, 6, 7:
      if Count > 0 then
      begin
        i := Count - 1 - Rnd(Count) mod 20;
        if (i >= 0) and Known[i] and Server.IsOpen(i * 2 + 1) then
          if not Answered[i] then
          begin
            Answered[i] := true;
            ended := Rnd(5) = 0;
            Server.SendHeaders(i * 2 + 1, [Http2Header(':status', '200'),
                               Http2Header('x-b', RndText(100, false))], ended);
            Down[i].Ended := ended;
          end
          else
            Send(Server, i, Down[i]);
      end;
    8:
      if (Count > 0) and (Rnd(6) = 0) then
      begin
        i := Rnd(Count);
        if Client.IsOpen(i * 2 + 1) then
        begin
          Client.Reset(i * 2 + 1, H2Cancel);
          Up[i].Cut := true;
          Down[i].Cut := true;
        end;
      end
      else if Rnd(6) = 0 then
        Client.Ping(IntToHex(Rnd(1000000), 8));
    9:
      { (now and then much is on its way at once) }
      if (Count mod 60 < 40) or (Rnd(12) = 0) then
      begin
        Pass(false);
        Use(false);
      end;
  end;
end;

procedure TTalk.Finish;
var
  i, turns: Integer;
  busy: Boolean;
begin
  turns := 0;
  repeat
    Pass(true);
    Use(true);
    busy := false;
    for i := 0 to Count - 1 do
    begin
      if Known[i] and not Answered[i] and Server.IsOpen(i * 2 + 1) then
      begin
        Answered[i] := true;
        Server.SendHeaders(i * 2 + 1, [Http2Header(':status', '204')], true);
        Down[i].Ended := true;
      end;
      Send(Client, i, Up[i]);
      if Answered[i] then
        Send(Server, i, Down[i]);
      if Client.IsOpen(i * 2 + 1) or Server.IsOpen(i * 2 + 1) then
        busy := true;
    end;
    turns := turns + 1;
  until not busy or (Bad <> '') or (turns > 5000);
  Pass(true);
  if busy and (Bad = '') then
    Bad := 'streams that do not end';
  for i := 0 to Count - 1 do
    if not Up[i].Cut and (Bad = '') then
      if (Up[i].Sent <> Up[i].Got) or (Up[i].SentSum <> Up[i].GotSum) or not Up[i].GotEnd or
         (Down[i].Sent <> Down[i].Got) or (Down[i].SentSum <> Down[i].GotSum) or
         not Down[i].GotEnd then
        Bad := 'stream ' + IntToStr(i * 2 + 1) + ' came out different';
  if (Client.Active <> 0) or (Server.Active <> 0) then
    Bad := 'streams left';
end;

{ Bytes, in pieces, to a server that answers what it can }
procedure Listen(const Bytes: string; out Failed: Boolean; var Bad: string);
var
  e: THttp2Engine;
  ev: THttp2Event;
  s: THttp2Settings;
  over: array of Integer;
  p, n, i, outBytes: Integer;
  hadFailed: Boolean;
begin
  s := Http2DefaultSettings;
  s.MaxConcurrentStreams := 20;
  e := THttp2Engine.Create(true, s);
  over := nil;
  p := 1;
  outBytes := 0;
  hadFailed := false;
  while p <= Length(Bytes) do
  begin
    n := Rnd(30000) + 1;
    e.Receive(Copy(Bytes, p, n));
    p := p + n;
    while e.NextEvent(ev) do
    begin
      if hadFailed then
        Bad := 'an event after the failure';
      case ev.Kind of
        heFailed: hadFailed := true;
        heHeaders, heData:
          begin
            for i := 0 to High(over) do
              if over[i] = ev.StreamId then
                Bad := 'something after the end of a stream';
            if ev.Kind = heData then
              e.Consumed(ev.StreamId, Length(ev.Data))
            else if not ev.Trailers and (Http2CheckHeaders(ev.Headers, hmRequest) <> '') then
              Bad := 'a request that is not valid';
            if ev.EndStream then
            begin
              SetLength(over, Length(over) + 1);
              over[High(over)] := ev.StreamId;
              if e.IsOpen(ev.StreamId) and
                 e.SendHeaders(ev.StreamId, [Http2Header(':status', '200')], false) then
                e.SendData(ev.StreamId, 'hello', 1, true);
            end;
          end;
      end;
    end;
    outBytes := outBytes + Length(e.TakeOutput);
    if e.Failed <> hadFailed then
      Bad := 'a failure without an event';
  end;
  if e.Active > 20 then
    Bad := 'more streams than allowed';
  if outBytes > Length(Bytes) * 8 + 1000 then
    Bad := 'more said than heard';
  Failed := hadFailed;
  e.Free;
end;

var
  rounds, i, j, k, failed, fine, streams: Integer;
  t: TTalk;
  bad, text: string;
  f: Boolean;
begin
  rounds := 6;
  if ParamCount >= 1 then
    Seed := StrToInt(ParamStr(1)) + 1;
  if ParamCount >= 2 then
    rounds := StrToInt(ParamStr(2));
  Hpack(rounds * 50);
  bad := '';
  failed := 0;
  fine := 0;
  streams := 0;
  for i := 1 to rounds do
  begin
    t := TTalk.Create;
    for j := 1 to 1500 do
      if t.Bad = '' then
        t.Step;
    t.Finish;
    if t.Bad = '' then
      t.Long;
    if t.Bad <> '' then
      Writeln('talk ', i, ': ', t.Bad);
    streams := streams + t.Count;
    for j := 1 to 30 do
    begin
      text := t.Record_;
      SetLength(text, Rnd(Length(text)) + 1);
      if Rnd(3) = 0 then
      begin
        { noise after a start that is valid: frames with any head }
        text := Copy(text, 1, 200);
        for k := 1 to 20 do
          text := text + #0#0 + Chr(Rnd(20)) + Chr(Rnd(12)) + Chr(Rnd(256)) + #0#0#0 + Chr(Rnd(8)) +
                  RndText(20, true);
      end
      else
        text := Mutate(text);
      Listen(text, f, bad);
      if bad <> '' then
      begin
        Writeln('listen ', i, '.', j, ': ', bad);
        bad := '';
      end;
      if f then
        failed := failed + 1
      else
        fine := fine + 1;
    end;
    t.Free;
  end;
  Writeln('talks: streams ', streams > rounds * 20);
  Writeln('changed ones: refused some ', failed > 0, ', took some ', fine > 0);
end.
