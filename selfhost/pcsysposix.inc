{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ pcsys.pas on Linux and macOS: running programs and asking about paths,
  with the C library's own calls. (Windows: pcsyshost.inc.) }

function c_fork: longint; cdecl; external 'c' name 'fork';
function c_execvp(file_: pchar; argv: pointer): longint; cdecl; external 'c' name 'execvp';
function c_waitpid(pid: longint; status: pointer; options: longint): longint; cdecl;
  external 'c' name 'waitpid';
procedure c__exit(code: longint); cdecl; external 'c' name '_exit';
function c_dup2(oldfd, newfd: longint): longint; cdecl; external 'c' name 'dup2';
function c_pipe(fds: pointer): longint; cdecl; external 'c' name 'pipe';
function c_read(fd: longint; buf: pointer; count: int64): int64; cdecl; external 'c' name 'read';
function c_write(fd: longint; buf: pointer; count: int64): int64; cdecl; external 'c' name 'write';
function c_fileno(f: pointer): longint; cdecl; external 'c' name 'fileno';
function c_kill(pid, sig: longint): longint; cdecl; external 'c' name 'kill';
function c_usleep(usec: cardinal): longint; cdecl; external 'c' name 'usleep';
type
  TSignalHandler = procedure(signum: longint); cdecl;
function c_signal(signum: longint; handler: TSignalHandler): pointer; cdecl;
  external 'c' name 'signal';

{ A handler, not SIG_IGN, which a started program would inherit. }
procedure ignoreInterrupt(signum: longint); cdecl;
begin
end;

procedure sysHoldInterrupts;
var
  previous: pointer;
begin
  previous := c_signal(2, @ignoreInterrupt); { SIGINT }
end;
function c_time(t: pointer): int64; cdecl; external 'c' name 'time';
function c_mkstemps(template: pchar; suffixLen: longint): longint; cdecl;
  external 'c' name 'mkstemps';
function c_close(fd: longint): longint; cdecl; external 'c' name 'close';
function c_realpath(path: pchar; resolved: pchar): pchar; cdecl;
  external 'c' name 'realpath';
procedure c_free(p: pointer); cdecl; external 'c' name 'free';
function c_mkdir(path: pchar; mode: longint): longint; cdecl; external 'c' name 'mkdir';

procedure sysMakeDirs(const path: string);
var
  i: longint;
  cpath: string;
begin
  for i := 2 to length(path) + 1 do
    if (i = length(path) + 1) or (path[i] = '/') then
    begin
      toC(copy(path, 1, i - 1), cpath);
      c_mkdir(@cpath[1], 511); { 0777 }
    end;
end;

function sysTempFile(const suffix: string): string;
var
  dir, t: string;
  fd: longint;
begin
  if not sysGetEnv('TMPDIR', dir) or (dir = '') then
    dir := '/tmp';
  if dir[length(dir)] <> '/' then
    dir := dir + '/';
  toC(dir + 'p3-XXXXXX' + suffix, t);
  fd := c_mkstemps(@t[1], length(suffix));
  if fd < 0 then
    exit('');
  c_close(fd);
  sysTempFile := copy(t, 1, length(t) - 1);
end;

function sysRealPath(const path: string): string;
var
  cpath: string;
  r: PCharArray;
begin
  toC(path, cpath);
  r := PCharArray(c_realpath(@cpath[1], nil));
  if r = nil then
    exit('');
  sysRealPath := fromC(r);
  c_free(r);
end;

function sysIsExecutable(const path: string): boolean;
var
  cpath: string;
begin
  toC(path, cpath);
  sysIsExecutable := sysIsRegularFile(path) and (c_access(@cpath[1], 1) = 0);
end;

function sysFindProgram(const name: string): string;
var
  p: PCharArray;
  dir, candidate: string;
  i: longint;
begin
  sysFindProgram := '';
  p := PCharArray(c_getenv('PATH'));
  if p = nil then
    exit;
  i := 0;
  dir := '';
  {$R-}
  repeat
    if (p^[i] = ':') or (p^[i] = #0) then
    begin
      if dir = '' then
        dir := '.';
      candidate := dir + '/' + name;
      if sysIsExecutable(candidate) then
        exit(candidate);
      dir := '';
    end
    else
      dir := dir + p^[i];
    i := i + 1;
  until p^[i - 1] = #0;
  {$R+}
end;

function c_getcwd(buf: pchar; size: int64): pchar; cdecl; external 'c' name 'getcwd';
function c_lseek(fd: longint; offset: int64; whence: longint): int64; cdecl;
  external 'c' name 'lseek';

function sysIsSeekable(fd: longint): boolean;
begin
  sysIsSeekable := c_lseek(fd, 0, 1) <> -1; { SEEK_CUR }
end;

function sysGetCwd: string;
var
  buf: array[0..4095] of char;
begin
  if c_getcwd(@buf[0], 4096) = nil then
    exit('');
  sysGetCwd := fromC(PCharArray(@buf[0]));
end;

function sysExecutablePath: string;
var
  exe: string;
begin
  exe := sysParamStr(0);
  if pos('/', exe) = 0 then
    exe := sysFindProgram(exe);
  if exe = '' then
    exit('');
  sysExecutablePath := sysRealPath(exe);
end;

function canExec(prog: pchar): boolean;
var
  p: PCharArray;
  i: longint;
  hasSlash: boolean;
begin
  if prog = nil then
    exit(false);
  p := PCharArray(prog);
  hasSlash := false;
  i := 0;
  {$R-}
  while p^[i] <> #0 do
  begin
    if p^[i] = '/' then
    begin
      hasSlash := true;
      break;
    end;
    i := i + 1;
  end;
  {$R+}
  if hasSlash then
    canExec := c_access(prog, 1) = 0
  else
    canExec := sysFindProgram(fromC(p)) <> '';
end;

function openStream(const path, mode: string): pointer;
var
  cpath, cmode: string;
begin
  toC(path, cpath);
  toC(mode, cmode);
  openStream := c_fopen(@cpath[1], @cmode[1]);
end;

function decodeWaitStatus(status: longint): longint;
begin
  if (status and $7F) = 0 then
    decodeWaitStatus := (status shr 8) and $FF
  else
    decodeWaitStatus := 128 + (status and $7F);
end;

function sysExec(argv: PPCharArray; const inPath, outPath, errPath: string;
                 timeoutSecs: longint; var timedOut: boolean): longint;
var
  inF, outF, errF: pointer;
  inFd, outFd, errFd, pid, status, r: longint;
  limitUs, elapsedUs, startSec: int64;
  stepUs: cardinal;
begin
  timedOut := false;
  if (argv = nil) or not canExec(argv^[0]) then
    exit(-1);
  inF := nil; outF := nil; errF := nil;
  inFd := -1; outFd := -1; errFd := -1;
  if inPath <> '' then
  begin
    inF := openStream(inPath, 'rb');
    if inF = nil then
      exit(-1);
    inFd := c_fileno(inF);
  end;
  if outPath <> '' then
  begin
    outF := openStream(outPath, 'wb');
    if outF = nil then
    begin
      if inF <> nil then c_fclose(inF);
      exit(-1);
    end;
    outFd := c_fileno(outF);
  end;
  if errPath <> '' then
  begin
    if errPath = outPath then
      errFd := outFd
    else
    begin
      errF := openStream(errPath, 'wb');
      if errF = nil then
      begin
        if inF <> nil then c_fclose(inF);
        if outF <> nil then c_fclose(outF);
        exit(-1);
      end;
      errFd := c_fileno(errF);
    end;
  end;
  sysFlush;
  pid := c_fork;
  if pid < 0 then
  begin
    if inF <> nil then c_fclose(inF);
    if outF <> nil then c_fclose(outF);
    if errF <> nil then c_fclose(errF);
    exit(-1);
  end;
  if pid = 0 then
  begin
    if inFd >= 0 then c_dup2(inFd, 0);
    if outFd >= 0 then c_dup2(outFd, 1);
    if errFd >= 0 then c_dup2(errFd, 2);
    if inFd > 2 then c_close(inFd);
    if (outFd > 2) and (outFd <> inFd) then c_close(outFd);
    if (errFd > 2) and (errFd <> outFd) and (errFd <> inFd) then c_close(errFd);
    {$R-}
    c_execvp(argv^[0], argv);
    {$R+}
    c__exit(127);
  end;
  if inF <> nil then c_fclose(inF);
  if outF <> nil then c_fclose(outF);
  if errF <> nil then c_fclose(errF);
  status := 0;
  if timeoutSecs <= 0 then
  begin
    if c_waitpid(pid, @status, 0) < 0 then
      exit(-1);
  end
  else
  begin
    limitUs := int64(timeoutSecs) * 1000000;
    elapsedUs := 0;
    startSec := c_time(nil);
    stepUs := 100;
    repeat
      r := c_waitpid(pid, @status, 1);
      if r > 0 then
        break;
      if r < 0 then
        exit(-1);
      if (elapsedUs >= limitUs) or ((c_time(nil) - startSec) > timeoutSecs) then
      begin
        c_kill(pid, 9);
        c_waitpid(pid, @status, 0);
        timedOut := true;
        exit(-2);
      end;
      c_usleep(stepUs);
      elapsedUs := elapsedUs + stepUs;
      if stepUs < 10000 then
        stepUs := stepUs * 2;
    until false;
  end;
  sysExec := decodeWaitStatus(status);
end;

function sysExecFeedCapture(argv: PPCharArray; const inputText: string;
                            var capData: PCharArray; var capLen: int64): longint;
var
  inPipe, outPipe: array[0..1] of longint;
  nulF: pointer;
  nulFd, pid, status: longint;
  off, n, got, cap: int64;
begin
  capData := nil;
  capLen := 0;
  if (argv = nil) or not canExec(argv^[0]) then
    exit(-1);
  if c_pipe(@inPipe[0]) <> 0 then
    exit(-1);
  if c_pipe(@outPipe[0]) <> 0 then
  begin
    c_close(inPipe[0]); c_close(inPipe[1]);
    exit(-1);
  end;
  nulF := openStream('/dev/null', 'wb');
  nulFd := -1;
  if nulF <> nil then
    nulFd := c_fileno(nulF);
  sysFlush;
  pid := c_fork;
  if pid < 0 then
  begin
    c_close(inPipe[0]); c_close(inPipe[1]);
    c_close(outPipe[0]); c_close(outPipe[1]);
    if nulF <> nil then c_fclose(nulF);
    exit(-1);
  end;
  if pid = 0 then
  begin
    c_dup2(inPipe[0], 0);
    c_dup2(outPipe[1], 1);
    if nulFd >= 0 then
      c_dup2(nulFd, 2);
    c_close(inPipe[0]); c_close(inPipe[1]);
    c_close(outPipe[0]); c_close(outPipe[1]);
    if nulFd > 2 then
      c_close(nulFd);
    {$R-}
    c_execvp(argv^[0], argv);
    {$R+}
    c__exit(127);
  end;
  c_close(inPipe[0]);
  c_close(outPipe[1]);
  if nulF <> nil then
    c_fclose(nulF);
  off := 0;
  while off < length(inputText) do
  begin
    n := c_write(inPipe[1], @inputText[off + 1], length(inputText) - off);
    if n <= 0 then
      break;
    off := off + n;
  end;
  c_close(inPipe[1]);
  cap := 4096;
  getmem(capData, cap);
  repeat
    if capLen + 1024 > cap then
    begin
      cap := cap * 2;
      reallocmem(capData, cap);
    end;
    {$R-}
    got := c_read(outPipe[0], @capData^[capLen], cap - capLen);
    {$R+}
    if got <= 0 then
      break;
    capLen := capLen + got;
  until false;
  c_close(outPipe[0]);
  status := 0;
  if c_waitpid(pid, @status, 0) < 0 then
    exit(-1);
  sysExecFeedCapture := decodeWaitStatus(status);
end;


{ No lld inside: only the Windows build of the compiler can have it. }
function sysMinGWLibraries(const executable: string): string;
begin
  sysMinGWLibraries := '';
end;

function sysLinkMinGW(const obj: string; units: PPCharArray; const runtime: string;
                      extra: PPCharArray; const output, libs: string): longint;
begin
  sysLinkMinGW := 1;
end;

type
  TPollFd = record
    fd: longint;
    events, revents: smallint;
  end;

function c_poll(fds: pointer; n: int64; timeout: longint): longint; cdecl;
  external 'c' name 'poll';

function sysStdinWait(ms: longint): boolean;
var
  p: TPollFd;
  r: longint;
begin
  p.fd := 0;
  p.events := 1; { POLLIN }
  p.revents := 0;
  r := c_poll(@p, 1, ms);
  { ready, an error, or a hang-up: a read will not block }
  sysStdinWait := r <> 0;
end;

function sysStdinRead(buf: pointer; count: int64): int64;
begin
  sysStdinRead := c_read(0, buf, count);
end;
