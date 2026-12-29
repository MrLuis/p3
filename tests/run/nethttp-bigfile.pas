{ A file too large for one answer (ServeFile's answers are strings): 500 for
  GET and HEAD on both engines, and the server goes on. It used to stop the
  whole program, and HEAD gave a negative Content-Length. The file is sparse,
  so it takes no room; not on Windows, where it would.
  UNSUPPORTED: system-windows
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

procedure MakeFiles;
var
  f: file of byte;
  t: text;
  b: byte;
begin
  Assign(t, 'small.txt'); Rewrite(t); Writeln(t, 'small'); Close(t);
  b := 1;
  Assign(f, 'big.bin'); Rewrite(f); Seek(f, Int64(2200) * 1024 * 1024); Write(f, b); Close(f);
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
end.
