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

{ Writes the --report-unsafe report (what the build relied on), in the given
  mode (verboseText or verboseJson); safe is 0, 1 or 2 for the --safe level. }
procedure printUnsafeReport(mode, safe: longint; rangeChecks, overflowChecks: boolean;
                            memTracking: longint);

{ Leaves out of the --report-unsafe report the files whose path starts with
  text, or has it after a slash (repeatable). }
procedure addReportExclude(const text: string);

{ s as a JSON string, with its quotes }
function jsonString(const s: string): string;

var
  { -felide-proved-checks is given: --report-unsafe counts what it did }
  reportElided: boolean;

implementation

type
  PReportMark = ^TReportMark;
  TReportMark = record
    kind: longint; { smk... }
    path: string;
    line, col: longint;
    detail: PName;   { its text }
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
    smkAsmBlock: markName := 'asm block';
  else
    markName := 'checked expression';
  end;
end;

{ The group of a kind: unsafe, unchecked, checked or asm. }
function markGroup(kind: longint): string;
begin
  case kind of
    smkUnsafeBlock, smkUnsafeExpr: markGroup := 'unsafe';
    smkUncheckedBlock, smkUncheckedExpr: markGroup := 'unchecked';
    smkAsmBlock: markGroup := 'asm';
  else
    markGroup := 'checked';
  end;
end;

function markIsBlock(kind: longint): boolean;
begin
  markIsBlock := (kind = smkUnsafeBlock) or (kind = smkUncheckedBlock) or
                 (kind = smkCheckedBlock) or (kind = smkAsmBlock);
end;

{ An asm block's mark, "routine|processor|syntax|registers", and "|whole" if
  it is the routine's body: part n of it (from 1), or ''. }
function asmPart(const text: string; n: longint): string;
var
  i, k: longint;
  rest: string;
begin
  rest := text;
  for i := 2 to n do
    if pos('|', rest) = 0 then
      rest := ''
    else
      rest := copy(rest, pos('|', rest) + 1, length(rest));
  k := pos('|', rest);
  if k > 0 then
    rest := copy(rest, 1, k - 1);
  asmPart := rest;
end;

{ The JSON reports' "form" of a mark }
function markForm(kind: longint; const detail: string): string;
begin
  if kind = smkAsmBlock then
    if asmPart(detail, 5) = 'whole' then
      exit('routine');
  if markIsBlock(kind) then
    markForm := 'block'
  else
    markForm := 'expression';
end;

{ Register n (from 1) of an asm block's mark; '' after the last. The first
  may be VOLATILE: those a call may change. }
function asmRegister(const text: string; n: longint): string;
var
  i, k: longint;
  rest: string;
begin
  rest := asmPart(text, 4) + ',';
  for i := 2 to n do
    rest := copy(rest, pos(',', rest) + 1, length(rest));
  k := pos(',', rest);
  if k = 0 then
    exit('');
  asmRegister := copy(rest, 1, k - 1);
end;

{ asm block in 'F': x86-64, AT&T, changes EAX and EBX }
function asmDetail(const text: string): string;
var
  s, r: string;
  i: longint;
begin
  s := asmPart(text, 1);
  if s = '' then
    s := 'the main code'
  else
    s := '''' + s + '''';
  if asmPart(text, 5) = 'whole' then
    s := 'asm routine ' + s + ': ' + asmPart(text, 2) + ', ' + asmPart(text, 3) +
         ', uses '
  else
    s := 'asm block in ' + s + ': ' + asmPart(text, 2) + ', ' + asmPart(text, 3) +
         ', changes ';
  if asmRegister(text, 1) = '' then
    exit(s + 'no registers');
  i := 1;
  r := asmRegister(text, i);
  while r <> '' do
  begin
    if i > 1 then
      if asmRegister(text, i + 1) = '' then
        s := s + ' and '
      else
        s := s + ', ';
    if r = 'VOLATILE' then
      s := s + 'the registers a call may change'
    else
      s := s + r;
    i := i + 1;
    r := asmRegister(text, i);
  end;
  asmDetail := s;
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

{ The group of a --report-unsafe entry: 1 unsafe, 2 unchecked, 3 escape,
  4 external, 5 range-off, 6 overflow-off, 7 pointermath-unchecked,
  8 memtracking-off, 9 asm, 10 checks-proved; 0 for a mark that is not one. }
function reliedGroup(kind: longint): longint;
begin
  case kind of
    smkUnsafeBlock, smkUnsafeExpr: reliedGroup := 1;
    smkUncheckedBlock, smkUncheckedExpr: reliedGroup := 2;
    smkEscape: reliedGroup := 3;
    smkExternal: reliedGroup := 4;
    smkRangeOff: reliedGroup := 5;
    smkOverflowOff: reliedGroup := 6;
    smkPointerMathUnchecked: reliedGroup := 7;
    smkMemTrackingOff: reliedGroup := 8;
    smkAsmBlock: reliedGroup := 9;
    smkChecksProved: reliedGroup := 10;
  else
    reliedGroup := 0;
  end;
end;

function reliedGroupName(g: longint): string;
begin
  case g of
    1: reliedGroupName := 'unsafe';
    2: reliedGroupName := 'unchecked';
    3: reliedGroupName := 'escape';
    4: reliedGroupName := 'external';
    5: reliedGroupName := 'range-off';
    6: reliedGroupName := 'overflow-off';
    7: reliedGroupName := 'pointermath-unchecked';
    9: reliedGroupName := 'asm';
    10: reliedGroupName := 'checks-proved';
  else
    reliedGroupName := 'memtracking-off';
  end;
end;

procedure printReport(mode, status: longint; millis: int64);
var
  names: TPtrList;     { of PName: the files, once each }
  marks: TPtrList;     { of PReportMark }
  fid, i, j, k, kind, line, col, totalLines, blocks, exprs: longint;
  loc: TLoc;
  name, txt: string;
  dup: boolean;
  m, t: PReportMark;
  groups: array[1..4] of string;
  counts: array[1..4] of longint;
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
    if (kind > smkCheckedExpr) and (kind <> smkAsmBlock) then
      continue; { (for --report-unsafe only) }
    smPresumed(loc, fid, line, col);
    if line = 0 then
      continue;
    m := PReportMark(arenaAlloc(sizeof(TReportMark)));
    m^.kind := kind;
    m^.path := smFileName(fid);
    m^.line := line;
    m^.col := col;
    m^.detail := intern(safetyMarkText(i));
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
  groups[4] := 'asm';
  for k := 1 to 4 do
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
      o := o + '{"column":' + intToStr(m^.col);
      txt := nameStr(m^.detail);
      if m^.kind = smkAsmBlock then
        o := o + ',"cpu":' + jsonString(asmPart(txt, 2));
      o := o + ',"file":' + jsonString(m^.path) + ',"form":"' + markForm(m^.kind, txt) + '"';
      o := o + ',"kind":' + jsonString(markGroup(m^.kind)) + ',"line":' +
           intToStr(m^.line);
      if m^.kind = smkAsmBlock then
      begin
        o := o + ',"registers":[';
        j := 1;
        while asmRegister(txt, j) <> '' do
        begin
          if j > 1 then
            o := o + ',';
          if asmRegister(txt, j) = 'VOLATILE' then
            o := o + '"volatile"'
          else
            o := o + jsonString(asmRegister(txt, j));
          j := j + 1;
        end;
        o := o + '],"routine":' + jsonString(asmPart(txt, 1)) + ',"syntax":' +
             jsonString(asmPart(txt, 3));
      end;
      o := o + '}';
    end;
    o := o + '],"seconds":' + secondsText(millis) + ',"status":' + intToStr(status) +
         ',"totals":{"asm":' + intToStr(counts[4]) + ',"checked":' + intToStr(counts[3]) + ',"errors":' +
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
  sysWrite(sysErr, 'p3: asm: ' + plural(counts[4], 'block', 'blocks') + #10);
  for i := 0 to marks.count - 1 do
  begin
    m := PReportMark(listGet(marks, i));
    if m^.kind = smkAsmBlock then
      sysWrite(sysErr, 'p3:   ' + m^.path + ':' + intToStr(m^.line) + ':' +
               intToStr(m^.col) + ': ' + asmDetail(nameStr(m^.detail)) + #10);
  end;
  sysWrite(sysErr, 'p3: time: ' + secondsText(millis) + ' s' + #10);
  sysFlush;
end;

{ The text of a --report-unsafe entry's kind. }
function reliedName(kind: longint): string;
begin
  case kind of
    smkExternal: reliedName := 'external declaration';
    smkRangeOff: reliedName := 'range checks off ({$R-})';
    smkOverflowOff: reliedName := 'overflow checks off ({$Q-})';
    smkPointerMathUnchecked: reliedName := 'unchecked pointer arithmetic ({$pointermath unchecked})';
    smkMemTrackingOff: reliedName := 'allocation tracking off ({$memtracking off})';
    smkChecksProved: reliedName := 'checks removed: proved';
  else
    reliedName := markName(kind);
  end;
end;

var
  reportExcludes: TPtrList; { of PName }
  reportExcludesReady: boolean;

procedure addReportExclude(const text: string);
begin
  if not reportExcludesReady then
  begin
    listInit(reportExcludes);
    reportExcludesReady := true;
  end;
  listAdd(reportExcludes, intern(text));
end;

{ Is the path left out by an --report-unsafe-exclude text? }
function reportExcluded(const fname: string): boolean;
var
  i: longint;
  x, path: string;

  { a backslash is a slash, for Windows paths }
  function slashes(const s: string): string;
  var
    j: longint;
    r: string;
  begin
    r := s;
    for j := 1 to length(r) do
      if r[j] = '\' then
        r[j] := '/';
    slashes := r;
  end;

begin
  reportExcluded := false;
  if not reportExcludesReady then
    exit;
  path := slashes(fname);
  for i := 0 to reportExcludes.count - 1 do
  begin
    x := slashes(nameStr(PName(listGet(reportExcludes, i))));
    if (x <> '') and ((copy(path, 1, length(x)) = x) or (pos('/' + x, path) > 0)) then
      reportExcluded := true;
  end;
end;

procedure printUnsafeReport(mode, safe: longint; rangeChecks, overflowChecks: boolean;
                            memTracking: longint);
var
  ents: TPtrList;      { of PReportMark }
  details: TPtrList;   { of PName: the text of each, same order as ents }
  dn: PName;
  i, j, k, kind, fid, line, col, n: longint;
  loc: TLoc;
  m, t: PReportMark;
  dup: boolean;
  txt, o, safeName: string;
  counts: array[1..10] of longint;
  groups: longint;
  trackName: string;

  function boolText(b: boolean): string;
  begin
    if b then
      boolText := 'true'
    else
      boolText := 'false';
  end;

  function onOff(b: boolean): string;
  begin
    if b then
      onOff := 'on'
    else
      onOff := 'off';
  end;

begin
  listInit(ents);
  listInit(details);
  for i := 0 to safetyMarkCount - 1 do
  begin
    safetyMark(i, kind, loc);
    if reliedGroup(kind) = 0 then
      continue;
    txt := safetyMarkText(i);
    { an external declaration is listed once, by its own mark }
    if (kind = smkEscape) and (copy(txt, 1, 9) = 'external ') then
      continue;
    smPresumed(loc, fid, line, col);
    if line = 0 then
      continue;
    if reportExcluded(smFileName(fid)) then
      continue;
    m := PReportMark(arenaAlloc(sizeof(TReportMark)));
    m^.kind := kind;
    m^.path := smFileName(fid);
    m^.line := line;
    m^.col := col;
    dup := false;
    for j := 0 to ents.count - 1 do
    begin
      t := PReportMark(listGet(ents, j));
      if (t^.path = m^.path) and (t^.line = m^.line) and (t^.col = m^.col) and
         (t^.kind = m^.kind) then
        dup := true;
    end;
    if dup then
      continue;
    if kind = smkAsmBlock then
      txt := asmDetail(txt);
    listAdd(ents, m);
    listAdd(details, intern(txt));
  end;
  { by place (insertion sort, the details moving with the entries) }
  for i := 1 to ents.count - 1 do
  begin
    m := PReportMark(listGet(ents, i));
    dn := PName(listGet(details, i));
    j := i - 1;
    while (j >= 0) and markBefore(m, PReportMark(listGet(ents, j))) do
    begin
      listSet(ents, j + 1, listGet(ents, j));
      listSet(details, j + 1, listGet(details, j));
      j := j - 1;
    end;
    listSet(ents, j + 1, m);
    listSet(details, j + 1, dn);
  end;
  groups := 9;
  if reportElided then
    groups := 10;
  for k := 1 to 10 do
    counts[k] := 0;
  for i := 0 to ents.count - 1 do
  begin
    k := reliedGroup(PReportMark(listGet(ents, i))^.kind);
    counts[k] := counts[k] + 1;
  end;
  if memTracking = 1 then
    trackName := 'on'
  else if memTracking = 2 then
    trackName := 'off'
  else
    trackName := 'auto';
  if safe = 0 then
    safeName := 'standard'
  else if safe = 1 then
    safeName := 'checked'
  else
    safeName := 'verified';

  if mode = verboseJson then
  begin
    o := '{"entries":[';
    for i := 0 to ents.count - 1 do
    begin
      m := PReportMark(listGet(ents, i));
      txt := nameStr(PName(listGet(details, i)));
      if i > 0 then
        o := o + ',';
      o := o + '{"column":' + intToStr(m^.col);
      if txt <> '' then
        o := o + ',"detail":' + jsonString(txt);
      o := o + ',"file":' + jsonString(m^.path);
      if copy(txt, 1, 12) = 'asm routine ' then
        o := o + ',"form":"routine"'
      else if markIsBlock(m^.kind) then
        o := o + ',"form":"block"'
      else if (m^.kind = smkUnsafeExpr) or (m^.kind = smkUncheckedExpr) then
        o := o + ',"form":"expression"';
      o := o + ',"kind":' + jsonString(reliedGroupName(reliedGroup(m^.kind))) +
           ',"line":' + intToStr(m^.line) + '}';
    end;
    o := o + '],"options":{"memtracking":"' + trackName + '","overflowChecks":' +
         boolText(overflowChecks) +
         ',"rangeChecks":' + boolText(rangeChecks) + ',"safe":"' + safeName +
         '"},"p3UnsafeReport":1,"totals":{"all":' + intToStr(ents.count) +
         ',"asm":' + intToStr(counts[9]);
    if reportElided then
      o := o + ',"checks-proved":' + intToStr(counts[10]);
    o := o + ',"escape":' + intToStr(counts[3]) + ',"external":' + intToStr(counts[4]) +
         ',"memtracking-off":' + intToStr(counts[8]) +
         ',"overflow-off":' + intToStr(counts[6]) + ',"pointermath-unchecked":' +
         intToStr(counts[7]) + ',"range-off":' +
         intToStr(counts[5]) + ',"unchecked":' + intToStr(counts[2]) +
         ',"unsafe":' + intToStr(counts[1]) + '}}';
    sysWrite(sysErr, o + #10);
    sysFlush;
    exit;
  end;

  n := ents.count;
  if n = 1 then
    o := ' entry'
  else
    o := ' entries';
  sysWrite(sysErr, 'p3: unsafe report: ' + intToStr(n) + o + ' (safe=' + safeName +
           ', range checks ' + onOff(rangeChecks) + ', overflow checks ' +
           onOff(overflowChecks) + ', memtracking ' + trackName + ')' + #10);
  for i := 0 to ents.count - 1 do
  begin
    m := PReportMark(listGet(ents, i));
    if (m^.kind = smkEscape) or (m^.kind = smkAsmBlock) then
      txt := nameStr(PName(listGet(details, i)))
    else
      txt := reliedName(m^.kind);
    if m^.kind = smkChecksProved then
      txt := txt + ' (' + nameStr(PName(listGet(details, i))) + ')';
    sysWrite(sysErr, 'p3:   ' + m^.path + ':' + intToStr(m^.line) + ':' +
             intToStr(m^.col) + ': ' + reliedGroupName(reliedGroup(m^.kind)) +
             ': ' + txt + #10);
  end;
  o := 'p3: totals:';
  for k := 1 to groups do
  begin
    o := o + ' ' + reliedGroupName(k) + ' ' + intToStr(counts[k]);
    if k < groups then
      o := o + ',';
  end;
  sysWrite(sysErr, o + #10);
  sysFlush;
end;

end.
