{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcsys;
{ Operating-system access for the self-hosted compiler. Every C library
  call lives here (DIALECT.md section 3); all input and output goes
  through this unit, never through Pascal write/read (section 7). }

interface

type
  TCharArray = array[0..$7FFFFFF] of char;
  PCharArray = ^TCharArray;
  TPCharArray = array[0..$FFFFFFF] of pchar;
  PPCharArray = ^TPCharArray;

var
  { C streams for standard output and standard error. }
  sysOut, sysErr: pointer;

procedure sysInit;

{ Output. Streams are buffered by the C library; sysFlush (and sysExit)
  write them out. }
procedure sysWrite(f: pointer; const s: string);
procedure sysWriteChar(f: pointer; c: char);
procedure sysWriteChars(f: pointer; p: PCharArray; start, count: int64);
procedure sysFlush;

{ Flushes the output streams and ends the program with the given status. }
procedure sysExit(code: longint);

{ Reads a whole file ('-': standard input) into a new buffer of len bytes
  followed by #0. Returns false if it cannot be opened or read. }
function sysReadFile(const path: string; var data: PCharArray;
                     var len: int64): boolean;
{ Writes count bytes of p to a file; false on failure. }
function sysWriteFile(const path: string; p: PCharArray; count: int64): boolean;
{ Why path cannot be read, as strerror would say it (errno is not portable
  to reach): missing, or present but unreadable. }
{ Is path a directory? }
function sysIsDirectory(const path: string): boolean;
function sysOpenError(const path: string): string;
{ The same for a file that cannot be created or written. }
function sysCreateError(const path: string): string;
function sysFileExists(const path: string): boolean;
{ Does path name a file that is not a directory? }
function sysIsRegularFile(const path: string): boolean;
procedure sysRemoveFile(const path: string);
{ Creates directory path and its missing parents (mkdir -p); errors are
  ignored (they show when the directory is used). }
procedure sysMakeDirs(const path: string);

{ The environment variable name, if set. }
function sysGetEnv(const name: string; var value: string): boolean;
{ Runs argv[0] directly via fork/execvp/waitpid with optional stdin/stdout/stderr
  redirects ('' = inherit parent fd; errPath = outPath shares stdout fd) and
  optional timeout in seconds (0 = unlimited). Returns child exit code
  (or 128 + signal), -2 on timeout (timedOut := true), or -1 on launch error. }
function sysExec(argv: PPCharArray; const inPath, outPath, errPath: string;
                 timeoutSecs: longint; var timedOut: boolean): longint;
{ Runs argv[0] with inputText fed to stdin and stdout captured into a heap
  buffer capData[0..capLen-1] (caller frees with freemem; stderr discarded).
  Returns child exit code, or -1 on launch error. }
function sysExecFeedCapture(argv: PPCharArray; const inputText: string;
                            var capData: PCharArray; var capLen: int64): longint;
{ A new empty file in $TMPDIR (or /tmp) named p3-XXXXXX<suffix>; '' if
  it cannot be created. }
function sysTempFile(const suffix: string): string;
{ The absolute path of path with links resolved (C realpath); '' if it
  does not exist. }
function sysRealPath(const path: string): string;
{ The first executable file named name in a directory of $PATH; ''. }
function sysFindProgram(const name: string): string;
{ Is path an executable file? }
function sysIsExecutable(const path: string): boolean;
{ Can fd be positioned (a file, not a pipe or terminal)? }
function sysIsSeekable(fd: longint): boolean;
{ The current directory ('' if unknown). }
function sysGetCwd: string;
{ The path of this program's executable, links resolved; '' if unknown. }
function sysExecutablePath: string;
{ Is file descriptor fd (1: stdout, 2: stderr) a terminal? }
function sysIsTerminal(fd: longint): boolean;
{ The double written in s (C strtod); ok is false if s is not a number. }
function sysStrToReal(const s: string; var ok: boolean): double;
{ +infinity (built from its bits: computing it would trap under FPC). }
function sysInfinity: double;

implementation

function c_fopen(path, mode: pchar): pointer; cdecl; external 'c' name 'fopen';
function c_fdopen(fd: longint; mode: pchar): pointer; cdecl; external 'c' name 'fdopen';
function c_fread(buf: pointer; size, n: int64; f: pointer): int64; cdecl; external 'c' name 'fread';
function c_fwrite(buf: pointer; size, n: int64; f: pointer): int64; cdecl; external 'c' name 'fwrite';
function c_fclose(f: pointer): longint; cdecl; external 'c' name 'fclose';
function c_fflush(f: pointer): longint; cdecl; external 'c' name 'fflush';
function c_remove(path: pchar): longint; cdecl; external 'c' name 'remove';
function c_getenv(name: pchar): pchar; cdecl; external 'c' name 'getenv';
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
function c_time(t: pointer): int64; cdecl; external 'c' name 'time';
function c_isatty(fd: longint): longint; cdecl; external 'c' name 'isatty';
function c_strtod(s: pchar; endp: pointer): double; cdecl; external 'c' name 'strtod';
function c_mkstemps(template: pchar; suffixLen: longint): longint; cdecl;
  external 'c' name 'mkstemps';
function c_close(fd: longint): longint; cdecl; external 'c' name 'close';
function c_realpath(path: pchar; resolved: pchar): pchar; cdecl;
  external 'c' name 'realpath';
procedure c_free(p: pointer); cdecl; external 'c' name 'free';
function c_mkdir(path: pchar; mode: longint): longint; cdecl; external 'c' name 'mkdir';
function c_setvbuf(f: pointer; buf: pointer; mode: longint; size: int64): longint; cdecl;
  external 'c' name 'setvbuf';

const
  ioUnbuffered = 2; { _IONBF on glibc and macOS }

procedure sysInit;
var
  ignored: longint;
begin
  sysOut := c_fdopen(1, 'w');
  sysErr := c_fdopen(2, 'w');
  { diagnostics appear as they are reported, before any output written at
    the end (like llvm::errs) }
  ignored := c_setvbuf(sysErr, nil, ioUnbuffered, 0);
end;

procedure sysWrite(f: pointer; const s: string);
begin
  if length(s) > 0 then
    c_fwrite(@s[1], 1, length(s), f);
end;

procedure sysWriteChar(f: pointer; c: char);
begin
  c_fwrite(@c, 1, 1, f);
end;

procedure sysWriteChars(f: pointer; p: PCharArray; start, count: int64);
begin
  if count > 0 then
    {$R-}
    c_fwrite(@p^[start], 1, count, f);
    {$R+}
end;

procedure sysFlush;
begin
  c_fflush(sysOut);
  c_fflush(sysErr);
end;

procedure sysExit(code: longint);
begin
  sysFlush;
  halt(code);
end;

{ s with a terminating #0 in buf, for C. }
procedure toC(const s: string; var buf: string);
begin
  buf := s + #0;
end;

function sysReadFile(const path: string; var data: PCharArray;
                     var len: int64): boolean;
var
  cpath: string;
  f: pointer;
  cap, got: int64;
begin
  sysReadFile := false;
  data := nil;
  len := 0;
  toC(path, cpath);
  if path = '-' then
    f := c_fdopen(0, 'rb')
  else
    f := c_fopen(@cpath[1], 'rb');
  if f = nil then
    exit;
  if (path <> '-') and sysIsDirectory(path) then
  begin { a directory reads no bytes as a file does not (LLVM's
         'Is a directory') }
    c_fclose(f);
    exit;
  end;
  cap := 65536;
  getmem(data, cap);
  repeat
    if len + 1 >= cap then
    begin
      cap := cap * 2;
      reallocmem(data, cap);
    end;
    {$R-}
    got := c_fread(@data^[len], 1, cap - len - 1, f);
    {$R+}
    len := len + got;
  until got = 0;
  if path <> '-' then
    c_fclose(f);
  {$R-}
  data^[len] := #0;
  {$R+}
  sysReadFile := true;
end;

function sysWriteFile(const path: string; p: PCharArray; count: int64): boolean;
var
  cpath: string;
  f: pointer;
  ok: boolean;
begin
  toC(path, cpath);
  f := c_fopen(@cpath[1], 'wb');
  if f = nil then
    exit(false);
  ok := (count = 0) or (c_fwrite(p, 1, count, f) = count);
  ok := (c_fclose(f) = 0) and ok;
  sysWriteFile := ok;
end;

function c_access(path: pchar; mode: longint): longint; cdecl; external 'c' name 'access';

function c_opendir(path: pchar): pointer; cdecl; external 'c' name 'opendir';
function c_closedir(d: pointer): longint; cdecl; external 'c' name 'closedir';

function sysIsDirectory(const path: string): boolean;
var
  cpath: string;
  d: pointer;
begin
  toC(path, cpath);
  d := c_opendir(@cpath[1]);
  if d <> nil then
  begin
    c_closedir(d);
    sysIsDirectory := true;
  end
  else
    sysIsDirectory := false;
end;

function sysOpenError(const path: string): string;
var
  cpath: string;
begin
  toC(path, cpath);
  if c_access(@cpath[1], 0) <> 0 then
    sysOpenError := 'No such file or directory'
  else if sysIsDirectory(path) then
    sysOpenError := 'Is a directory'
  else
    sysOpenError := 'Permission denied';
end;

function sysCreateError(const path: string): string;
var
  i: longint;
  cdir: string;
  dir: string;
begin
  dir := '.';
  for i := length(path) downto 1 do
    if path[i] = '/' then
    begin
      if i = 1 then
        dir := '/'
      else
        dir := copy(path, 1, i - 1);
      break;
    end;
  toC(dir, cdir);
  if sysIsDirectory(path) then
    sysCreateError := 'Is a directory'
  else if c_access(@cdir[1], 0) <> 0 then
    sysCreateError := 'No such file or directory'
  else
    sysCreateError := 'Permission denied';
end;

function sysFileExists(const path: string): boolean;
var
  cpath: string;
  f: pointer;
begin
  toC(path, cpath);
  f := c_fopen(@cpath[1], 'rb');
  if f <> nil then
    c_fclose(f);
  sysFileExists := f <> nil;
end;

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

function sysIsRegularFile(const path: string): boolean;
begin
  sysIsRegularFile := sysFileExists(path) and not sysIsDirectory(path);
end;

procedure sysRemoveFile(const path: string);
var
  cpath: string;
begin
  toC(path, cpath);
  c_remove(@cpath[1]);
end;

function sysGetEnv(const name: string; var value: string): boolean;
var
  cname: string;
  p: PCharArray;
  i: longint;
begin
  toC(name, cname);
  p := PCharArray(c_getenv(@cname[1]));
  value := '';
  if p = nil then
    exit(false);
  i := 0;
  {$R-}
  while (p^[i] <> #0) and (i < 255) do
  begin
    value := value + p^[i];
    i := i + 1;
  end;
  {$R+}
  sysGetEnv := true;
end;

{ The C string p (at most 255 characters). }
function fromC(p: PCharArray): string;
var
  s: string;
  i: longint;
begin
  s := '';
  i := 0;
  {$R-}
  while (p^[i] <> #0) and (i < 255) do
  begin
    s := s + p^[i];
    i := i + 1;
  end;
  {$R+}
  fromC := s;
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
    else if length(dir) < 255 then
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
  exe := paramstr(0);
  if pos('/', exe) = 0 then
    exe := sysFindProgram(exe);
  if exe = '' then
    exit('');
  sysExecutablePath := sysRealPath(exe);
end;

function sysIsTerminal(fd: longint): boolean;
begin
  sysIsTerminal := c_isatty(fd) <> 0;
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

function sysInfinity: double;
type
  TOverlay = record
    case boolean of
      true: (d: double);
      false: (bits: int64);
  end;
var
  o: TOverlay;
begin
  o.bits := $7FF0000000000000;
  sysInfinity := o.d;
end;

function sysStrToReal(const s: string; var ok: boolean): double;
var
  cs: string;
  endp: PCharArray;
begin
  toC(s, cs);
  sysStrToReal := c_strtod(@cs[1], @endp);
  ok := (length(s) > 0) and (endp = PCharArray(@cs[length(s) + 1]));
end;

end.
