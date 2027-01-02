{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ Common POSIX / Unix system types, constants, and libc bindings for Linux
  and macOS (Free Pascal BaseUnix-style names).

  On Windows the types and constants are still declared so units that
  import baseunix inside platform guards can compile cleanly; the POSIX
  routines raise an exception if called on Windows. Needs --mode=objfpc. }
unit baseunix;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses baseunix_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

type
  cint = Integer;
  cuint = Cardinal;
  clong = Int64;
  csize_t = QWord;
  cssize_t = Int64;
  cchar = Char;
  pcchar = PAnsiChar;

  pid_t = Integer;
  uid_t = Cardinal;
  gid_t = Cardinal;
  mode_t = Cardinal;
  off_t = Int64;

const
  STDIN_FILENO = 0;
  STDOUT_FILENO = 1;
  STDERR_FILENO = 2;

  SEEK_SET = 0;
  SEEK_CUR = 1;
  SEEK_END = 2;

  O_RDONLY = 0;
  O_WRONLY = 1;
  O_RDWR = 2;
{$IFDEF DARWIN}
  O_APPEND = $0008;
  O_CREAT = $0200;
  O_TRUNC = $0400;
  O_EXCL = $0800;
  O_NONBLOCK = $0004;
{$ELSE}
  O_CREAT = $0040;
  O_EXCL = $0080;
  O_TRUNC = $0200;
  O_APPEND = $0400;
  O_NONBLOCK = $0800;
{$ENDIF}

  S_IRWXU = $01C0;
  S_IRUSR = $0100;
  S_IWUSR = $0080;
  S_IXUSR = $0040;
  S_IRWXG = $0038;
  S_IRGRP = $0020;
  S_IWGRP = $0010;
  S_IXGRP = $0008;
  S_IRWXO = $0007;
  S_IROTH = $0004;
  S_IWOTH = $0002;
  S_IXOTH = $0001;

  F_OK = 0;
  X_OK = 1;
  W_OK = 2;
  R_OK = 4;

  SIGHUP = 1;
  SIGINT = 2;
  SIGQUIT = 3;
  SIGKILL = 9;
  SIGTERM = 15;

  ESysEPERM = 1;
  ESysENOENT = 2;
  ESysEINTR = 4;
  ESysEIO = 5;
  ESysEACCES = 13;
  ESysEEXIST = 17;
{$IFDEF DARWIN}
  ESysEAGAIN = 35;
{$ELSE}
  ESysEAGAIN = 11;
{$ENDIF}

function fpgetpid: pid_t;
function fpgetppid: pid_t;
function fpgetuid: uid_t;
function fpgeteuid: uid_t;
function fpgetgid: gid_t;
function fpgetegid: gid_t;

function fpopen(path: pcchar; flags: cint; mode: mode_t = 0): cint;
function fpclose(fd: cint): cint;
function fpread(fd: cint; buf: Pointer; nbytes: csize_t): cssize_t;
function fpwrite(fd: cint; buf: Pointer; nbytes: csize_t): cssize_t;
function fplseek(fd: cint; offset: off_t; whence: cint): off_t;
function fpunlink(path: pcchar): cint;
function fpmkdir(path: pcchar; mode: mode_t): cint;
function fprmdir(path: pcchar): cint;
function fpchmod(path: pcchar; mode: mode_t): cint;
function fpaccess(path: pcchar; mode: cint): cint;
function fpisatty(fd: cint): cint;
function fpkill(pid: pid_t; sig: cint): cint;
function fpsleep(seconds: cuint): cuint;
function fpusleep(usec: cuint): cint;
function fpgetenv(name: pcchar): pcchar;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

{$IFNDEF MSWINDOWS}
function c_getpid: pid_t; cdecl; external name 'getpid';
function c_getppid: pid_t; cdecl; external name 'getppid';
function c_getuid: uid_t; cdecl; external name 'getuid';
function c_geteuid: uid_t; cdecl; external name 'geteuid';
function c_getgid: gid_t; cdecl; external name 'getgid';
function c_getegid: gid_t; cdecl; external name 'getegid';
function c_open(path: pcchar; flags: cint; mode: mode_t): cint; cdecl; external name 'open';
function c_close(fd: cint): cint; cdecl; external name 'close';
function c_read(fd: cint; buf: Pointer; nbytes: csize_t): cssize_t; cdecl; external name 'read';
function c_write(fd: cint; buf: Pointer; nbytes: csize_t): cssize_t; cdecl; external name 'write';
function c_lseek(fd: cint; offset: off_t; whence: cint): off_t; cdecl; external name 'lseek';
function c_unlink(path: pcchar): cint; cdecl; external name 'unlink';
function c_mkdir(path: pcchar; mode: mode_t): cint; cdecl; external name 'mkdir';
function c_rmdir(path: pcchar): cint; cdecl; external name 'rmdir';
function c_chmod(path: pcchar; mode: mode_t): cint; cdecl; external name 'chmod';
function c_access(path: pcchar; mode: cint): cint; cdecl; external name 'access';
function c_isatty(fd: cint): cint; cdecl; external name 'isatty';
function c_kill(pid: pid_t; sig: cint): cint; cdecl; external name 'kill';
function c_sleep(seconds: cuint): cuint; cdecl; external name 'sleep';
function c_usleep(usec: cuint): cint; cdecl; external name 'usleep';
function c_getenv(name: pcchar): pcchar; cdecl; external name 'getenv';

function fpgetpid: pid_t; begin unsafe Result := c_getpid; end; end;
function fpgetppid: pid_t; begin unsafe Result := c_getppid; end; end;
function fpgetuid: uid_t; begin unsafe Result := c_getuid; end; end;
function fpgeteuid: uid_t; begin unsafe Result := c_geteuid; end; end;
function fpgetgid: gid_t; begin unsafe Result := c_getgid; end; end;
function fpgetegid: gid_t; begin unsafe Result := c_getegid; end; end;
function fpopen(path: pcchar; flags: cint; mode: mode_t): cint; begin unsafe Result := c_open(path, flags, mode); end; end;
function fpclose(fd: cint): cint; begin unsafe Result := c_close(fd); end; end;
function fpread(fd: cint; buf: Pointer; nbytes: csize_t): cssize_t; begin unsafe Result := c_read(fd, buf, nbytes); end; end;
function fpwrite(fd: cint; buf: Pointer; nbytes: csize_t): cssize_t; begin unsafe Result := c_write(fd, buf, nbytes); end; end;
function fplseek(fd: cint; offset: off_t; whence: cint): off_t; begin unsafe Result := c_lseek(fd, offset, whence); end; end;
function fpunlink(path: pcchar): cint; begin unsafe Result := c_unlink(path); end; end;
function fpmkdir(path: pcchar; mode: mode_t): cint; begin unsafe Result := c_mkdir(path, mode); end; end;
function fprmdir(path: pcchar): cint; begin unsafe Result := c_rmdir(path); end; end;
function fpchmod(path: pcchar; mode: mode_t): cint; begin unsafe Result := c_chmod(path, mode); end; end;
function fpaccess(path: pcchar; mode: cint): cint; begin unsafe Result := c_access(path, mode); end; end;
function fpisatty(fd: cint): cint; begin unsafe Result := c_isatty(fd); end; end;
function fpkill(pid: pid_t; sig: cint): cint; begin unsafe Result := c_kill(pid, sig); end; end;
function fpsleep(seconds: cuint): cuint; begin unsafe Result := c_sleep(seconds); end; end;
function fpusleep(usec: cuint): cint; begin unsafe Result := c_usleep(usec); end; end;
function fpgetenv(name: pcchar): pcchar; begin unsafe Result := c_getenv(name); end; end;
{$ELSE}
procedure UnixOnlyError;
begin
  raise Exception.Create('baseunix is not supported on Windows');
end;

function fpgetpid: pid_t; begin UnixOnlyError; Result := -1; end;
function fpgetppid: pid_t; begin UnixOnlyError; Result := -1; end;
function fpgetuid: uid_t; begin UnixOnlyError; Result := 0; end;
function fpgeteuid: uid_t; begin UnixOnlyError; Result := 0; end;
function fpgetgid: gid_t; begin UnixOnlyError; Result := 0; end;
function fpgetegid: gid_t; begin UnixOnlyError; Result := 0; end;
function fpopen(path: pcchar; flags: cint; mode: mode_t): cint; begin UnixOnlyError; Result := -1; end;
function fpclose(fd: cint): cint; begin UnixOnlyError; Result := -1; end;
function fpread(fd: cint; buf: Pointer; nbytes: csize_t): cssize_t; begin UnixOnlyError; Result := -1; end;
function fpwrite(fd: cint; buf: Pointer; nbytes: csize_t): cssize_t; begin UnixOnlyError; Result := -1; end;
function fplseek(fd: cint; offset: off_t; whence: cint): off_t; begin UnixOnlyError; Result := -1; end;
function fpunlink(path: pcchar): cint; begin UnixOnlyError; Result := -1; end;
function fpmkdir(path: pcchar; mode: mode_t): cint; begin UnixOnlyError; Result := -1; end;
function fprmdir(path: pcchar): cint; begin UnixOnlyError; Result := -1; end;
function fpchmod(path: pcchar; mode: mode_t): cint; begin UnixOnlyError; Result := -1; end;
function fpaccess(path: pcchar; mode: cint): cint; begin UnixOnlyError; Result := -1; end;
function fpisatty(fd: cint): cint; begin UnixOnlyError; Result := 0; end;
function fpkill(pid: pid_t; sig: cint): cint; begin UnixOnlyError; Result := -1; end;
function fpsleep(seconds: cuint): cuint; begin UnixOnlyError; Result := 0; end;
function fpusleep(usec: cuint): cint; begin UnixOnlyError; Result := -1; end;
function fpgetenv(name: pcchar): pcchar; begin UnixOnlyError; Result := nil; end;
{$ENDIF}

{$ENDIF}

end.
