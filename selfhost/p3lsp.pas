{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
program p3lsp;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3-lsp of the self-hosted compiler: p3-lsp [--debounce-ms=N]
  [--default-mode=iso|tp|objfpc|delphi] [--compiler=PATH]. Speaks the Language
  Server Protocol on standard input and output (selfhost/pclsp.pas). }

uses pcsys, pcutil, pclsp;

function numberOf(const s: string): longint;
var
  i: longint;
  v: longint;
begin
  v := 0;
  for i := 1 to length(s) do
    if (s[i] >= '0') and (s[i] <= '9') and (v < 100000000) then
      v := v * 10 + (ord(s[i]) - ord('0'));
  numberOf := v;
end;

function dirOf(const path: string): string;
var
  i: longint;
begin
  i := sysLastPathSep(path);
  if i = 0 then
    dirOf := '.'
  else
    dirOf := copy(path, 1, i - 1);
end;

var
  opts: TLspOptions;
  i: longint;
  a, value, dumpFile, truncFile: string;
  truncStep: longint;
  code: longint;
  dirs: TPtrList;
begin
  sysInit;
  opts.debounceMs := 150;
  opts.defaultMode := 'objfpc';
  opts.compiler := '';
  dumpFile := '';
  truncFile := '';
  truncStep := 1;
  listInit(dirs);
  if not sysGetEnv('P3_LSP_COMPILER', opts.compiler) then
    opts.compiler := '';
  i := 1;
  while i <= paramcount do
  begin
    a := sysParamStr(i);
    i := i + 1;
    if (a = '--dump-index') and (i <= paramcount) then
    begin
      dumpFile := sysParamStr(i);
      i := i + 1;
    end
    else if (a = '--truncation-check') and (i <= paramcount) then
    begin
      truncFile := sysParamStr(i);
      i := i + 1;
    end
    else if copy(a, 1, 18) = '--truncation-step=' then
      truncStep := numberOf(copy(a, 19, length(a)))
    else if (a = '-I') and (i <= paramcount) then
    begin
      listAdd(dirs, intern(sysParamStr(i)));
      i := i + 1;
    end
    else if copy(a, 1, 14) = '--debounce-ms=' then
      opts.debounceMs := numberOf(copy(a, 15, length(a)))
    else if copy(a, 1, 15) = '--default-mode=' then
    begin
      value := copy(a, 16, length(a));
      if (value <> 'iso') and (value <> 'tp') and (value <> 'objfpc') and
         (value <> 'delphi') then
      begin
        sysWrite(sysErr, 'p3-lsp: unknown mode ''' + value + '''' + #10);
        sysExit(2);
      end;
      opts.defaultMode := value;
    end
    else if copy(a, 1, 11) = '--compiler=' then
      opts.compiler := copy(a, 12, length(a))
    else if (a = '--help') or (a = '-h') then
    begin
      sysWrite(sysOut, 'usage: p3-lsp [--debounce-ms=N] [--default-mode=iso|tp|objfpc|delphi]' + #10 +
                       'The p3 language server, on standard input and output.' + #10);
      sysExit(0);
    end
    else if a = '--stdio' then
      { (the editors' habit: stdio is the only transport) }
    else
    begin
      sysWrite(sysErr, 'p3-lsp: unknown option ''' + a + '''' + #10);
      sysExit(2);
    end;
  end;
  if opts.compiler = '' then
    opts.compiler := dirOf(sysParamStr(0)) + '/p3';
  if truncFile <> '' then
    code := lspTruncationCheck(opts, truncFile, truncStep, dirs)
  else if dumpFile <> '' then
    code := lspDumpIndex(opts, dumpFile, dirs)
  else
    code := lspRun(opts);
  sysFlush;
  sysExit(code);
end.
