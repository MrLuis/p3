{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcsys;
{$H+} { strings of any length (DIALECT.md section 2) }
{$IFDEF MSWINDOWS}{$DEFINE P3_HOST_SHIM}{$ENDIF}
{ Operating-system access for the self-hosted compiler. Every C library
  call lives here (DIALECT.md section 3); all input and output goes
  through this unit, never through Pascal write/read (section 7). Running
  programs and asking about paths differ on Windows: pcsysposix.inc, and
  pcsyshost.inc over src/selfhost/HostSupport.cpp. (P3_HOST_SHIM: the
  latter, which Linux can build too, to test it.) }

interface

type
  TCharArray = array[0..$7FFFFFFE] of char;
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

{ Command-line argument i (0: the program's name; up to paramcount), whole:
  paramstr gives at most 255 characters of it. }
function sysParamStr(i: longint): string;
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
{ MinGW-w64's libraries for the lld inside this compiler, which runs as
  executable; '' if there are none or it has no lld (Windows only). }
function sysMinGWLibraries(const executable: string): string;
{ Links a Windows program with that lld; units and extra (the -L and -l
  options) end in nil. lld's exit status. }
function sysLinkMinGW(const obj: string; units: PPCharArray; const runtime: string;
                      extra: PPCharArray; const output, libs: string): longint;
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
{ Ctrl-C from now on does not end this program while it waits for one it
  started, which still gets it (on Windows, no change). }
procedure sysHoldInterrupts;
{ The path of this program's executable, links resolved; '' if unknown. }
function sysExecutablePath: string;
{ Whether c separates the parts of a path: '/', and '\' on Windows. }
function sysIsPathSep(c: char): boolean;
{ Where the last of path's separators is; 0 if it has none. }
function sysLastPathSep(const path: string): longint;
{ The file name the host runs the program path as: on Windows it ends in
  .exe. }
function sysHostExecutable(const path: string): string;
{ Whether path starts at a root: '/', and on Windows '\' or a drive. }
function sysIsAbsolutePath(const path: string): boolean;
{ path, which was put together as '/' + its parts, as the host writes it:
  on Windows '/C:/x' is 'C:/x'. }
function sysRootedPath(const path: string): string;
{ Is file descriptor fd (1: stdout, 2: stderr) a terminal? }
function sysIsTerminal(fd: longint): boolean;
{ The double written in s (C strtod); ok is false if s is not a number. }
function sysStrToReal(const s: string; var ok: boolean): double;
{ +infinity (built from its bits: computing it would trap under FPC). }
function sysInfinity: double;
{ The processor time used so far, in milliseconds (p3 --verbose). }
function sysClockMillis: int64;
{ Standard input without the C library's buffer (the language server reads
  its messages with it): whether a read would not block (input is ready, or
  the end of it), waiting up to ms milliseconds (negative: as long as it
  takes); and a read of at most count bytes: how many, 0 at the end of the
  input, -1 on an error. }
function sysStdinWait(ms: longint): boolean;
function sysStdinRead(buf: pointer; count: int64): int64;
{ The Pascal source files (.pas, .pp, .p, .lpr, .dpr) in the directory dir and
  below it, but not in hidden directories: their paths in order, each with
  a line break after it (p3 fmt). Empty if dir cannot be read. }
function sysListSources(const dir: string): string;
{ The .pas and .pp files directly in the directory dir (not below it): their
  file names in order, each with a line break after it (the language
  server's uses completion). Empty if dir cannot be read. }
function sysListUnits(const dir: string): string;

{ The hashes by which the language server tells whether what an analysis read
  has changed (include/p3/Support/InputHashes.h, in the library
  p3LatePasses): of bytes, of a file's text (0: unreadable), and of the names
  of the sources in a directory. }
function p3HashBytes(data: pointer; size: int64): int64; cdecl;
  external name 'p3_hash_bytes';
function p3HashFile(path: pchar): int64; cdecl; external name 'p3_hash_file';
function p3HashDir(path: pchar): int64; cdecl; external name 'p3_hash_dir';

implementation

function c_fopen(path, mode: pchar): pointer; cdecl; external 'c' name 'fopen';
function c_fdopen(fd: longint; mode: pchar): pointer; cdecl; external 'c' name 'fdopen';
function c_fread(buf: pointer; size, n: int64; f: pointer): int64; cdecl; external 'c' name 'fread';
function c_fwrite(buf: pointer; size, n: int64; f: pointer): int64; cdecl; external 'c' name 'fwrite';
function c_fclose(f: pointer): longint; cdecl; external 'c' name 'fclose';
function c_fflush(f: pointer): longint; cdecl; external 'c' name 'fflush';
function c_remove(path: pchar): longint; cdecl; external 'c' name 'remove';
function c_getenv(name: pchar): pchar; cdecl; external 'c' name 'getenv';
function c_isatty(fd: longint): longint; cdecl; external 'c' name 'isatty';
function c_strtod(s: pchar; endp: pointer): double; cdecl; external 'c' name 'strtod';
function c_setvbuf(f: pointer; buf: pointer; mode: longint; size: int64): longint; cdecl;
  external 'c' name 'setvbuf';

const
{$IFDEF MSWINDOWS}
  ioUnbuffered = 4; { _IONBF in MinGW-w64's C libraries }
{$ELSE}
  ioUnbuffered = 2; { _IONBF on glibc and macOS }
{$ENDIF}

procedure sysInit;
var
  ignored: longint;
begin
  { binary, as llvm::outs: Windows would write #13#10 for #10. Standard
    error is text, as llvm::errs. }
  sysOut := c_fdopen(1, 'wb');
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

function c_clock: int64; cdecl; external 'c' name 'clock';
function listSourcesC(path: pchar; buf: pchar; size: int64): int64; cdecl;
  external name 'p3_list_sources';
function listUnitsC(path: pchar; buf: pchar; size: int64): int64; cdecl;
  external name 'p3_list_units';

function sysClockMillis: int64;
begin
{$IFDEF MSWINDOWS}
  sysClockMillis := c_clock; { CLOCKS_PER_SEC is 1000 }
{$ELSE}
  sysClockMillis := c_clock div 1000; { 1000000 }
{$ENDIF}
end;

function sysListSources(const dir: string): string;
var
  cpath: string;
  buf: string;
  need: int64;
begin
  toC(dir, cpath);
  setlength(buf, 65536);
  need := listSourcesC(@cpath[1], @buf[1], length(buf));
  if need < 0 then
    exit('');
  if need > length(buf) then
  begin
    setlength(buf, need + 1);
    need := listSourcesC(@cpath[1], @buf[1], length(buf));
  end;
  sysListSources := copy(buf, 1, need);
end;

function sysListUnits(const dir: string): string;
var
  cpath: string;
  buf: string;
  need: int64;
begin
  toC(dir, cpath);
  setlength(buf, 65536);
  need := listUnitsC(@cpath[1], @buf[1], length(buf));
  if need < 0 then
    exit('');
  if need > length(buf) then
  begin
    setlength(buf, need + 1);
    need := listUnitsC(@cpath[1], @buf[1], length(buf));
  end;
  sysListUnits := copy(buf, 1, need);
end;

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
    if sysIsPathSep(path[i]) then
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

{ The program's argv: Free Pascal's, or the p3 runtime's. }
{$IFNDEF FPC}
var
  pasProgArgv: PPCharArray; external name '__pas_prog_argv';
{$ENDIF}

function sysParamStr(i: longint): string;
var
  args: PPCharArray;
  p: PCharArray;
  s: string;
  j: longint;
begin
  s := '';
  if (i >= 0) and (i <= paramcount) then
  begin
{$IFDEF FPC}
    args := PPCharArray(argv);
{$ELSE}
    args := pasProgArgv;
{$ENDIF}
    j := 0;
    {$R-}
    p := PCharArray(args^[i]);
    while p^[j] <> #0 do
    begin
      s := s + p^[j];
      j := j + 1;
    end;
    {$R+}
  end;
  sysParamStr := s;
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
  while p^[i] <> #0 do
  begin
    value := value + p^[i];
    i := i + 1;
  end;
  {$R+}
  sysGetEnv := true;
end;

{ The C string p. }
function fromC(p: PCharArray): string;
var
  s: string;
  i: longint;
begin
  s := '';
  i := 0;
  {$R-}
  while p^[i] <> #0 do
  begin
    s := s + p^[i];
    i := i + 1;
  end;
  {$R+}
  fromC := s;
end;

function sysIsTerminal(fd: longint): boolean;
begin
  sysIsTerminal := c_isatty(fd) <> 0;
end;

{$IFDEF P3_HOST_SHIM}
{$I pcsyshost.inc}
{$ELSE}
{$I pcsysposix.inc}
{$ENDIF}

function sysIsPathSep(c: char): boolean;
begin
{$IFDEF MSWINDOWS}
  sysIsPathSep := (c = '/') or (c = '\');
{$ELSE}
  sysIsPathSep := c = '/';
{$ENDIF}
end;

function sysLastPathSep(const path: string): longint;
  ensures (result >= 0) and (result <= length(path));
var
  i: longint;
begin
  i := length(path);
  while (i > 0) and not sysIsPathSep(path[i]) do
  begin
    invariant (i >= 0) and (i <= length(path));
    decreases i;
    i := i - 1;
  end;
  sysLastPathSep := i;
end;

function sysHostExecutable(const path: string): string;
{$IFDEF MSWINDOWS}
var
  n: longint;
begin
  n := length(path);
  sysHostExecutable := path + '.exe';
  if n >= 4 then
    if (path[n - 3] = '.') and ((path[n - 2] = 'e') or (path[n - 2] = 'E')) and
       ((path[n - 1] = 'x') or (path[n - 1] = 'X')) and
       ((path[n] = 'e') or (path[n] = 'E')) then
      sysHostExecutable := path;
end;
{$ELSE}
begin
  sysHostExecutable := path;
end;
{$ENDIF}

function sysIsAbsolutePath(const path: string): boolean;
begin
  sysIsAbsolutePath := (path <> '') and sysIsPathSep(path[1]);
{$IFDEF MSWINDOWS}
  if (length(path) >= 2) and (path[2] = ':') then
    sysIsAbsolutePath := true;
{$ENDIF}
end;

function sysRootedPath(const path: string): string;
begin
  sysRootedPath := path;
{$IFDEF MSWINDOWS}
  if (length(path) >= 3) and (path[1] = '/') and (path[3] = ':') then
    sysRootedPath := copy(path, 2, length(path));
{$ENDIF}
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
