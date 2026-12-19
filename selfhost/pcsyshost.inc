{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ pcsys.pas on Windows: running programs and asking about paths, through
  src/selfhost/HostSupport.cpp, which uses the LLVM functions the C++ p3
  uses. (Linux and macOS: pcsysposix.inc.) }

function hostExec(argv: pointer; inPath, outPath, errPath: pchar; timeoutSecs: longint;
                  timedOut: pointer): longint; cdecl; external name 'p3_host_exec';
function hostTempFile(suffix: pchar; buf: pchar; size: longint): longint; cdecl;
  external name 'p3_host_temp_file';
function hostRealPath(path: pchar; buf: pchar; size: longint): longint; cdecl;
  external name 'p3_host_real_path';
function hostFindProgram(name: pchar; buf: pchar; size: longint): longint; cdecl;
  external name 'p3_host_find_program';
function hostExecutablePath(buf: pchar; size: longint): longint; cdecl;
  external name 'p3_host_executable_path';
function hostCurrentDirectory(buf: pchar; size: longint): longint; cdecl;
  external name 'p3_host_current_directory';
function hostCanExecute(path: pchar): longint; cdecl; external name 'p3_host_can_execute';
procedure hostMakeDirectories(path: pchar); cdecl; external name 'p3_host_make_directories';
function hostIsSeekable(fd: longint): longint; cdecl; external name 'p3_host_is_seekable';
function hostStdinWait(ms: longint): longint; cdecl; external name 'p3_host_stdin_wait';
function hostStdinRead(buf: pointer; count: int64): int64; cdecl;
  external name 'p3_host_stdin_read';
function hostMinGWLibraries(executable: pchar; buf: pchar; size: longint): longint; cdecl;
  external name 'p3_host_mingw_libraries';
function hostLinkMinGW(obj: pchar; units: pointer; runtime: pchar; extra: pointer;
                       output, libs: pchar): longint; cdecl;
  external name 'p3_host_link_mingw';

{ A path of at most 32767 characters (Windows' limit); a longer one is not
  given. }
const
  hostPathSize = 32768;

type
  THostPath = array[0..32767] of char;

procedure sysMakeDirs(const path: string);
var
  cpath: string;
begin
  toC(path, cpath);
  hostMakeDirectories(@cpath[1]);
end;

function sysTempFile(const suffix: string): string;
var
  cs: string;
  buf: THostPath;
begin
  toC(suffix, cs);
  if hostTempFile(@cs[1], @buf[0], hostPathSize) < 0 then
    exit('');
  sysTempFile := fromC(PCharArray(@buf[0]));
end;

function sysRealPath(const path: string): string;
var
  cpath: string;
  buf: THostPath;
begin
  toC(path, cpath);
  if hostRealPath(@cpath[1], @buf[0], hostPathSize) < 0 then
    exit('');
  sysRealPath := fromC(PCharArray(@buf[0]));
end;

function sysIsExecutable(const path: string): boolean;
var
  cpath: string;
begin
  toC(path, cpath);
  sysIsExecutable := hostCanExecute(@cpath[1]) <> 0;
end;

function sysFindProgram(const name: string): string;
var
  cname: string;
  buf: THostPath;
begin
  toC(name, cname);
  if hostFindProgram(@cname[1], @buf[0], hostPathSize) < 0 then
    exit('');
  sysFindProgram := fromC(PCharArray(@buf[0]));
end;

function sysIsSeekable(fd: longint): boolean;
begin
  sysIsSeekable := hostIsSeekable(fd) <> 0;
end;

function sysGetCwd: string;
var
  buf: THostPath;
begin
  if hostCurrentDirectory(@buf[0], hostPathSize) < 0 then
    exit('');
  sysGetCwd := fromC(PCharArray(@buf[0]));
end;

function sysExecutablePath: string;
var
  buf: THostPath;
begin
  if hostExecutablePath(@buf[0], hostPathSize) < 0 then
    exit('');
  sysExecutablePath := fromC(PCharArray(@buf[0]));
end;

function sysExec(argv: PPCharArray; const inPath, outPath, errPath: string;
                 timeoutSecs: longint; var timedOut: boolean): longint;
var
  cin, cout, cerr: string;
  late, status: longint;
begin
  timedOut := false;
  toC(inPath, cin);
  toC(outPath, cout);
  toC(errPath, cerr);
  sysFlush;
  late := 0;
  status := hostExec(argv, @cin[1], @cout[1], @cerr[1], timeoutSecs, @late);
  timedOut := late <> 0;
  sysExec := status;
end;

{ Through two temporary files: the input, and what it writes. }
function sysExecFeedCapture(argv: PPCharArray; const inputText: string;
                            var capData: PCharArray; var capLen: int64): longint;
var
  inPath, outPath: string;
  timedOut, ok: boolean;
begin
  capData := nil;
  capLen := 0;
  inPath := sysTempFile('.in');
  outPath := sysTempFile('.out');
  if (inPath = '') or (outPath = '') then
    exit(-1);
  if length(inputText) > 0 then
    ok := sysWriteFile(inPath, PCharArray(@inputText[1]), length(inputText))
  else
    ok := sysWriteFile(inPath, nil, 0);
  if not ok then
    sysExecFeedCapture := -1
  else
  begin
    sysExecFeedCapture := sysExec(argv, inPath, outPath, '/dev/null', 0, timedOut);
    if not sysReadFile(outPath, capData, capLen) then
      capLen := 0;
  end;
  sysRemoveFile(inPath);
  sysRemoveFile(outPath);
end;

function sysMinGWLibraries(const executable: string): string;
var
  cexe: string;
  buf: THostPath;
begin
  toC(executable, cexe);
  if hostMinGWLibraries(@cexe[1], @buf[0], hostPathSize) < 0 then
    exit('');
  sysMinGWLibraries := fromC(PCharArray(@buf[0]));
end;

function sysLinkMinGW(const obj: string; units: PPCharArray; const runtime: string;
                      extra: PPCharArray; const output, libs: string): longint;
var
  cobj, cruntime, coutput, clibs: string;
begin
  toC(obj, cobj);
  toC(runtime, cruntime);
  toC(output, coutput);
  toC(libs, clibs);
  sysFlush;
  sysLinkMinGW := hostLinkMinGW(@cobj[1], units, @cruntime[1], extra, @coutput[1],
                                @clibs[1]);
end;

function sysStdinWait(ms: longint): boolean;
begin
  sysStdinWait := hostStdinWait(ms) <> 0;
end;

function sysStdinRead(buf: pointer; count: int64): int64;
begin
  sysStdinRead := hostStdinRead(buf, count);
end;

procedure sysHoldInterrupts;
begin
end;
