{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcprofile;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3 profile [--profiler=samply|perf] [--save=FILE] [options] [file]
  [-- args]: builds the program for profiling and runs it under a sampling
  profiler. A port of src/driver/Profile.cpp, with the same output. The build
  is this compiler itself, with the hidden --profile-build=<file>, which
  writes the program's path to the file. }

interface

uses pcsys, pcutil;

{ Runs p3 profile and exits. word: which of the arguments is "profile" (the
  ones before it go to the build). }
procedure runProfile(word: longint; const hostTriple: string);

implementation

procedure profileUsage(f: pointer);
begin
  sysWrite(f, 'usage: p3 profile [--profiler=samply|perf] [--save=FILE] [options] ' +
    '[file] [-- args]' + #10 +
    '       p3 profile --bench=NAME [--time=SECONDS] [options] [file|dir]...' + #10 +
    '  Builds the program (the project''s "main" without a file) as <program>.profile,' + #10 +
    '  with -g, --fno-omit-frame-pointer and -O2 unless a level is given, and runs it' + #10 +
    '  under a profiler: samply, or on Linux perf when samply is not installed.' + #10 +
    '  --profiler=samply|perf  the profiler to use' + #10 +
    '  --save=FILE             record to FILE and open nothing' + #10 +
    '  --bench=NAME            profile one benchmark of p3 bench, run for' + #10 +
    '  --time=SECONDS          that long (5)' + #10 +
    '  options                 the compiler''s (--task=<name>, -O3, -d NAME, ...)' + #10 +
    '  -- args                 the program''s arguments' + #10);
end;

procedure finish(status: longint);
begin
  sysFlush;
  sysExit(status);
end;

procedure profileError(const msg: string);
begin
  sysWrite(sysErr, 'p3: error: ' + msg + #10);
end;

procedure fail(const msg: string);
begin
  profileError(msg);
  finish(1);
end;

{ The profiler's program: what envName names, else name on the PATH; ''. }
function findProfiler(const envName, name: string): string;
var
  value: string;
begin
  if sysGetEnv(envName, value) and (value <> '') then
  begin
    if not sysIsExecutable(value) then
      fail(envName + ' names ''' + value + ''', which is not an executable file');
    findProfiler := value;
  end
  else
    findProfiler := sysFindProgram(name);
end;

function run(const args: TPtrList): longint;
var
  timedOut: boolean;
  status: longint;
begin
  sysFlush;
  status := execArgs(args, '', '', '', 0, timedOut);
  if status < 0 then
    status := 1;
  run := status;
end;

function hasData(const path: string): boolean;
var
  data: PCharArray;
  len: int64;
begin
  hasData := sysReadFile(path, data, len) and (len > 0);
end;

{ Digits and points, with a digit above 0. }
function isSeconds(const s: string): boolean;
var
  i: longint;
  some, other: boolean;
begin
  some := false;
  other := false;
  for i := 1 to length(s) do
    if s[i] in ['1'..'9'] then
      some := true
    else if not (s[i] in ['0', '.']) then
      other := true;
  isSeconds := some and not other;
end;

procedure runProfile(word: longint; const hostTriple: string);
var
  i, status, report: longint;
  a, profiler, save, bench, time, samply, perf, value, resultFile, path,
    programName: string;
  build, programArgs, command: TPtrList;
  isLinux: boolean;
  data: PCharArray;
  len, k: int64;

  procedure addProgram;
  var
    j: longint;
  begin
    argAdd(command, programName);
    for j := 0 to programArgs.count - 1 do
      listAdd(command, listGet(programArgs, j));
  end;

begin
  profiler := '';
  save := '';
  bench := '';
  time := '';
  listInit(build);
  listInit(programArgs);
  i := word + 1;
  while i <= paramcount do
  begin
    a := sysParamStr(i);
    if a = '--' then
    begin
      while i < paramcount do
      begin
        i := i + 1;
        argAdd(programArgs, sysParamStr(i));
      end;
    end
    else if (a = '-h') or (a = '--help') then
    begin
      profileUsage(sysOut);
      finish(0);
    end
    else if copy(a, 1, 11) = '--profiler=' then
      profiler := copy(a, 12, length(a))
    else if copy(a, 1, 7) = '--save=' then
      save := copy(a, 8, length(a))
    else if copy(a, 1, 8) = '--bench=' then
      bench := copy(a, 9, length(a))
    else if copy(a, 1, 7) = '--time=' then
      time := copy(a, 8, length(a))
    else if (a = '--profiler') or (a = '--save') then
    begin
      if i = paramcount then
        fail('''' + a + ''' requires a value');
      i := i + 1;
      if a = '--save' then
        save := sysParamStr(i)
      else
        profiler := sysParamStr(i);
    end
    else
      argAdd(build, a);
    i := i + 1;
  end;
  if (profiler <> '') and (profiler <> 'samply') and (profiler <> 'perf') then
    fail('--profiler takes ''samply'' or ''perf'', not ''' + profiler + '''');

  if bench = '' then
  begin
    if time <> '' then
      fail('--time needs --bench=NAME');
  end
  else
  begin
    if programArgs.count > 0 then
      fail('p3 profile --bench takes no program arguments');
    for i := 1 to word - 1 do
      if copy(sysParamStr(i), 1, 7) = '--task=' then
        fail('p3 profile --bench takes no task');
    for i := 1 to paramcount do
      if (i < word) and (sysParamStr(i) = 'task') then
        fail('p3 profile --bench takes no task');
    if time = '' then
      time := '5'
    else if not isSeconds(time) then
      fail('--time needs a number of seconds, up to 3600');
    argAdd(programArgs, '--time=' + time);
    argAdd(programArgs, '--count=1');
  end;

  { The profiler first: no build for nothing. }
  isLinux := pos('linux', hostTriple) > 0;
  samply := '';
  perf := '';
  if profiler <> 'perf' then
  begin
    samply := findProfiler('P3_SAMPLY', 'samply');
    if (samply = '') and (profiler = 'samply') then
      fail('samply is not installed, or not on the PATH (https://github.com/mstange/samply)');
  end;
  if samply = '' then
  begin
    if isLinux or (sysGetEnv('P3_PERF', value) and (value <> '')) then
      perf := findProfiler('P3_PERF', 'perf')
    else if profiler = 'perf' then
      fail('perf is for Linux only');
    if (perf = '') and (profiler = 'perf') then
      fail('perf is not installed, or not on the PATH');
    if perf = '' then
    begin
      a := 'no profiler found: install samply (https://github.com/mstange/samply)';
      if isLinux then
        a := a + ' or perf';
      fail(a);
    end;
  end;

  resultFile := sysTempFile('.txt');
  if resultFile = '' then
    fail('cannot create a temporary file');
  listInit(command);
  argAdd(command, sysHostExecutable(sysParamStr(0)));
  if bench = '' then
    argAdd(command, '--profile-build=' + resultFile);
  for i := 1 to word - 1 do
    argAdd(command, sysParamStr(i));
  if bench <> '' then { p3 bench builds the benchmark's program }
  begin
    argAdd(command, 'bench');
    argAdd(command, '--profile-build=' + resultFile);
    argAdd(command, '--filter=' + bench);
  end;
  for i := 0 to build.count - 1 do
    listAdd(command, listGet(build, i));
  status := run(command);
  programName := '';
  if sysReadFile(resultFile, data, len) then
  begin
    k := 0;
    while k < len do
    begin
      {$R-}
      programName := programName + data^[k];
      {$R+}
      k := k + 1;
    end;
  end;
  sysRemoveFile(resultFile);
  if status <> 0 then
    finish(status);
  if programName = '' then { (--help, --version) }
    finish(0);
  if (pos('/', programName) = 0) and (pos('\', programName) = 0) then
    programName := './' + programName;

  if samply <> '' then
    a := 'samply'
  else
    a := 'perf';
  sysWrite(sysErr, 'p3: profiling ' + programName + ' with ' + a + #10);
  { Ctrl-C goes to the program and the profiler, which then writes what it
    has: p3 waits for it }
  sysHoldInterrupts;

  listInit(command);
  if samply <> '' then
  begin
    argAdd(command, samply);
    argAdd(command, 'record');
    if save <> '' then
    begin
      argAdd(command, '--save-only');
      argAdd(command, '--unstable-presymbolicate');
      argAdd(command, '-o');
      argAdd(command, save);
    end;
    argAdd(command, '--');
    addProgram;
    status := run(command);
    if (save <> '') and hasData(save) then
      sysWrite(sysErr, 'p3: profile saved to ' + save + '; view it with: samply load ' +
                       save + #10);
    finish(status);
  end;

  if save = '' then
  begin
    path := programName + '.perf.data';
    sysRemoveFile(path);
  end
  else
    path := save;
  argAdd(command, perf);
  argAdd(command, 'record');
  argAdd(command, '-g');
  argAdd(command, '-o');
  argAdd(command, path);
  argAdd(command, '--');
  addProgram;
  status := run(command);
  if not hasData(path) then
  begin
    profileError('perf did not record; it may need: sudo sysctl kernel.perf_event_paranoid=1');
    if status = 0 then
      status := 1;
    finish(status);
  end;
  if save = '' then
  begin
    listInit(command);
    argAdd(command, perf);
    argAdd(command, 'report');
    argAdd(command, '-i');
    argAdd(command, path);
    argAdd(command, '--stdio');
    argAdd(command, '--no-children');
    argAdd(command, '-g');
    argAdd(command, 'none');
    argAdd(command, '--percent-limit');
    argAdd(command, '1');
    report := run(command);
    if report <> 0 then
      finish(report);
  end;
  sysWrite(sysErr, 'p3: recording saved to ' + path + '; browse it with: perf report -i ' +
                   path + #10);
  finish(status);
end;

end.
