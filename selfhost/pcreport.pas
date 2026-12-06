{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcreport;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3 --verbose: a report of the compilation on the standard error, as text or
  as one line of JSON: the files read and their lines, the warnings and
  errors, and where the program has unsafe, unchecked and checked blocks and
  expressions. A port of Driver::printVerbose (src/driver/Driver.cpp), which
  writes the same. }

interface

uses pcsys, pcutil, pcdiag, pclex;

const
  verboseOff = 0;
  verboseText = 1;
  verboseJson = 2;

{ Writes the report of a compilation that ended with status, in the given
  mode (verboseText or verboseJson), after millis milliseconds. }
procedure printReport(mode, status: longint; millis: int64);

{ s as a JSON string, with its quotes }
function jsonString(const s: string): string;

implementation

type
  PReportMark = ^TReportMark;
  TReportMark = record
    kind: longint; { smk... }
    path: string;
    line, col: longint;
  end;

function endsWith(const s, suffix: string): boolean;
begin
  endsWith := (length(s) >= length(suffix)) and
              (copy(s, length(s) - length(suffix) + 1, length(suffix)) = suffix);
end;

function countLines(p: PCharArray; len: int64): longint;
var
  i: int64;
  n: longint;
begin
  n := 0;
  if len = 0 then
  begin
    countLines := 0;
    exit;
  end;
  for i := 0 to len - 1 do
  begin
{$R-}
    if p^[i] = #10 then
      n := n + 1;
{$R+}
  end;
  if p^[len - 1] <> #10 then
    n := n + 1;
  countLines := n;
end;

function markName(kind: longint): string;
begin
  case kind of
    smkUnsafeBlock: markName := 'unsafe block';
    smkUnsafeExpr: markName := 'unsafe expression';
    smkUncheckedBlock: markName := 'unchecked block';
    smkUncheckedExpr: markName := 'unchecked expression';
    smkCheckedBlock: markName := 'checked block';
  else
    markName := 'checked expression';
  end;
end;

{ The group of a kind: unsafe, unchecked or checked. }
function markGroup(kind: longint): string;
begin
  case kind of
    smkUnsafeBlock, smkUnsafeExpr: markGroup := 'unsafe';
    smkUncheckedBlock, smkUncheckedExpr: markGroup := 'unchecked';
  else
    markGroup := 'checked';
  end;
end;

function markIsBlock(kind: longint): boolean;
begin
  markIsBlock := (kind = smkUnsafeBlock) or (kind = smkUncheckedBlock) or
                 (kind = smkCheckedBlock);
end;

{ Is mark a before mark b: by file, line, column and kind? }
function markBefore(a, b: PReportMark): boolean;
begin
  if a^.path <> b^.path then
    markBefore := a^.path < b^.path
  else if a^.line <> b^.line then
    markBefore := a^.line < b^.line
  else if a^.col <> b^.col then
    markBefore := a^.col < b^.col
  else
    markBefore := a^.kind < b^.kind;
end;

function plural(n: longint; const one, many: string): string;
begin
  if n = 1 then
    plural := intToStr(n) + ' ' + one
  else
    plural := intToStr(n) + ' ' + many;
end;

{ A JSON string, as LLVM writes one. }
function jsonString(const s: string): string;
const
  hex = '0123456789abcdef';
var
  i: longint;
  c: char;
  r: string;
begin
  r := '"';
  for i := 1 to length(s) do
  begin
    c := s[i];
    if c = '"' then
      r := r + '\"'
    else if c = '\' then
      r := r + '\\'
    else if c = #10 then
      r := r + '\n'
    else if c = #13 then
      r := r + '\r'
    else if c = #9 then
      r := r + '\t'
    else if c = #8 then
      r := r + '\b'
    else if c = #12 then
      r := r + '\f'
    else if ord(c) < 32 then
      r := r + '\u00' + hex[ord(c) div 16 + 1] + hex[ord(c) mod 16 + 1]
    else
      r := r + c;
  end;
  jsonString := r + '"';
end;

{ Seconds with three decimals, from milliseconds. }
function secondsText(millis: int64): string;
var
  frac: string;
begin
  frac := intToStr(millis mod 1000);
  while length(frac) < 3 do
    frac := '0' + frac;
  secondsText := intToStr(millis div 1000) + '.' + frac;
end;

procedure printReport(mode, status: longint; millis: int64);
var
  names: TPtrList;     { of PName: the files, once each }
  marks: TPtrList;     { of PReportMark }
  fid, i, j, k, kind, line, col, totalLines, blocks, exprs: longint;
  loc: TLoc;
  name: string;
  dup: boolean;
  m, t: PReportMark;
  groups: array[1..3] of string;
  counts: array[1..3] of longint;
  lineCounts: array[1..100000] of longint;
  o: string;

  function groupCount(const group: string; wantBlocks: boolean): longint;
  var
    n, q: longint;
  begin
    n := 0;
    for q := 0 to marks.count - 1 do
      if (markGroup(PReportMark(listGet(marks, q))^.kind) = group) and
         (markIsBlock(PReportMark(listGet(marks, q))^.kind) = wantBlocks) then
        n := n + 1;
    groupCount := n;
  end;

begin
  { the files read (once each; the project file is not source) }
  listInit(names);
  totalLines := 0;
  for fid := 1 to smNumFiles do
  begin
    name := smFileName(fid);
    if (name = '') or endsWith(name, '.json') then
      continue;
    dup := false;
    for i := 0 to names.count - 1 do
      if nameStr(PName(listGet(names, i))) = name then
        dup := true;
    if dup then
      continue;
    listAdd(names, intern(name));
    lineCounts[names.count] := countLines(smFileData(fid), smFileLen(fid));
    totalLines := totalLines + lineCounts[names.count];
  end;
  { the safety marks, once each, by place }
  listInit(marks);
  for i := 0 to safetyMarkCount - 1 do
  begin
    safetyMark(i, kind, loc);
    smPresumed(loc, fid, line, col);
    if line = 0 then
      continue;
    m := PReportMark(arenaAlloc(sizeof(TReportMark)));
    m^.kind := kind;
    m^.path := smFileName(fid);
    m^.line := line;
    m^.col := col;
    { the same place and kind again (a unit parsed twice) }
    dup := false;
    for j := 0 to marks.count - 1 do
    begin
      t := PReportMark(listGet(marks, j));
      if (t^.path = m^.path) and (t^.line = m^.line) and (t^.col = m^.col) and
         (t^.kind = m^.kind) then
        dup := true;
    end;
    if not dup then
      listAdd(marks, m);
  end;
  for i := 1 to marks.count - 1 do
  begin
    m := PReportMark(listGet(marks, i));
    j := i - 1;
    while (j >= 0) and markBefore(m, PReportMark(listGet(marks, j))) do
    begin
      listSet(marks, j + 1, listGet(marks, j));
      j := j - 1;
    end;
    listSet(marks, j + 1, m);
  end;
  groups[1] := 'unsafe';
  groups[2] := 'unchecked';
  groups[3] := 'checked';
  for k := 1 to 3 do
    counts[k] := groupCount(groups[k], true) + groupCount(groups[k], false);

  if mode = verboseJson then
  begin
    o := '{"files":[';
    for i := 0 to names.count - 1 do
    begin
      if i > 0 then
        o := o + ',';
      o := o + '{"lines":' + intToStr(lineCounts[i + 1]) + ',"path":' +
           jsonString(nameStr(PName(listGet(names, i)))) + '}';
    end;
    o := o + '],"p3Report":1,"safety":[';
    for i := 0 to marks.count - 1 do
    begin
      m := PReportMark(listGet(marks, i));
      if i > 0 then
        o := o + ',';
      o := o + '{"column":' + intToStr(m^.col) + ',"file":' + jsonString(m^.path) +
           ',"form":';
      if markIsBlock(m^.kind) then
        o := o + '"block"'
      else
        o := o + '"expression"';
      o := o + ',"kind":' + jsonString(markGroup(m^.kind)) + ',"line":' +
           intToStr(m^.line) + '}';
    end;
    o := o + '],"seconds":' + secondsText(millis) + ',"status":' + intToStr(status) +
         ',"totals":{"checked":' + intToStr(counts[3]) + ',"errors":' +
         intToStr(diagNumErrors) + ',"files":' + intToStr(names.count) +
         ',"lines":' + intToStr(totalLines) + ',"unchecked":' + intToStr(counts[2]) +
         ',"unsafe":' + intToStr(counts[1]) + ',"warnings":' +
         intToStr(diagNumWarnings) + '}}';
    sysWrite(sysErr, o + #10);
    sysFlush;
    exit;
  end;

  if status = 0 then
    o := 'ok'
  else
    o := 'failed';
  sysWrite(sysErr, 'p3: report: ' + o + ', ' + plural(names.count, 'file', 'files') +
           ', ' + plural(totalLines, 'line', 'lines') + ', ' +
           plural(diagNumWarnings, 'warning', 'warnings') + ', ' +
           plural(diagNumErrors, 'error', 'errors') + #10);
  for i := 0 to names.count - 1 do
    sysWrite(sysErr, 'p3:   ' + nameStr(PName(listGet(names, i))) + ': ' +
             plural(lineCounts[i + 1], 'line', 'lines') + #10);
  for k := 1 to 3 do
  begin
    blocks := groupCount(groups[k], true);
    exprs := groupCount(groups[k], false);
    sysWrite(sysErr, 'p3: ' + groups[k] + ': ' + plural(blocks, 'block', 'blocks') +
             ', ' + plural(exprs, 'expression', 'expressions') + #10);
    for i := 0 to marks.count - 1 do
    begin
      m := PReportMark(listGet(marks, i));
      if markGroup(m^.kind) = groups[k] then
        sysWrite(sysErr, 'p3:   ' + m^.path + ':' + intToStr(m^.line) + ':' +
                 intToStr(m^.col) + ': ' + markName(m^.kind) + #10);
    end;
  end;
  sysWrite(sysErr, 'p3: time: ' + secondsText(millis) + ' s' + #10);
  sysFlush;
end;

end.
