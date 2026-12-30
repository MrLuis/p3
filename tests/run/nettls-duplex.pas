(* nettls: one task reads a TTlsStream while others write to it, on both ends
   at once, as HTTP/2 does. Every writer asks for a KeyUpdate again and again,
   so the reader has answers of its own to send in the middle of the writers'
   records; the sockets are full most of the time, so sends park halfway.
   Checked: every byte arrives in order; messages of several writers on one
   stream arrive whole; with the tasks of an end on one thread and on many; a
   stream whose peer went away fails its writers instead of leaving them
   waiting.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/nettls-duplex.expected
*)
{$H+}
program nettls_duplex;
uses sysutils, threading, netasync, nettls;

const
  Blocks = 120;
  BlockSize = 30011;

type
  TCount = specialize TAtomic<Integer>;

var
  CliCfg: TTlsClientConfig;
  SrvCfg: TTlsServerConfig;
  Store: TTlsRootStore;

{ byte I (from 0) of what the end Seed sends }
function Pat(Seed: Integer; I: Int64): AnsiChar;
begin
  Result := Chr((I * 7 + I div 251 + Seed) mod 256);
end;

function Repeated(C: AnsiChar; N: Integer): string;
begin
  SetLength(Result, N);
  FillChar(Result[1], N, C);
end;

function Block(Seed, K: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, BlockSize);
  for i := 1 to BlockSize do
    Result[i] := Pat(Seed, Int64(K) * BlockSize + i - 1);
end;

procedure WriteBlocks(S: TTlsStream; Seed: Integer);
var
  k: Integer;
begin
  for k := 0 to Blocks - 1 do
  begin
    S.WriteAll(Block(Seed, k));
    S.RequestKeyUpdate(true);
  end;
end;

function Writer(S: TTlsStream; Seed: Integer): async Boolean;
begin
  Result := false;
  try
    WriteBlocks(S, Seed);
    Result := true;
  except
    on E: ENetError do ;
  end;
end;

{ reads all that the peer Seed sends; how many bytes were right }
function Reader(S: TTlsStream; Seed: Integer): async Int64;
var
  chunk: string;
  i: Integer;
begin
  Result := 0;
  try
    while Result < Int64(Blocks) * BlockSize do
    begin
      chunk := S.ReadSome(20000);
      if chunk = '' then
        exit;
      for i := 1 to Length(chunk) do
      begin
        if chunk[i] <> Pat(Seed, Result) then
          exit;
        Result := Result + 1;
      end;
    end;
  except
    on E: ENetError do ;
  end;
end;

{ one end: reads the peer's bytes while it writes its own }
function OneEnd(S: TTlsStream; Mine, Theirs: Integer; Threads: Boolean): async string;
var
  w: async Boolean;
  r: async Int64;
  sent: Boolean;
  got: Int64;
begin
  if Threads then
  begin
    w := Pool.Run(Writer(S, Mine));
    r := Pool.Run(Reader(S, Theirs));
  end
  else
  begin
    w := Writer(S, Mine);
    r := Reader(S, Theirs);
  end;
  got := await r;
  if got < Int64(Blocks) * BlockSize then
  begin
    { (nobody reads this socket any more: the writers would wait for ever) }
    Writeln('reading stopped after ', got, ' bytes: ', S.Engine.FailureReason);
    Halt(1);
  end;
  sent := await w;
  { an orderly end: closing with bytes not read yet (the peer's last answers
    to a KeyUpdate) would reset the connection under the peer's reader }
  S.CloseNotify;
  NetShutdownWrite(S.Socket);
  try
    while S.ReadSome <> '' do ;
  except
    on E: ENetError do ;
  end;
  Result := 'sent ' + (if sent then 'all' else 'NOT ALL') + ', received ' +
            (if got = Int64(Blocks) * BlockSize then 'all' else IntToStr(got) + ' right');
end;

function ServeEnd(L: TSocket; Threads: Boolean): async string;
var
  s: TTlsStream;
begin
  s := TlsAcceptDirect(NetAcceptDirect(L), SrvCfg);
  Result := await OneEnd(s, 100, 200, Threads);
  s.Free;
end;

function Listener: TSocket;
begin
  Result := NetListen(0, 16, false);
end;

procedure BothWays(Threads: Boolean; const Name: string);
var
  l: TSocket;
  srv: async string;
  c: TTlsStream;
  a, b: string;
begin
  l := Listener;
  srv := Pool.Run(ServeEnd(l, Threads));
  c := Wait(TlsConnect('127.0.0.1', NetBoundPort(l), CliCfg));
  a := Wait(Pool.Run(OneEnd(c, 200, 100, Threads)));
  b := Wait(srv);
  Writeln(Name, ': client ', a);
  Writeln(Name, ': server ', b);
  c.Free;
  NetClose(l);
end;

{ ---- several writers: each message is one WriteAll ---- }

const
  Writers = 8;
  Messages = 60;
  MsgSize = 5000;

function MsgWriter(S: TTlsStream; Id: Integer): async;
var
  k: Integer;
begin
  for k := 1 to Messages do
    S.WriteAll(Repeated(Chr(65 + Id), MsgSize));
end;

function ManyServe(L: TSocket): async Integer;
var
  s: TTlsStream;
  w: array[0..Writers - 1] of async;
  i: Integer;
begin
  s := TlsAcceptDirect(NetAcceptDirect(L), SrvCfg);
  for i := 0 to Writers - 1 do
    w[i] := Pool.Run(MsgWriter(s, i));
  for i := 0 to Writers - 1 do
    await w[i];
  s.CloseNotify;
  Result := 0;
  s.Free;
end;

procedure ManyWriters;
var
  l: TSocket;
  srv: async Integer;
  c: TTlsStream;
  all, chunk: string;
  i, k, whole, len: Integer;
  same: Boolean;
begin
  l := Listener;
  srv := Pool.Run(ManyServe(l));
  c := Wait(TlsConnect('127.0.0.1', NetBoundPort(l), CliCfg));
  all := '';
  try
    repeat
      chunk := c.ReadSome(65536);
      all := all + chunk;
    until chunk = '';
  except
    on E: ENetError do
    begin
      Writeln('many writers: ', E.Message);
      Halt(1);
    end;
  end;
  Wait(srv);
  whole := 0;
  len := Length(all);
  k := 0;
  while k + MsgSize <= len do
  begin
    same := true;
    for i := 2 to MsgSize do
      if all[k + i] <> all[k + 1] then
        same := false;
    if same then
      whole := whole + 1;
    k := k + MsgSize;
  end;
  Writeln('many writers: ', len, ' bytes, ', whole, ' whole messages of ', Writers * Messages);
  c.Free;
  NetClose(l);
end;

{ ---- the peer goes away: writers end with an error ---- }

function GoneWriter(S: TTlsStream; Failed: TCount): async;
var
  k: Integer;
begin
  try
    for k := 1 to 2000 do
      S.WriteAll(Repeated('x', 60000));
  except
    on E: ENetError do
      Failed.Increment;
  end;
end;

function GoneServe(L: TSocket): async;
var
  s: TTlsStream;
begin
  s := TlsAcceptDirect(NetAcceptDirect(L), SrvCfg);
  s.ReadSome(1000);
  Sleep(50);                             { (the writers fill the socket) }
  s.Free;
end;

procedure PeerGone;
var
  l: TSocket;
  srv: async;
  c: TTlsStream;
  w: array[0..3] of async;
  failed: TCount;
  i: Integer;
begin
  failed := TCount.Create(0);
  l := Listener;
  srv := Pool.Run(GoneServe(l));
  c := Wait(TlsConnect('127.0.0.1', NetBoundPort(l), CliCfg));
  for i := 0 to High(w) do
    w[i] := Pool.Run(GoneWriter(c, failed));
  for i := 0 to High(w) do
    Wait(w[i]);
  Wait(srv);
  Writeln('peer gone: ', failed.Load, ' of 4 writers got the error');
  c.Free;
  NetClose(l);
  failed.Free;
end;

var
  cert, key: string;
begin
  TlsMakeSelfSignedCert('localhost', ['localhost'], ['127.0.0.1'], cert, key);
  SrvCfg := TTlsServerConfig.Create;
  SrvCfg.LoadPem(cert, key);
  Store := TTlsRootStore.Create;
  Store.LoadPem(cert);
  CliCfg := TTlsClientConfig.Create;
  CliCfg.RootStore := Store;
  BothWays(false, 'one thread');
  BothWays(true, 'many threads');
  ManyWriters;
  PeerGone;
  CliCfg.Free;
  SrvCfg.Free;
  Store.Free;
end.
