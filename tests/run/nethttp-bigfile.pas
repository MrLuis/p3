{ A file too large for one answer (ServeFile's answers are strings): 500 for
  GET and HEAD on both engines, and the server goes on. It used to stop the
  whole program, and HEAD gave a negative Content-Length. The file is given
  its size and never written, so it is made at once; its low 32 bits are a
  size that could be sent, which is what Windows' ftello gives.
  RUN: rm -rf %t.dir && mkdir -p %t.dir
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: cd %t.dir && %t | diff - %S/nethttp-bigfile.expected
  RUN: rm -rf %t.dir
  }
{$H+}
program nethttp_bigfile;
uses sysutils, netasync, netloop, netrouter, nethttp;

var
  Router: THttpRouter;

function Exchange(Port: Integer; const Req: string): string;
var
  s: TSocket;
  buf: array[0..4095] of byte;
  n: LongInt;
  chunk: string;
begin
  s := Wait(NetConnect('127.0.0.1', Port));
  Wait(NetSendPtr(s, PChar(Req), Length(Req)));
  Result := '';
  while true do
  begin
    n := Wait(NetReadInto(s, @buf, sizeof(buf)));
    if n <= 0 then
      break;
    SetLength(chunk, n);
    Move(buf[0], chunk[1], n);
    Result := Result + chunk;
  end;
  NetClose(s);
end;

{ the status, the Content-Length and the body }
procedure Show(const What: string; Port: Integer; const Method, Name: string);
var
  r, len: string;
  p: Integer;
begin
  r := Exchange(Port, Method + ' /' + Name + ' HTTP/1.1'#13#10'Connection: close'#13#10#13#10);
  p := Pos('Content-Length: ', r);
  len := Copy(r, p + 16, Length(r));
  len := Copy(len, 1, Pos(#13, len) - 1);
  Writeln(What, ' ', Method, ' ', Name, ': ', Copy(r, 10, 3), ' length ', len,
          ' [', Trim(Copy(r, Pos(#13#10#13#10, r) + 4, Length(r))), ']');
end;

procedure Check(const What: string; Port: Integer);
begin
  Show(What, Port, 'GET', 'big.bin');
  Show(What, Port, 'HEAD', 'big.bin');
  Show(What, Port, 'GET', 'small.txt');
  Show(What, Port, 'HEAD', 'small.txt');
end;

function RunLoop(Srv: TNetLoopServer): async;
begin
  Srv.Run;
end;

{$IFDEF MSWINDOWS}
function CreateFileA(name: PChar; access, share: Cardinal; security: Pointer;
                     how, flags: Cardinal; template: Pointer): Pointer; stdcall;
  external 'kernel32' name 'CreateFileA';
function SetFilePointerEx(h: Pointer; distance: Int64; newPos: Pointer;
                          method: Cardinal): LongInt; stdcall;
  external 'kernel32' name 'SetFilePointerEx';
function SetEndOfFile(h: Pointer): LongInt; stdcall; external 'kernel32' name 'SetEndOfFile';
function CloseHandle(h: Pointer): LongInt; stdcall; external 'kernel32' name 'CloseHandle';

function MakeBig(const Name: string; Size: Int64): Boolean;
var
  h: Pointer;
begin
  h := CreateFileA(PChar(Name), $40000000 { write }, 0, nil, 2 { a new one }, 128, nil);
  Result := (SetFilePointerEx(h, Size, nil, 0) <> 0) and (SetEndOfFile(h) <> 0);
  CloseHandle(h);
end;
{$ELSE}
function c_truncate(name: PChar; size: Int64): LongInt; cdecl; external 'c' name 'truncate';

function MakeBig(const Name: string; Size: Int64): Boolean;
var
  t: text;
begin
  Assign(t, Name); Rewrite(t); Close(t);
  Result := c_truncate(PChar(Name), Size) = 0;
end;
{$ENDIF}

procedure MakeFiles;
var
  t: text;
begin
  Assign(t, 'small.txt'); Rewrite(t); Write(t, 'small'); Close(t);
  if not MakeBig('big.bin', Int64(4400) * 1024 * 1024) then
    Writeln('big.bin could not be made');
end;

var
  srv: TNetLoopServer;
  loopTask: async;
  opt: TNetListenOpts;
  lst: TSocket;
begin
  MakeFiles;
  Router := THttpRouter.Create;
  Router.Get('/*', FileServer('.'));
  Router.Head('/*', FileServer('.'));

  srv := TNetLoopServer.Create(1);
  srv.Listen('127.0.0.1', 0);
  HttpServeLoop(srv, RouterHandler(Router));
  loopTask := Pool.Run(RunLoop(srv));
  Check('loop', srv.BoundPort);
  srv.Stop;
  Wait(loopTask);
  srv.Free;

  opt.ReuseAddr := true;
  opt.ReusePort := false;
  lst := NetListenTo('127.0.0.1', 0, 128, opt);
  detached HttpServeAsync(lst, RouterHandler(Router));
  Check('async', NetBoundPort(lst));
  DeleteFile('big.bin');
end.
