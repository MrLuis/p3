{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcanalysis;
{$H+} { strings of any length (DIALECT.md section 2) }
{ The analysis of the language server, in the compiler's own process: p3
  --lsp-analyze reads a request from standard input, checks the file the way
  p3 --check does over the editor's unsaved text, and writes the diagnostics
  as JSON on standard output. The server (pclsp.pas) runs it as a child
  process: the front end keeps its state in unit-level variables, so a
  process analyses once, and a crash costs only that analysis. The
  counterpart of src/lsp/Analysis.cpp.

  Request: a JSON object with "encoding" ("utf-8" or "utf-16") and "overlay"
  (the text of each open file, by its path).
  Reply: a JSON object with "index" (the symbol index, when the file parsed)
  and "diagnostics", a list of objects with "begin" and
  "end" (each a "line" and "character"), "message", "path" ("" for none) and
  "severity". }

interface

uses pcsys, pcutil, pcjson, pcdiag, pcast, pcpos, pcproject, pcindex, pccomplete, pcsplice;

{ Reads the request from standard input and installs its overlay and the
  diagnostics collector; false (after saying why on standard error) if the
  request is not valid. }
function analysisBegin: boolean;

{ Records the symbol index of the checked root (a program or a unit) and the
  units it uses, to be written with the diagnostics. }
procedure analysisIndex(root: PDecl; const units: TPtrList; const unitDirs: TPtrList);

{ Adds to the reply what the analysis of root read, for the server to keep it
  while that is unchanged: "inputs" (the files, with their contents' hashes;
  0: not there) and "dirs" (the directories searched, with the hashes of
  their sources' names). }
procedure analysisInputs(const root: string; const unitDirs: TPtrList);

{ Writes the collected diagnostics to standard output. }
procedure analysisEnd;

implementation

type
  TOverlayEntry = record
    text: string;
  end;
  POverlayEntry = ^TOverlayEntry;

var
  overlay: TIntMap;  { by the id of the absolute path's name: POverlayEntry }
  utf16: boolean;
  found: PJVal;      { the array of diagnostics }
  indexJson: PJVal;  { the symbol index, or nil }
  inputsJson, dirsJson: PJVal; { analysisInputs', or nil }
  question: PJVal;   { "completion" of the request, or nil }
  answer: PJVal;     { its answer }

function overlayText(const path: string; var data: PCharArray; var len: int64): boolean;
var
  e: POverlayEntry;
  i: longint;
begin
  overlayText := false;
  e := POverlayEntry(mapGet(overlay, intern(absolutePath(path))^.id));
  if e = nil then
    exit;
  len := length(e^.text);
  data := PCharArray(arenaAlloc(len + 1));
  for i := 1 to length(e^.text) do
    data^[i - 1] := e^.text[i];
  data^[len] := #0;
  overlayText := true;
end;

function isWordChar(c: char): boolean;
begin
  isWordChar := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
                ((c >= '0') and (c <= '9')) or (c = '_');
end;

function hasLineBreak(text: PCharArray; b, e: int64): boolean;
begin
  hasLineBreak := false;
  while b < e do
  begin
    if text^[b] = #10 then
      exit(true);
    b := b + 1;
  end;
end;

function severityOf(sev: TSeverity): longint;
begin
  case sev of
    sevWarning: severityOf := 2;
    sevNote, sevRemark: severityOf := 3;
  else
    severityOf := 1;
  end;
end;

function positionObject(p: TPosition): PJVal;
var
  o: PJVal;
begin
  o := jObj;
  jSet(o, 'line', jInt(p.line));
  jSet(o, 'character', jInt(p.character));
  positionObject := o;
end;

{ an offset range of file fid: the diagnostic's own range, widened by the
  ranges on its line (x := 'a': the whole assignment, not its ':=') }
procedure sinkDiagnostic(sev: TSeverity; loc: TLoc; const msg: string; r1, r2: TRange);
var
  d: PJVal;
  fid: longint;
  text: PCharArray;
  n, base, b, e, lb, le, rb, re, lo, hi: int64;
  rr: TRange;
  k: longint;
  spliceText: string;
begin
  d := jObj;
  jSet(d, 'message', jStr(msg));
  jSet(d, 'severity', jInt(severityOf(sev)));
  fid := smFileOf(loc);
  if fid = 0 then
  begin
    { no location: the root's first line (the server places it) }
    jSet(d, 'path', jStr(''));
    jSet(d, 'begin', positionObject(positionAt(nil, 0, 0, utf16)));
    jSet(d, 'end', positionObject(positionAt(nil, 0, 0, utf16)));
    jAdd(found, d);
    exit;
  end;
  text := smFileData(fid);
  n := smFileLen(fid);
  base := smFileStart(fid);
  b := loc - base;
  e := b;
  lb := b;
  le := b;
  for k := 1 to 2 do
  begin
    if k = 1 then
      rr := r1
    else
      rr := r2;
    if (rr.b <> 0) and (smFileOf(rr.b) = fid) and (smFileOf(rr.e) = fid) then
    begin
      rb := rr.b - base;
      re := rr.e - base;
      lo := lb;
      hi := le;
      if rb < lo then
        lo := rb;
      if re > hi then
        hi := re;
      if (re >= rb) and not hasLineBreak(text, lo, hi) then
      begin
        lb := lo;
        le := hi;
      end;
    end;
  end;
  if le > lb then
  begin
    b := lb;
    e := le;
  end
  else
  begin
    { the word at the location, or one character }
    while (e < n) and isWordChar(text^[e]) do
      e := e + 1;
    if (e = b) and (e < n) and (text^[e] <> #10) and (text^[e] <> #13) then
      e := b + 1
    else if (e = b) and (b > 0) and (text^[b - 1] <> #10) then
    begin
      { at the end of a line (a missing ';'): the character before it }
      b := b - 1;
      if (text^[b] = #13) and (b > 0) then
        b := b - 1;
    end;
  end;
  jSet(d, 'path', jStr(smFileName(fid)));
  if spliceHas(absolutePath(smFileName(fid))) then
  begin
    { the file as written }
    spliceText := '';
    setlength(spliceText, n);
    for k := 0 to n - 1 do
      spliceText[k + 1] := text^[k];
    spliceText := spliceWithout(absolutePath(smFileName(fid)), spliceText);
    b := spliceToOriginal(absolutePath(smFileName(fid)), b);
    e := spliceToOriginal(absolutePath(smFileName(fid)), e);
    jSet(d, 'begin', positionObject(positionAt(PCharArray(@spliceText[1]), length(spliceText), b, utf16)));
    jSet(d, 'end', positionObject(positionAt(PCharArray(@spliceText[1]), length(spliceText), e, utf16)));
    jAdd(found, d);
    exit;
  end;
  jSet(d, 'begin', positionObject(positionAt(text, n, b, utf16)));
  jSet(d, 'end', positionObject(positionAt(text, n, e, utf16)));
  jAdd(found, d);
end;

function analysisBegin: boolean;
var
  data: PCharArray;
  len: int64;
  req, ov, v: PJVal;
  err: string;
  i: longint;
  e: POverlayEntry;
begin
  analysisBegin := false;
  mapInit(overlay);
  found := jArr;
  indexJson := nil;
  question := nil;
  answer := nil;
  utf16 := true;
  if not sysReadFile('-', data, len) then
  begin
    sysWrite(sysErr, 'p3: cannot read the analysis request' + #10);
    exit;
  end;
  if not jParse(data, len, req, err) or not jIsKind(req, jkObject) then
  begin
    sysWrite(sysErr, 'p3: the analysis request is not valid: ' + err + #10);
    exit;
  end;
  utf16 := jAsString(jGet(req, 'encoding'), 'utf-16') <> 'utf-8';
  question := jGet(req, 'completion');
  if not jIsKind(question, jkObject) then
    question := nil;
  ov := jGet(req, 'overlay');
  if jIsKind(ov, jkObject) then
    for i := 0 to jCount(ov) - 1 do
    begin
      v := PJVal(listGet(ov^.items, i));
      if jIsKind(v, jkString) then
      begin
        e := POverlayEntry(arenaAlloc(sizeof(TOverlayEntry)));
        e^.text := v^.s;
        mapPut(overlay, intern(absolutePath(nameStr(PName(listGet(ov^.keys, i)))))^.id, e);
      end;
    end;
  smSetOverlay(@overlayText);
  diagSetSink(@sinkDiagnostic);
  analysisBegin := true;
end;

procedure analysisIndex(root: PDecl; const units: TPtrList; const unitDirs: TPtrList);
var
  req: TCompletionRequest;
  w: string;
begin
  if root = nil then
    exit;
  if question <> nil then
  begin
    w := jAsString(jGet(question, 'what'), 'scope');
    if w = 'member' then
      req.what := cwMember
    else if w = 'signature' then
      req.what := cwSignature
    else if w = 'uses' then
      req.what := cwUses
    else
      req.what := cwScope;
    req.file_ := jAsString(jGet(question, 'file'), '');
    req.offset := jAsInt(jGet(question, 'offset'), 0);
    req.placeholder := jAsString(jGet(question, 'placeholder'), '');
    answer := completeRequest(root, units, unitDirs, req);
    exit;
  end;
  indexSetDirs(unitDirs);
  indexJson := indexToJson(buildIndex(root, units));
end;

procedure analysisInputs(const root: string; const unitDirs: TPtrList);
var
  seen, seenDirs: TIntMap;
  dirs: TPtrList;
  name_, key, dir, project: string;
  i, id: longint;
  bytes: PCharArray;
  len: int64;

  procedure addDir(const d: string);
  var
    n: longint;
  begin
    n := intern(d)^.id;
    if mapHas(seenDirs, n) then
      exit;
    mapPut(seenDirs, n, @seenDirs);
    listAdd(dirs, intern(d));
  end;

  procedure add(list: PJVal; const path: string; hash: int64);
  var
    pair: PJVal;
  begin
    pair := jArr;
    jAdd(pair, jStr(path));
    jAdd(pair, jStr(intToStr(hash)));
    jAdd(list, pair);
  end;

begin
  mapInit(seen);
  mapInit(seenDirs);
  listInit(dirs);
  inputsJson := jArr;
  dirsJson := jArr;
  for i := 0 to unitDirs.count - 1 do
    addDir(nameStr(PName(listGet(unitDirs, i))));
  for i := 1 to smNumFiles do
  begin
    name_ := smFileName(i);
    key := absolutePath(name_);
    id := intern(key)^.id;
    if (mapGet(overlay, id) = nil) and not sysIsRegularFile(name_) then
      continue;
    if mapHas(seen, id) then
      continue;
    mapPut(seen, id, @seen);
    smFileBytes(i, bytes, len); { (as p3HashFile) }
    add(inputsJson, key, p3HashBytes(bytes, len));
    addDir(pathDirName(key));
  end;
  { the files Embed read }
  for i := 0 to embeddedFiles.count - 1 do
  begin
    key := absolutePath(nameStr(PName(listGet(embeddedFiles, i))));
    id := intern(key)^.id;
    if mapHas(seen, id) then
      continue;
    mapPut(seen, id, @seen);
    name_ := key + #0;
    add(inputsJson, key, p3HashFile(@name_[1]));
  end;
  { a project file nearer the root, or a new one, would be read instead }
  dir := pathDirName(absolutePath(root));
  while dir <> '' do
  begin
    if dir = '/' then
      project := '/p3.json'
    else
      project := dir + '/p3.json';
    if not mapHas(seen, intern(project)^.id) then
    begin
      name_ := project + #0;
      add(inputsJson, project, p3HashFile(@name_[1]));
    end;
    if (dir = '/') or (pathDirName(dir) = dir) then
      break;
    dir := pathDirName(dir);
  end;
  for i := 0 to dirs.count - 1 do
  begin
    name_ := nameStr(PName(listGet(dirs, i)));
    key := name_ + #0;
    add(dirsJson, name_, p3HashDir(@key[1]));
  end;
end;

procedure analysisEnd;
var
  reply: PJVal;
  s: string;
begin
  reply := jObj;
  jSet(reply, 'diagnostics', found);
  if inputsJson <> nil then
  begin
    jSet(reply, 'inputs', inputsJson);
    jSet(reply, 'dirs', dirsJson);
  end;
  if indexJson <> nil then
    jSet(reply, 'index', indexJson);
  if answer <> nil then
    jSet(reply, 'completion', answer);
  s := jWrite(reply) + #10;
  sysWrite(sysOut, s);
  sysFlush;
end;

end.
