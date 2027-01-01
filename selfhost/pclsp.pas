{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pclsp;
{$H+} { strings of any length (DIALECT.md section 2) }
{ The p3 language server of the self-hosted compiler: JSON-RPC over standard
  input and output, answering as src/lsp/Server.cpp does (the transcripts of
  tests/lsp pass with either). It reads messages itself and, once the input
  has been quiet for the debounce time, analyses the open files and publishes
  their diagnostics. The analysis is the compiler's, run as a child process
  (p3 --lsp-analyze, pcanalysis.pas): the front end keeps its state in
  unit-level variables, so a process analyses once, and a crash costs only
  that analysis. }

interface

uses pcsys, pcutil, pcjson, pcpos, pcproject, pcindex, pclex, pcrefactor;

type
  PInputs = ^TInputs;
  TInputs = record
    files, dirs: PJVal; { the reply's "inputs" and "dirs", or nil }
    diags: PJVal;
    index: PSymbolIndex;
  end;

  TLspOptions = record
    debounceMs: longint;
    defaultMode: string; { for files outside a p3.json project }
    compiler: string;    { the program that analyses: p3 --lsp-analyze }
  end;

{ Serves until "exit" or the end of the input; the exit code (0 after a
  shutdown request, else 1). }
function lspRun(const opts: TLspOptions): longint;

{ p3-lsp --dump-index: the symbol index of file (analysed over the disk's
  text, with the include directories) as text on standard output; 1 if the
  file does not parse. }
function lspDumpIndex(const opts: TLspOptions; const file_: string;
                      const includeDirs: TPtrList): longint;

{ p3-lsp --truncation-check: analyses every step-th prefix of file (its text
  coming from the overlay, as typing would give it), and says how many had an
  index and how many crashed the analysis; 1 if any did. }
function lspTruncationCheck(const opts: TLspOptions; const file_: string; step: longint;
                            const includeDirs: TPtrList): longint;

implementation

type
  PDoc = ^TDoc;
  TDoc = record
    path, text: string;
    version: longint;
  end;

  { a file's diagnostics from one analysis }
  PFileDiags = ^TFileDiags;
  TFileDiags = record
    path: string;
    list: PJVal;
  end;

  PIndexBox = ^TIndexBox;
  TIndexBox = record
    idx: PSymbolIndex;
  end;

var
  options: TLspOptions;
  inbuf: string;       { input read and not yet taken as messages }
  initialized, shutdownRequested: boolean;
  utf16: boolean;
  resolveEdits: boolean; { the client resolves a code action's edit }
  renameFiles: boolean;  { the client applies a RenameFile operation }
  docs: TPtrList;      { of PDoc, in the order opened }
  dirty: boolean;
  workspaceFolders: TPtrList; { of PName }
  projectsStale: boolean;
  requestError: string;
  indexes: TIntMap;       { by the id of the root's name: PIndexBox, its last good index }
  indexRoots: TPtrList;   { of PName: the roots, in the order they were first indexed }
  lastPublished: TIntMap; { by the id of the path's name: PStrBox, the message }
  { by the id of a root's name: PInputs, its last analysis, which stands
    while what it read is unchanged }
  rootInputs: TIntMap;
  publishedBy: TIntMap;   { by the root's name id: PJVal, an array of strings }

{ --- Messages --- }

procedure writeMessage(const body: string);
begin
  sysWrite(sysOut, 'Content-Length: ' + intToStr(length(body)) + #13#10#13#10);
  sysWrite(sysOut, body);
  sysFlush;
end;

procedure send(v: PJVal);
begin
  writeMessage(jWrite(v));
end;

procedure reply(id, value: PJVal);
var
  o: PJVal;
begin
  o := jObj;
  jSet(o, 'jsonrpc', jStr('2.0'));
  jSet(o, 'id', id);
  jSet(o, 'result', value);
  send(o);
end;

procedure replyError(id: PJVal; code: longint; const msg: string);
var
  o, e: PJVal;
begin
  o := jObj;
  e := jObj;
  jSet(e, 'code', jInt(code));
  jSet(e, 'message', jStr(msg));
  jSet(o, 'jsonrpc', jStr('2.0'));
  jSet(o, 'id', id);
  jSet(o, 'error', e);
  send(o);
end;

procedure notify(const method: string; params: PJVal);
var
  o: PJVal;
begin
  o := jObj;
  jSet(o, 'jsonrpc', jStr('2.0'));
  jSet(o, 'method', jStr(method));
  jSet(o, 'params', params);
  send(o);
end;

{ the header of the first message in inbuf: its body's length and where the
  body starts; false if the message is not all there yet. A message that
  cannot be read (no length) is dropped, as the input after it is not
  trustworthy. }
function takeMessage(var body: string; var broken: boolean): boolean;
var
  i, lineEnd, len, bodyAt: longint;
  line, low: string;
  c: char;
  haveLen: boolean;
begin
  takeMessage := false;
  broken := false;
  i := 1;
  len := -1;
  haveLen := false;
  while true do
  begin
    lineEnd := i;
    while (lineEnd <= length(inbuf)) and (inbuf[lineEnd] <> #10) do
      lineEnd := lineEnd + 1;
    if lineEnd > length(inbuf) then
      exit; { the header is not complete }
    line := copy(inbuf, i, lineEnd - i);
    if (length(line) > 0) and (line[length(line)] = #13) then
      line := copy(line, 1, length(line) - 1);
    i := lineEnd + 1;
    if line = '' then
      break;
    low := '';
    for bodyAt := 1 to length(line) do
    begin
      c := line[bodyAt];
      if (c >= 'A') and (c <= 'Z') then
        c := chr(ord(c) + 32);
      low := low + c;
    end;
    if copy(low, 1, 15) = 'content-length:' then
    begin
      len := 0;
      haveLen := false;
      for bodyAt := 16 to length(line) do
        if (line[bodyAt] >= '0') and (line[bodyAt] <= '9') then
        begin
          len := len * 10 + (ord(line[bodyAt]) - ord('0'));
          haveLen := true;
          if len > 1073741824 then
          begin
            broken := true;
            exit;
          end;
        end;
      if not haveLen then
      begin
        broken := true;
        exit;
      end;
    end;
  end;
  if len < 0 then
  begin
    broken := true;
    exit;
  end;
  if length(inbuf) - i + 1 < len then
    exit; { the body is not all there }
  body := copy(inbuf, i, len);
  inbuf := copy(inbuf, i + len, length(inbuf));
  takeMessage := true;
end;

{ reads what is there (the caller knows it will not block); false at the end
  of the input }
function fillInput: boolean;
var
  chunk: string;
  n: int64;
begin
  setlength(chunk, 65536);
  n := sysStdinRead(@chunk[1], 65536);
  if n <= 0 then
    exit(false);
  inbuf := inbuf + copy(chunk, 1, n);
  fillInput := true;
end;

{ --- Documents --- }

function findDoc(const path: string): PDoc;
var
  i: longint;
begin
  for i := 0 to docs.count - 1 do
    if PDoc(listGet(docs, i))^.path = path then
      exit(PDoc(listGet(docs, i)));
  findDoc := nil;
end;

procedure removeDoc(const path: string);
var
  i, j: longint;
begin
  for i := 0 to docs.count - 1 do
    if PDoc(listGet(docs, i))^.path = path then
    begin
      for j := i to docs.count - 2 do
        listSet(docs, j, listGet(docs, j + 1));
      j := docs.count - 1;
      listSet(docs, j, nil);
      docs.count := docs.count - 1;
      exit;
    end;
end;

function keyOf(const path: string): string;
begin
  keyOf := absolutePath(path);
end;

function lowerStr(const s: string): string;
var
  i: longint;
  c: char;
  r: string;
begin
  r := '';
  for i := 1 to length(s) do
  begin
    c := s[i];
    if (c >= 'A') and (c <= 'Z') then
      c := chr(ord(c) + 32);
    r := r + c;
  end;
  lowerStr := r;
end;

function extensionOf(const path: string): string;
var
  i, sep: longint;
begin
  sep := sysLastPathSep(path);
  for i := length(path) downto sep + 1 do
    if path[i] = '.' then
      exit(lowerStr(copy(path, i, length(path))));
  extensionOf := '';
end;

{ --- Publishing --- }

procedure publish(const path: string; list: PJVal; hasVersion: boolean; version: longint);
var
  params, o, rg: PJVal;
  i: longint;
  d: PJVal;
  key: string;
  last: PStrBox;
  id: longint;
begin
  params := jObj;
  o := jArr;
  for i := 0 to jCount(list) - 1 do
  begin
    d := PJVal(listGet(list^.items, i));
    rg := jObj;
    jSet(rg, 'start', jGet(d, 'begin'));
    jSet(rg, 'end', jGet(d, 'end'));
    d := jObj;
    jSet(d, 'range', rg);
    jSet(d, 'severity', jGet(PJVal(listGet(list^.items, i)), 'severity'));
    jSet(d, 'source', jStr('p3'));
    jSet(d, 'message', jGet(PJVal(listGet(list^.items, i)), 'message'));
    jAdd(o, d);
  end;
  jSet(params, 'uri', jStr(pathToUri(path)));
  jSet(params, 'diagnostics', o);
  if hasVersion then
    jSet(params, 'version', jInt(version));
  { what the client has already: not sent again }
  key := jWrite(params);
  id := intern(path)^.id;
  last := PStrBox(mapGet(lastPublished, id));
  if (last <> nil) and (last^.s = key) then
    exit;
  if last = nil then
  begin
    last := PStrBox(arenaAlloc(sizeof(TStrBox)));
    mapPut(lastPublished, id, last);
  end;
  last^.s := key;
  notify('textDocument/publishDiagnostics', params);
end;

procedure publishNone(const path: string);
begin
  publish(path, jArr, false, 0);
end;

{ --- Analysis --- }

procedure putIndex(const root: string; idx: PSymbolIndex);
var
  box: PIndexBox;
  id: longint;
begin
  id := intern(root)^.id;
  box := PIndexBox(mapGet(indexes, id));
  if box = nil then
  begin
    box := PIndexBox(arenaAlloc(sizeof(TIndexBox)));
    mapPut(indexes, id, box);
    listAdd(indexRoots, intern(root));
  end;
  box^.idx := idx;
end;

{ runs the compiler on root over the open documents: the diagnostics (an
  array), or nil if the analysis failed }
{ Runs the compiler on root over the request req (the overlay is added by
  the caller); its reply, or nil. }
function runChild(const root: string; const includeDirs: TPtrList; req: PJVal): PJVal;
var
  args: TPtrList;
  i: longint;
  cap: TBuf;
  code: longint;
  text, err: string;
  reply_: PJVal;
begin
  runChild := nil;
  if utf16 then
    jSet(req, 'encoding', jStr('utf-16'))
  else
    jSet(req, 'encoding', jStr('utf-8'));
  listInit(args);
  argAdd(args, options.compiler);
  argAdd(args, '--lsp-analyze');
  argAdd(args, '--default-mode=' + options.defaultMode);
  for i := 0 to includeDirs.count - 1 do
  begin
    argAdd(args, '-I');
    argAdd(args, nameStr(PName(listGet(includeDirs, i))));
  end;
  argAdd(args, root);
  bufInit(cap);
  code := execCapture(args, jWrite(req), cap);
  listFree(args);
  if code <> 0 then
  begin
    sysWrite(sysErr, 'p3-lsp: the analysis of ' + root + ' failed (status ' +
                     intToStr(code) + ')' + #10);
    bufFree(cap);
    exit;
  end;
  text := '';
  for i := 0 to cap.len - 1 do
    text := text + cap.data^[i];
  bufFree(cap);
  if length(text) = 0 then
    exit;
  if not jParse(PCharArray(@text[1]), length(text), reply_, err) then
  begin
    sysWrite(sysErr, 'p3-lsp: the analysis of ' + root + ' gave no usable reply: ' +
                     err + #10);
    exit;
  end;
  runChild := reply_;
end;

{ Keeps the analysis of root (reply_), unless that does not tell when
  another would differ. }
procedure remember(const root: string; reply_, diags: PJVal; index: PSymbolIndex);
var
  box: PInputs;
  id, i: longint;
  ok: boolean;
  d: PJVal;
begin
  id := intern(root)^.id;
  box := PInputs(mapGet(rootInputs, id));
  if box = nil then
  begin
    box := PInputs(arenaAlloc(sizeof(TInputs)));
    mapPut(rootInputs, id, box);
  end;
  ok := (reply_ <> nil) and (diags <> nil);
  if ok then
    ok := jIsKind(jGet(reply_, 'inputs'), jkArray);
  if ok then
    for i := 0 to jCount(diags) - 1 do
    begin
      d := PJVal(listGet(diags^.items, i));
      { (a missing file may be anywhere it was looked for) }
      if copy(jAsString(jGet(d, 'message'), ''), 1, 11) = 'cannot find' then
        ok := false;
    end;
  box^.files := nil;
  box^.dirs := nil;
  box^.diags := diags;
  box^.index := index;
  if ok then
  begin
    box^.files := jGet(reply_, 'inputs');
    box^.dirs := jGet(reply_, 'dirs');
  end;
end;

{ nothing the last analysis of root read has changed }
function unchanged(box: PInputs): boolean;
var
  i: longint;
  pair: PJVal;
  path, want, z: string;
  doc: PDoc;
  now_: int64;
begin
  unchanged := false;
  if box = nil then
    exit;
  if box^.files = nil then
    exit;
  for i := 0 to jCount(box^.files) - 1 do
  begin
    pair := PJVal(listGet(box^.files^.items, i));
    path := jAsString(PJVal(listGet(pair^.items, 0)), '');
    want := jAsString(PJVal(listGet(pair^.items, 1)), '');
    doc := findDoc(path);
    z := path + #0;
    if doc = nil then
      now_ := p3HashFile(@z[1])
    else if length(doc^.text) = 0 then
      now_ := p3HashBytes(@z[1], 0)
    else
      now_ := p3HashBytes(@doc^.text[1], length(doc^.text));
    if intToStr(now_) <> want then
      exit;
  end;
  for i := 0 to jCount(box^.dirs) - 1 do
  begin
    pair := PJVal(listGet(box^.dirs^.items, i));
    z := jAsString(PJVal(listGet(pair^.items, 0)), '') + #0;
    if intToStr(p3HashDir(@z[1])) <> jAsString(PJVal(listGet(pair^.items, 1)), '') then
      exit;
  end;
  unchanged := true;
end;

function analyse(const root: string; const includeDirs: TPtrList; useOverlay: boolean;
                 var index: PSymbolIndex): PJVal;
var
  req, ov, reply_: PJVal;
  i: longint;
  d: PDoc;
  v: PJVal;
  last: PInputs;
  trace: string;
begin
  analyse := nil;
  index := nil;
  if useOverlay then
  begin
    last := PInputs(mapGet(rootInputs, intern(root)^.id));
    if unchanged(last) then
    begin
      index := last^.index;
      exit(last^.diags);
    end;
    if sysGetEnv('P3_LSP_TRACE', trace) then
      sysWrite(sysErr, 'p3-lsp: analysed ' + root + #10);
  end;
  req := jObj;
  ov := jObj;
  if useOverlay then
    for i := 0 to docs.count - 1 do
    begin
      d := PDoc(listGet(docs, i));
      jSet(ov, d^.path, jStr(d^.text));
    end;
  jSet(req, 'overlay', ov);
  reply_ := runChild(root, includeDirs, req);
  if reply_ = nil then
    exit;
  v := jGet(reply_, 'diagnostics');
  if jIsKind(v, jkArray) then
    analyse := v
  else
    v := nil;
  if jIsKind(jGet(reply_, 'index'), jkObject) then
    index := indexFromJson(jGet(reply_, 'index'));
  if useOverlay then
    remember(root, reply_, v, index);
end;

function fileSlot(var byFile: TPtrList; const path: string): PFileDiags;
var
  i, at: longint;
  f: PFileDiags;
begin
  for i := 0 to byFile.count - 1 do
    if PFileDiags(listGet(byFile, i))^.path = path then
      exit(PFileDiags(listGet(byFile, i)));
  f := PFileDiags(arenaAlloc(sizeof(TFileDiags)));
  f^.path := path;
  f^.list := jArr;
  listAdd(byFile, f);
  { sorted by path }
  at := byFile.count - 1;
  while (at > 0) and (PFileDiags(listGet(byFile, at - 1))^.path > path) do
  begin
    listSet(byFile, at, listGet(byFile, at - 1));
    at := at - 1;
  end;
  listSet(byFile, at, f);
  fileSlot := f;
end;

procedure analyseAll;
var
  roots: TPtrList; { of PName: the open programs and units, sorted }
  i, j, k, at: longint;
  root, key, ext: string;
  diags, d, oldList, now_: PJVal;
  byFile: TPtrList;
  slot: PFileDiags;
  doc: PDoc;
  isNow: boolean;
  tmp: pointer;
  idx: PSymbolIndex;
  noDirs: TPtrList;
begin
  listInit(noDirs);
  { every open program or unit is a root (an include file is analysed
    through the file that includes it) }
  listInit(roots);
  for i := 0 to docs.count - 1 do
  begin
    ext := extensionOf(PDoc(listGet(docs, i))^.path);
    if (ext = '.pas') or (ext = '.pp') then
    begin
      listAdd(roots, intern(PDoc(listGet(docs, i))^.path));
      at := roots.count - 1;
      while (at > 0) and (nameStr(PName(listGet(roots, at - 1))) >
                          nameStr(PName(listGet(roots, at)))) do
      begin
        tmp := listGet(roots, at);
        listSet(roots, at, listGet(roots, at - 1));
        listSet(roots, at - 1, tmp);
        at := at - 1;
      end;
    end;
  end;
  for i := 0 to roots.count - 1 do
  begin
    root := nameStr(PName(listGet(roots, i)));
    diags := analyse(root, noDirs, true, idx);
    if idx <> nil then
      putIndex(root, idx);
    if diags = nil then
      continue; { keep what was published }
    { the diagnostics by file: the root's own always (an empty list clears
      them), those in other files if they are not open (open ones are roots,
      with their own) }
    listInit(byFile);
    slot := fileSlot(byFile, root);
    for j := 0 to jCount(diags) - 1 do
    begin
      d := PJVal(listGet(diags^.items, j));
      key := jAsString(jGet(d, 'path'), '');
      if key = '' then
        key := root
      else
        key := keyOf(key);
      if key <> root then
        if (findDoc(key) <> nil) and (extensionOf(key) = '.pas') then
          continue;
      slot := fileSlot(byFile, key);
      jAdd(slot^.list, d);
    end;
    now_ := jArr;
    for j := 0 to byFile.count - 1 do
    begin
      slot := PFileDiags(listGet(byFile, j));
      jAdd(now_, jStr(slot^.path));
      doc := findDoc(slot^.path);
      if doc <> nil then
        publish(slot^.path, slot^.list, true, doc^.version)
      else
        publish(slot^.path, slot^.list, false, 0);
    end;
    { files it published for before and no longer: cleared }
    oldList := PJVal(mapGet(publishedBy, PName(listGet(roots, i))^.id));
    if oldList <> nil then
      for j := 0 to jCount(oldList) - 1 do
      begin
        isNow := false;
        for k := 0 to jCount(now_) - 1 do
          if PJVal(listGet(now_^.items, k))^.s = PJVal(listGet(oldList^.items, j))^.s then
            isNow := true;
        if not isNow then
          publishNone(PJVal(listGet(oldList^.items, j))^.s);
      end;
    mapPut(publishedBy, PName(listGet(roots, i))^.id, now_);
    listFree(byFile);
  end;
  listFree(roots);
  dirty := false;
  projectsStale := true; { (the text they were analysed from has changed) }
end;


{ --- Definition, hover, outline --- }

{ the index holding file (a root's own first), and file's number in it; nil }
function indexFor(const path: string; var fileNo: longint): PSymbolIndex;
var
  box: PIndexBox;
  i, f: longint;
begin
  indexFor := nil;
  box := PIndexBox(mapGet(indexes, intern(path)^.id));
  if (box <> nil) and (box^.idx <> nil) then
  begin
    f := indexFileOf(box^.idx, path);
    if f >= 0 then
    begin
      fileNo := f;
      exit(box^.idx);
    end;
  end;
  for i := 0 to indexRoots.count - 1 do
  begin
    box := PIndexBox(mapGet(indexes, PName(listGet(indexRoots, i))^.id));
    if (box = nil) or (box^.idx = nil) then
      continue;
    f := indexFileOf(box^.idx, path);
    if f >= 0 then
    begin
      fileNo := f;
      exit(box^.idx);
    end;
  end;
end;

type
  PIntArr = ^TIntArr;
  TIntArr = array[0..$FFFFFFF] of longint;

  { The index is of the text as last analysed; the document may have been
    edited since (and not parse). Offsets map between the two by what the
    edit left alone: the lines the two texts have in common (a diff). }
  TEditMap = record
    same: boolean;
    nOld, nNew: longint;               { the lines, and a last start past the end }
    oldToNew, newToOld: PIntArr;       { the lines left alone, else -1 }
    oldStart, newStart: PIntArr;       { where each line starts }
    newText: string;
  end;

{ the start of each line of t (and a last one past the end); n is how many }
function lineStarts(const t: string; var n: longint): PIntArr;
var
  count, i, k: longint;
  r: PIntArr;
begin
  count := 1;
  for i := 1 to length(t) do
    if t[i] = #10 then
      count := count + 1;
  count := count + 1;
  getmem(r, int64(count) * sizeof(longint));
  r^[0] := 0;
  k := 1;
  for i := 1 to length(t) do
    if t[i] = #10 then
    begin
      r^[k] := i;
      k := k + 1;
    end;
  if r^[k - 1] <> length(t) then
  begin
    r^[k] := length(t);
    k := k + 1;
  end;
  n := k;
  lineStarts := r;
end;

{ the lines of t, between the starts, as interned names (equal lines are the
  same name) }
function lineNames(const t: string; starts: PIntArr; n: longint): PPtrArray;
var
  r: PPtrArray;
  i: longint;
begin
  getmem(r, int64(n + 1) * sizeof(pointer));
  {$R-}
  for i := 0 to n - 2 do
    r^[i] := intern(copy(t, starts^[i] + 1, starts^[i + 1] - starts^[i]));
  {$R+}
  lineNames := r;
end;

{ Which lines of A are lines of B, in order: A's line I is B's line
  aToB[I], or -1 (Myers' shortest edit script; beyond a limit of edits, only
  the common beginning and end are matched). }
procedure diffLines(a, bb: PPtrArray; n, m: longint; aToB, bToA: PIntArr);
const
  limit = 400;
var
  i, lo, hiA, hiB, na, nb, d, k, x, y, px, py, pk, foundD, width: longint;
  trace: PPtrArray; { of PIntArr: V as at the start of each D }
  v, prev, copyV: PIntArr;
  fromAbove: boolean;
begin
  for i := 0 to n - 1 do
    aToB^[i] := -1;
  for i := 0 to m - 1 do
    bToA^[i] := -1;
  lo := 0;
  {$R-}
  while (lo < n) and (lo < m) and (a^[lo] = bb^[lo]) do
  begin
    aToB^[lo] := lo;
    bToA^[lo] := lo;
    lo := lo + 1;
  end;
  hiA := n;
  hiB := m;
  while (hiA > lo) and (hiB > lo) and (a^[hiA - 1] = bb^[hiB - 1]) do
  begin
    hiA := hiA - 1;
    hiB := hiB - 1;
    aToB^[hiA] := hiB;
    bToA^[hiB] := hiA;
  end;
  na := hiA - lo;
  nb := hiB - lo;
  if (na = 0) or (nb = 0) then
    exit;
  width := 2 * limit + 3;
  getmem(trace, int64(limit + 2) * sizeof(pointer));
  getmem(v, int64(width) * sizeof(longint));
  for i := 0 to width - 1 do
    v^[i] := 0;
  foundD := -1;
  d := 0;
  while (d <= limit) and (d <= na + nb) and (foundD < 0) do
  begin
    getmem(copyV, int64(width) * sizeof(longint));
    for i := 0 to width - 1 do
      copyV^[i] := v^[i];
    trace^[d] := copyV;
    k := -d;
    while k <= d do
    begin
      if (k = -d) or ((k <> d) and (v^[k - 1 + limit + 1] < v^[k + 1 + limit + 1])) then
        x := v^[k + 1 + limit + 1]
      else
        x := v^[k - 1 + limit + 1] + 1;
      y := x - k;
      while (x < na) and (y < nb) and (a^[lo + x] = bb^[lo + y]) do
      begin
        x := x + 1;
        y := y + 1;
      end;
      v^[k + limit + 1] := x;
      if (x >= na) and (y >= nb) then
      begin
        foundD := d;
        break;
      end;
      k := k + 2;
    end;
    d := d + 1;
  end;
  if foundD < 0 then
  begin
    { too different: only the ends are known }
    for i := 0 to d - 1 do
      freemem(trace^[i]);
    freemem(trace);
    freemem(v);
    exit;
  end;
  x := na;
  y := nb;
  d := foundD;
  while d > 0 do
  begin
    prev := PIntArr(trace^[d]);
    k := x - y;
    if (k = -d) or ((k <> d) and (prev^[k - 1 + limit + 1] < prev^[k + 1 + limit + 1])) then
      pk := k + 1
    else
      pk := k - 1;
    px := prev^[pk + limit + 1];
    py := px - pk;
    while (x > px) and (y > py) and (x > 0) and (y > 0) and
          (a^[lo + x - 1] = bb^[lo + y - 1]) do
    begin
      { the diagonal run after the edit }
      fromAbove := pk = k + 1;
      if fromAbove then
      begin
        if (x - px = 0) and (y - py = 1) then
          break;
      end
      else if (x - px = 1) and (y - py = 0) then
        break;
      x := x - 1;
      y := y - 1;
      aToB^[lo + x] := lo + y;
      bToA^[lo + y] := lo + x;
    end;
    x := px;
    y := py;
    d := d - 1;
  end;
  { (what remains at D = 0 is the diagonal from the start) }
  while (x > 0) and (y > 0) do
  begin
    x := x - 1;
    y := y - 1;
    aToB^[lo + x] := lo + y;
    bToA^[lo + y] := lo + x;
  end;
  for i := 0 to foundD do
    freemem(trace^[i]);
  freemem(trace);
  freemem(v);
  {$R+}
end;

{ the line of offset n in a text with these line starts (the last start at or
  before it) }
function lineOf(starts: PIntArr; count: longint; n: longint): longint;
var
  lo, hi, mid: longint;
begin
  { upper_bound - 1 }
  lo := 0;
  hi := count;
  while lo < hi do
  begin
    mid := (lo + hi) div 2;
    if starts^[mid] <= n then
      lo := mid + 1
    else
      hi := mid;
  end;
  lineOf := lo - 1;
end;

function editToOld(const m: TEditMap; n: longint; var o: longint): boolean;
var
  l: longint;
begin
  if m.same then
  begin
    o := n;
    exit(true);
  end;
  l := lineOf(m.newStart, m.nNew, n);
  if (l < 0) or (l >= m.nNew - 1) then
    exit(false);
  if m.newToOld^[l] < 0 then
    exit(false); { on a line the edit changed }
  o := m.oldStart^[m.newToOld^[l]] + (n - m.newStart^[l]);
  editToOld := true;
end;

function editToNew(const m: TEditMap; n: longint; var o: longint): boolean;
var
  l: longint;
begin
  if m.same then
  begin
    o := n;
    exit(true);
  end;
  l := lineOf(m.oldStart, m.nOld, n);
  if (l < 0) or (l >= m.nOld - 1) then
    exit(false);
  if m.oldToNew^[l] < 0 then
    exit(false);
  o := m.newStart^[m.oldToNew^[l]] + (n - m.oldStart^[l]);
  editToNew := true;
end;

function editMapFor(idx: PSymbolIndex; file_: longint): TEditMap;
var
  m: TEditMap;
  d: PDoc;
  oldText, newText: string;
  la, lb: PPtrArray;
begin
  m.same := true;
  editMapFor := m;
  d := findDoc(indexFileName(idx, file_));
  oldText := indexText(idx, file_);
  if (d = nil) or (d^.text = oldText) then
    exit;
  newText := d^.text;
  m.same := false;
  m.newText := newText;
  m.oldStart := lineStarts(oldText, m.nOld);
  m.newStart := lineStarts(newText, m.nNew);
  la := lineNames(oldText, m.oldStart, m.nOld);
  lb := lineNames(newText, m.newStart, m.nNew);
  getmem(m.oldToNew, int64(m.nOld + 1) * sizeof(longint));
  getmem(m.newToOld, int64(m.nNew + 1) * sizeof(longint));
  diffLines(la, lb, m.nOld - 1, m.nNew - 1, m.oldToNew, m.newToOld);
  freemem(la);
  freemem(lb);
  editMapFor := m;
end;

function posOf(const text: string; offset: longint): TPosition;
var
  s: string;
  p: TPosition;
begin
  if length(text) = 0 then
  begin
    p.line := 0;
    p.character := 0;
    exit(p);
  end;
  s := text;
  posOf := positionAt(PCharArray(@s[1]), length(s), offset, utf16);
end;

function posJson(p: TPosition): PJVal;
var
  o: PJVal;
begin
  o := jObj;
  jSet(o, 'line', jInt(p.line));
  jSet(o, 'character', jInt(p.character));
  posJson := o;
end;

function rangeJson(const text: string; b, e: longint): PJVal;
var
  o: PJVal;
begin
  o := jObj;
  jSet(o, 'start', posJson(posOf(text, b)));
  jSet(o, 'end', posJson(posOf(text, e)));
  rangeJson := o;
end;

{ a range of the indexed text as one of the current text: nil if the edit
  changed it }
function rangeOf(idx: PSymbolIndex; file_, b, e: longint): PJVal;
var
  m: TEditMap;
  nb, ne: longint;
begin
  m := editMapFor(idx, file_);
  if m.same then
    exit(rangeJson(indexText(idx, file_), b, e));
  if not editToNew(m, b, nb) or not editToNew(m, e, ne) then
    exit(nil);
  rangeOf := rangeJson(m.newText, nb, ne);
end;

{ the index, file and byte offset (in the indexed text) a request is about }
function queryTarget(params: PJVal; var idx: PSymbolIndex; var file_, offset: longint;
                     needPosition: boolean): boolean;
var
  td, pos_: PJVal;
  path: string;
  p: TPosition;
  m: TEditMap;
  d: PDoc;
  s: string;
  nowOff: longint;
begin
  queryTarget := false;
  td := jGet(params, 'textDocument');
  if not jIsKind(jGet(td, 'uri'), jkString) then
    exit;
  if not uriToPath(jAsString(jGet(td, 'uri'), ''), path) then
    exit;
  idx := indexFor(keyOf(path), file_);
  if idx = nil then
    exit;
  if needPosition then
  begin
    pos_ := jGet(params, 'position');
    if not jIsKind(pos_, jkObject) then
      exit;
    p.line := jAsInt(jGet(pos_, 'line'), 0);
    p.character := jAsInt(jGet(pos_, 'character'), 0);
    m := editMapFor(idx, file_);
    if m.same then
    begin
      s := indexText(idx, file_);
      if length(s) = 0 then
        offset := 0
      else
        offset := offsetAt(PCharArray(@s[1]), length(s), p, utf16);
    end
    else
    begin
      d := findDoc(indexFileName(idx, file_));
      s := d^.text;
      if length(s) = 0 then
        nowOff := 0
      else
        nowOff := offsetAt(PCharArray(@s[1]), length(s), p, utf16);
      if not editToOld(m, nowOff, offset) then
        exit; { on what was just edited: nothing is known of it }
    end;
  end;
  queryTarget := true;
end;

function definition(params: PJVal): PJVal;
var
  idx: PSymbolIndex;
  file_, off, s: longint;
  r: PReference;
  sy: PSymbol;
  rg, o: PJVal;
begin
  definition := jNull;
  if not queryTarget(params, idx, file_, off, true) then
    exit;
  r := indexReferenceAt(idx, file_, off);
  if r <> nil then
    s := r^.sym
  else
    s := indexDeclarationAt(idx, file_, off);
  if s < 0 then
    exit;
  sy := indexSymbol(idx, s);
  rg := rangeOf(idx, sy^.file_, sy^.nameBegin, sy^.nameEnd);
  if rg = nil then
    exit;
  o := jObj;
  jSet(o, 'uri', jStr(pathToUri(indexFileName(idx, sy^.file_))));
  jSet(o, 'range', rg);
  definition := o;
end;

function hover(params: PJVal): PJVal;
var
  idx: PSymbolIndex;
  file_, off, s, b, e: longint;
  r: PReference;
  sy: PSymbol;
  rg, o, c: PJVal;
  md: string;
begin
  hover := jNull;
  if not queryTarget(params, idx, file_, off, true) then
    exit;
  s := -1;
  b := 0;
  e := 0;
  r := indexReferenceAt(idx, file_, off);
  if r <> nil then
  begin
    s := r^.sym;
    b := r^.begin_;
    e := r^.end_;
  end
  else
  begin
    s := indexDeclarationAt(idx, file_, off);
    if s >= 0 then
    begin
      b := indexSymbol(idx, s)^.nameBegin;
      e := indexSymbol(idx, s)^.nameEnd;
    end;
  end;
  if s < 0 then
    exit;
  sy := indexSymbol(idx, s);
  md := '```pascal' + #10 + sy^.detail + #10 + '```';
  if sy^.doc <> '' then
    md := md + #10#10 + sy^.doc;
  rg := rangeOf(idx, file_, b, e);
  if rg = nil then
    exit;
  c := jObj;
  jSet(c, 'kind', jStr('markdown'));
  jSet(c, 'value', jStr(md));
  o := jObj;
  jSet(o, 'contents', c);
  jSet(o, 'range', rg);
  hover := o;
end;

function lspSymbolKind(k: TSymKind): longint;
begin
  case k of
    skProgram: lspSymbolKind := 2;
    skUnit: lspSymbolKind := 3;
    skRoutine: lspSymbolKind := 12;
    skMethod: lspSymbolKind := 6;
    skConstructor: lspSymbolKind := 9;
    skVar, skParam: lspSymbolKind := 13;
    skConst: lspSymbolKind := 14;
    skType: lspSymbolKind := 26;
    skClass: lspSymbolKind := 5;
    skRecord: lspSymbolKind := 23;
    skInterface: lspSymbolKind := 11;
    skEnum: lspSymbolKind := 10;
    skEnumMember: lspSymbolKind := 22;
    skField: lspSymbolKind := 8;
    skProperty: lspSymbolKind := 7;
    skLabel: lspSymbolKind := 20;
  else
    lspSymbolKind := 13;
  end;
end;

function symbolRange(idx: PSymbolIndex; file_, b, e: longint): PJVal;
var
  r: PJVal;
begin
  r := rangeOf(idx, file_, b, e);
  if r = nil then
    r := rangeJson(indexText(idx, file_), b, e);
  symbolRange := r;
end;

function outlineNode(idx: PSymbolIndex; file_, i: longint; endOf: PIntArr): PJVal;
var
  o, kids: PJVal;
  c: longint;
  s, cs: PSymbol;
begin
  s := indexSymbol(idx, i);
  kids := jArr;
  for c := 0 to indexNumSymbols(idx) - 1 do
  begin
    cs := indexSymbol(idx, c);
    if cs^.inOutline and (cs^.parent = i) and (cs^.file_ = file_) then
      jAdd(kids, outlineNode(idx, file_, c, endOf));
  end;
  { (a symbol the edit changed is shown where it was: the outline is of the
    last good text) }
  o := jObj;
  jSet(o, 'name', jStr(s^.name));
  jSet(o, 'kind', jInt(lspSymbolKind(s^.kind)));
  jSet(o, 'range', symbolRange(idx, file_, s^.begin_, endOf^[i]));
  jSet(o, 'selectionRange', symbolRange(idx, file_, s^.nameBegin, s^.nameEnd));
  if jCount(kids) > 0 then
    jSet(o, 'children', kids);
  outlineNode := o;
end;

function documentSymbols(params: PJVal): PJVal;
var
  idx: PSymbolIndex;
  file_, off, i, q, n: longint;
  endOf: PIntArr;
  top: PJVal;
  s, ps: PSymbol;
begin
  documentSymbols := jArr;
  if not queryTarget(params, idx, file_, off, false) then
    exit;
  n := indexNumSymbols(idx);
  getmem(endOf, int64(n + 1) * sizeof(longint));
  for i := 0 to n - 1 do
    endOf^[i] := indexSymbol(idx, i)^.end_;
  { the end of each, containing its members' }
  for i := n - 1 downto 0 do
  begin
    q := indexSymbol(idx, i)^.parent;
    while (q >= 0) and (indexSymbol(idx, q)^.file_ = indexSymbol(idx, i)^.file_) do
    begin
      if endOf^[i] > endOf^[q] then
        endOf^[q] := endOf^[i];
      q := indexSymbol(idx, q)^.parent;
    end;
  end;
  top := jArr;
  for i := 0 to n - 1 do
  begin
    s := indexSymbol(idx, i);
    if s^.inOutline and (s^.file_ = file_) then
    begin
      if s^.parent >= 0 then
        ps := indexSymbol(idx, s^.parent)
      else
        ps := nil;
      if (ps = nil) or (ps^.file_ <> file_) or not ps^.inOutline then
        jAdd(top, outlineNode(idx, file_, i, endOf));
    end;
  end;
  freemem(endOf);
  documentSymbols := top;
end;

{ --- Requests --- }

{ --- Completion and signature help --- }

function isWordCh(c: char): boolean;
begin
  isWordCh := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
              ((c >= '0') and (c <= '9')) or (c = '_');
end;

function isSpaceCh(c: char): boolean;
begin
  isSpaceCh := (c = ' ') or (c = #9) or (c = #10) or (c = #13) or (c = #11) or (c = #12);
end;

{ t[i] with i counted from 0 }
function ch(const t: string; i: longint): char;
begin
  ch := t[i + 1];
end;

{ the offset of the first c at or after from (0-based), or -1 }
function findChar(const t: string; c: char; from: longint): longint;
var
  i: longint;
begin
  for i := from to length(t) - 1 do
    if ch(t, i) = c then
      exit(i);
  findChar := -1;
end;

function findText(const t, what: string; from: longint): longint;
var
  i: longint;
begin
  for i := from to length(t) - length(what) do
    if copy(t, i + 1, length(what)) = what then
      exit(i);
  findText := -1;
end;

{ Is off inside a comment or a string literal of t? }
function inCommentOrString(const t: string; off: longint): boolean;
var
  i, j, n: longint;
  c: char;
  brace: boolean;
begin
  inCommentOrString := false;
  n := length(t);
  i := 0;
  while (i < off) and (i < n) do
  begin
    c := ch(t, i);
    if c = '''' then
    begin
      j := i + 1;
      while (j < n) and (ch(t, j) <> '''') and (ch(t, j) <> #10) do
        j := j + 1;
      if off <= j then
        exit(true);
      i := j + 1;
    end
    else if (c = '/') and (i + 1 < n) and (ch(t, i + 1) = '/') then
    begin
      j := findChar(t, #10, i);
      if (j < 0) or (off <= j) then
        exit(true);
      i := j + 1;
    end
    else if (c = '{') or ((c = '(') and (i + 1 < n) and (ch(t, i + 1) = '*')) then
    begin
      brace := c = '{';
      if brace then
        j := findChar(t, '}', i + 1)
      else
        j := findText(t, '*)', i + 2);
      if (j < 0) or (off <= j) then
        exit(true);
      if brace then
        i := j + 1
      else
        i := j + 2;
    end
    else
      i := i + 1;
  end;
end;

{ Is pos (the start of a word) in the list of a `uses` clause: after `uses`
  and names with commas between? before: the parts of the unit's name before
  the word (acme.net.), in lower case and without a scope (System.). }
function inUsesClause(const t: string; pos_: longint; var before: string): boolean;
var
  i, e: longint;
begin
  i := pos_;
  while (i > 0) and (ch(t, i - 1) = '.') do
  begin
    i := i - 1;
    e := i;
    while (i > 0) and isWordCh(ch(t, i - 1)) do
      i := i - 1;
    if i = e then
      exit(false);
  end;
  before := withoutUnitScope(lowerStr(copy(t, i + 1, pos_ - i)));
  e := pos('.', before);
  if (e > 0) and isUnitScope(copy(before, 1, e - 1)) then
    before := ''; { (the scope alone) }
  while true do
  begin
    while (i > 0) and isSpaceCh(ch(t, i - 1)) do
      i := i - 1;
    if i = 0 then
      exit(false);
    if ch(t, i - 1) = ',' then
    begin
      i := i - 1;
      while (i > 0) and isSpaceCh(ch(t, i - 1)) do
        i := i - 1;
      e := i;
      while (i > 0) and (isWordCh(ch(t, i - 1)) or (ch(t, i - 1) = '.')) do
        i := i - 1;
      if i = e then
        exit(false);
      continue;
    end;
    e := i;
    while (i > 0) and isWordCh(ch(t, i - 1)) do
      i := i - 1;
    exit(lowerStr(copy(t, i + 1, e - i)) = 'uses');
  end;
end;

function lspCompletionKind(k: TSymKind): longint;
begin
  case k of
    skProgram, skUnit: lspCompletionKind := 9;
    skRoutine: lspCompletionKind := 3;
    skMethod: lspCompletionKind := 2;
    skConstructor: lspCompletionKind := 4;
    skVar, skParam, skLabel: lspCompletionKind := 6;
    skConst: lspCompletionKind := 21;
    skType, skClass: lspCompletionKind := 7;
    skRecord: lspCompletionKind := 22;
    skInterface: lspCompletionKind := 8;
    skEnum: lspCompletionKind := 13;
    skEnumMember: lspCompletionKind := 20;
    skField: lspCompletionKind := 5;
    skProperty: lspCompletionKind := 10;
  else
    lspCompletionKind := 1;
  end;
end;

{ --- Units: what their interfaces declare (pcrefactor), for adding a unit
  to uses --- }

type
  PUnitInfo = ^TUnitInfo;
  TUnitInfo = record
    path: string;
    stamp: int64;
    ui: PUnitInterface;
    lower: string; { its names in lower case, each between bars }
    lowerNames: TPtrList; { PName: the same }
    { not to be removed from uses though nothing of it is used: it has an
      initialization section, or an include file (names the scan misses) }
    keep: boolean;
  end;

  PLongintCell = ^longint;

var
  unitCache: TPtrList; { PUnitInfo }

{ the unit at path (its text as the editor has it, else the file's), read
  again when it changed; nil if it cannot be read }
function unitInfoOf(const path: string): PUnitInfo;
var
  doc: PDoc;
  z, tx: string;
  stamp, len: int64;
  data: PCharArray;
  u: PUnitInfo;
  i, j: longint;
begin
  unitInfoOf := nil;
  doc := findDoc(path);
  z := path + #0;
  if doc <> nil then
  begin
    if length(doc^.text) = 0 then
      stamp := p3HashBytes(@z[1], 0)
    else
      stamp := p3HashBytes(@doc^.text[1], length(doc^.text));
  end
  else
  begin
    if not sysIsRegularFile(path) then
      exit;
    stamp := p3HashFile(@z[1]);
  end;
  u := nil;
  for i := 0 to unitCache.count - 1 do
    if PUnitInfo(listGet(unitCache, i))^.path = path then
      u := PUnitInfo(listGet(unitCache, i));
  if (u <> nil) and (u^.stamp = stamp) and (u^.ui <> nil) then
    exit(u);
  if doc <> nil then
    tx := doc^.text
  else
  begin
    if not sysReadFile(path, data, len) then
      exit;
    setlength(tx, len);
    for j := 1 to len do
      tx[j] := data^[j - 1];
  end;
  if u = nil then
  begin
    u := PUnitInfo(arenaAlloc(sizeof(TUnitInfo)));
    u^.path := path;
    listAdd(unitCache, u);
  end;
  u^.stamp := stamp;
  u^.ui := scanUnitInterface(tx);
  u^.lower := '|';
  listInit(u^.lowerNames);
  for j := 0 to u^.ui^.names.count - 1 do
  begin
    u^.lower := u^.lower + lowerStr(nameStr(PName(listGet(u^.ui^.names, j)))) + '|';
    listAdd(u^.lowerNames, intern(lowerStr(nameStr(PName(listGet(u^.ui^.names, j))))));
  end;
  z := lowerStr(tx);
  u^.keep := hasInitialization(tx) or (pos('{$i ', z) > 0) or (pos('{$include ', z) > 0);
  unitInfoOf := u;
end;

{ the units file_'s analysis can name in uses (the directories it searched,
  the first of a name only), not file_ itself: PUnitInfo, in order }
procedure unitsFor(const file_: string; var units: TPtrList);
var
  idx: PSymbolIndex;
  fileNo, i, start, at, nDirs: longint;
  dirs: array of string;
  seen, listing, line, p2, base: string;
  u: PUnitInfo;
begin
  listInit(units);
  idx := indexFor(file_, fileNo);
  nDirs := 0;
  if idx <> nil then
  begin
    setlength(dirs, indexNumSearchDirs(idx) + 1);
    for i := 0 to indexNumSearchDirs(idx) - 1 do
    begin
      dirs[nDirs] := indexSearchDir(idx, i);
      nDirs := nDirs + 1;
    end;
    if indexLibraryDir(idx) <> '' then
    begin
      dirs[nDirs] := indexLibraryDir(idx);
      nDirs := nDirs + 1;
    end;
  end
  else
  begin
    setlength(dirs, 1);
    dirs[0] := pathDirName(file_);
    nDirs := 1;
  end;
  base := copy(file_, sysLastPathSep(file_) + 1, length(file_));
  seen := '|' + lowerStr(copy(base, 1, length(base) - length(extensionOf(base)))) + '|';
  for i := 0 to nDirs - 1 do
  begin
    listing := sysListUnits(dirs[i]);
    start := 1;
    for at := 1 to length(listing) do
      if listing[at] = #10 then
      begin
        line := copy(listing, start, at - start);
        start := at + 1;
        base := lowerStr(copy(line, 1, length(line) - length(extensionOf(line))));
        if pos('|' + base + '|', seen) > 0 then
          continue;
        seen := seen + base + '|';
        p2 := absolutePath(dirs[i] + '/' + line);
        u := unitInfoOf(p2);
        if (u <> nil) and (u^.ui^.name <> '') then
          listAdd(units, u);
      end;
  end;
end;

{ The compiler's answer to a completion question about the file path whose
  text is text (the other open files as they are), or nil. }
function askCompiler(const path, text, what, placeholder: string; offset: longint): PJVal;
var
  req, ov, q, reply_: PJVal;
  i: longint;
  d: PDoc;
  noDirs: TPtrList;
begin
  askCompiler := nil;
  req := jObj;
  ov := jObj;
  for i := 0 to docs.count - 1 do
  begin
    d := PDoc(listGet(docs, i));
    jSet(ov, d^.path, jStr(d^.text));
  end;
  jSet(ov, path, jStr(text));
  jSet(req, 'overlay', ov);
  q := jObj;
  jSet(q, 'what', jStr(what));
  jSet(q, 'file', jStr(path));
  jSet(q, 'offset', jInt(offset));
  jSet(q, 'placeholder', jStr(placeholder));
  jSet(req, 'completion', q);
  listInit(noDirs);
  reply_ := runChild(path, noDirs, req);
  if reply_ = nil then
    exit;
  q := jGet(reply_, 'completion');
  if jIsKind(q, jkObject) then
    askCompiler := q;
end;

{ the document and the offset of a completion request; false if there is none }
function completionTarget(params: PJVal; var d: PDoc; var path: string;
                          var off: longint): boolean;
var
  td, pos_: PJVal;
  p: TPosition;
  s: string;
begin
  completionTarget := false;
  td := jGet(params, 'textDocument');
  pos_ := jGet(params, 'position');
  if not jIsKind(td, jkObject) or not jIsKind(pos_, jkObject) then
    exit;
  if not jIsKind(jGet(td, 'uri'), jkString) then
    exit;
  if not uriToPath(jAsString(jGet(td, 'uri'), ''), path) then
    exit;
  path := keyOf(path);
  d := findDoc(path);
  if d = nil then
    exit;
  p.line := jAsInt(jGet(pos_, 'line'), 0);
  p.character := jAsInt(jGet(pos_, 'character'), 0);
  s := d^.text;
  if length(s) = 0 then
    off := 0
  else
    off := offsetAt(PCharArray(@s[1]), length(s), p, utf16);
  completionTarget := true;
end;

function completion(params: PJVal): PJVal;
var
  d: PDoc;
  path, ext, t, text, what, placeholder, before: string;
  off, wordBegin, wordEnd, lineBegin, open_, i, j, after: longint;
  lineEnd, incomplete: boolean;
  ans, items, o, res, it, rg, edits: PJVal;
  k: TSymKind;
  detail, labels, prefix, used, name, lw: string;
  units, imports: TPtrList;
  u: PUnitInfo;
  ed: PTextEdit;
begin
  completion := jNull;
  if not completionTarget(params, d, path, off) then
    exit;
  ext := extensionOf(path);
  if (ext <> '.pas') and (ext <> '.pp') then
    exit;
  t := d^.text;
  res := jObj;
  jSet(res, 'isIncomplete', jBool(false));
  jSet(res, 'items', jArr);
  completion := res;
  if inCommentOrString(t, off) then
    exit;
  wordBegin := off;
  wordEnd := off;
  while (wordBegin > 0) and isWordCh(ch(t, wordBegin - 1)) do
    wordBegin := wordBegin - 1;
  while (wordEnd < length(t)) and isWordCh(ch(t, wordEnd)) do
    wordEnd := wordEnd + 1;
  text := t;
  placeholder := '';
  if inUsesClause(t, wordBegin, before) then
  begin
    what := 'uses';
    placeholder := before;
  end
  else if (wordBegin > 0) and (ch(t, wordBegin - 1) = '.') and
          ((wordBegin < 2) or (ch(t, wordBegin - 2) <> '.')) then
  begin
    { a member: put a name of our own in its place, so the expression parses }
    what := 'member';
    placeholder := '__p3c';
    off := wordBegin;
    { at the end of a line outside parentheses it is a statement of its own,
      and the next line's is not yet separated from it: add the ';' }
    lineBegin := wordBegin;
    while (lineBegin > 0) and (ch(t, lineBegin - 1) <> #10) do
      lineBegin := lineBegin - 1;
    open_ := 0;
    for i := lineBegin to wordBegin - 1 do
      if (ch(t, i) = '(') or (ch(t, i) = '[') then
        open_ := open_ + 1
      else if (ch(t, i) = ')') or (ch(t, i) = ']') then
        open_ := open_ - 1;
    after := wordEnd;
    while (after < length(t)) and ((ch(t, after) = ' ') or (ch(t, after) = #9)) do
      after := after + 1;
    lineEnd := (after >= length(t)) or (ch(t, after) = #10) or (ch(t, after) = #13);
    text := copy(t, 1, wordBegin) + placeholder;
    if lineEnd and (open_ <= 0) then
      text := text + ';';
    text := text + copy(t, wordEnd + 1, length(t));
  end
  else
    what := 'scope';
  ans := askCompiler(path, text, what, placeholder, off);
  if ans = nil then
    exit;
  items := jArr;
  labels := '|';
  it := jGet(ans, 'items');
  if jIsKind(it, jkArray) then
    for i := 0 to jCount(it) - 1 do
    begin
      o := PJVal(listGet(it^.items, i));
      k := TSymKind(jAsInt(jGet(o, 'kind'), 0));
      detail := jAsString(jGet(o, 'detail'), '');
      after := lspCompletionKind(k);
      lineBegin := 0;
      res := jObj;
      jSet(res, 'label', jStr(jAsString(jGet(o, 'label'), '')));
      jSet(res, 'kind', jInt(after));
      if detail <> '' then
        jSet(res, 'detail', jStr(detail));
      jAdd(items, res);
      labels := labels + lowerStr(jAsString(jGet(o, 'label'), '')) + '|';
    end;
  incomplete := false;
  { Auto-import: the names of the units not used yet that start as the word
    typed so far, with the edit that adds the unit to uses. Without a word,
    none (and the client asks again once there is one). }
  if what = 'scope' then
  begin
    prefix := lowerStr(copy(t, wordBegin + 1, off - wordBegin));
    if prefix = '' then
      incomplete := true
    else
    begin
      used := usedUnits(t);
      unitsFor(keyOf(path), units);
      listInit(imports);
      for i := 0 to units.count - 1 do
      begin
        u := PUnitInfo(listGet(units, i));
        if pos('|' + lowerStr(u^.ui^.name) + '|', used) > 0 then
          continue;
        ed := nil;
        for j := 0 to u^.ui^.names.count - 1 do
        begin
          name := nameStr(PName(listGet(u^.ui^.names, j)));
          lw := lowerStr(name);
          if (copy(lw, 1, length(prefix)) <> prefix) or (pos('|' + lw + '|', labels) > 0) then
            continue;
          labels := labels + lw + '|';
          if ed = nil then
          begin
            ed := addToUses(t, wordBegin, u^.ui^.name);
            if ed = nil then
              break;
          end;
          case u^.ui^.kinds[j + 1] of
            'r': k := skRoutine;
            't': k := skType;
            'e': k := skEnumMember;
            'v': k := skVar;
          else
            k := skConst;
          end;
          res := jObj;
          jSet(res, 'label', jStr(name));
          jSet(res, 'kind', jInt(lspCompletionKind(k)));
          jSet(res, 'detail', jStr('uses ' + u^.ui^.name));
          jSet(res, 'sortText', jStr('~' + lw));
          o := jObj;
          rg := jObj;
          jSet(rg, 'start', posJson(posOf(t, ed^.b)));
          jSet(rg, 'end', posJson(posOf(t, ed^.e)));
          jSet(o, 'range', rg);
          jSet(o, 'newText', jStr(ed^.newText));
          edits := jArr;
          jAdd(edits, o);
          jSet(res, 'additionalTextEdits', edits);
          listAdd(imports, res);
        end;
      end;
      { by sortText (insertion: the list is short) }
      for i := 1 to imports.count - 1 do
      begin
        j := i;
        while (j > 0) and (jAsString(jGet(PJVal(listGet(imports, j - 1)), 'sortText'), '') >
                           jAsString(jGet(PJVal(listGet(imports, j)), 'sortText'), '')) do
        begin
          o := PJVal(listGet(imports, j - 1));
          listSet(imports, j - 1, listGet(imports, j));
          listSet(imports, j, o);
          j := j - 1;
        end;
      end;
      for i := 0 to imports.count - 1 do
        jAdd(items, PJVal(listGet(imports, i)));
    end;
  end;
  res := jObj;
  jSet(res, 'isIncomplete', jBool(incomplete));
  jSet(res, 'items', items);
  completion := res;
end;

function signatureHelp(params: PJVal): PJVal;
var
  d: PDoc;
  path, t, text: string;
  off, paren, depth, i, calleeEnd, active, cut: longint;
  str: boolean;
  c: char;
  ans, sigs, outSigs, o, ps, outPs, pr, res: PJVal;
  j: longint;
begin
  signatureHelp := jNull;
  if not completionTarget(params, d, path, off) then
    exit;
  t := d^.text;
  if inCommentOrString(t, off) then
    exit;
  { the '(' of the call the cursor is in }
  paren := -1;
  depth := 0;
  i := off;
  while (i > 0) and (off - i < 4000) do
  begin
    c := ch(t, i - 1);
    if c = ')' then
      depth := depth + 1
    else if c = '(' then
    begin
      if depth = 0 then
      begin
        paren := i - 1;
        break;
      end;
      depth := depth - 1;
    end
    else if (c = ';') and (depth = 0) then
      break;
    i := i - 1;
  end;
  if paren < 0 then
    exit;
  { the name before it }
  calleeEnd := paren;
  while (calleeEnd > 0) and ((ch(t, calleeEnd - 1) = ' ') or (ch(t, calleeEnd - 1) = #9)) do
    calleeEnd := calleeEnd - 1;
  if (calleeEnd = 0) or not isWordCh(ch(t, calleeEnd - 1)) then
    exit;
  { the active parameter: the commas of this level before the cursor }
  active := 0;
  depth := 0;
  str := false;
  for i := paren + 1 to off - 1 do
  begin
    c := ch(t, i);
    if c = '''' then
      str := not str
    else if not str then
    begin
      if (c = '(') or (c = '[') then
        depth := depth + 1
      else if (c = ')') or (c = ']') then
        depth := depth - 1
      else if (c = ',') and (depth = 0) then
        active := active + 1;
    end;
  end;
  { the text without the argument list (to its ')' or the end of the statement) }
  cut := paren + 1;
  depth := 1;
  str := false;
  while cut < length(t) do
  begin
    c := ch(t, cut);
    if c = '''' then
      str := not str
    else if not str then
    begin
      if c = '(' then
        depth := depth + 1
      else if c = ')' then
      begin
        depth := depth - 1;
        if depth = 0 then
        begin
          cut := cut + 1;
          break;
        end;
      end
      else if c = ';' then
        break;
    end;
    cut := cut + 1;
  end;
  text := copy(t, 1, paren) + copy(t, cut + 1, length(t));
  ans := askCompiler(path, text, 'signature', '', calleeEnd);
  if ans = nil then
    exit;
  sigs := jGet(ans, 'signatures');
  if not jIsKind(sigs, jkArray) or (jCount(sigs) = 0) then
    exit;
  outSigs := jArr;
  for i := 0 to jCount(sigs) - 1 do
  begin
    o := PJVal(listGet(sigs^.items, i));
    ps := jGet(o, 'params');
    outPs := jArr;
    if jIsKind(ps, jkArray) then
      for j := 0 to jCount(ps) - 1 do
      begin
        pr := PJVal(listGet(ps^.items, j));
        res := jObj;
        jSet(res, 'label', pr);
        jAdd(outPs, res);
      end;
    res := jObj;
    jSet(res, 'label', jStr(jAsString(jGet(o, 'label'), '')));
    jSet(res, 'parameters', outPs);
    jAdd(outSigs, res);
  end;
  res := jObj;
  jSet(res, 'signatures', outSigs);
  jSet(res, 'activeSignature', jInt(0));
  jSet(res, 'activeParameter', jInt(active));
  signatureHelp := res;
end;

{ --- References, highlights, rename, workspace symbols --- }

type
  POccurrence = ^TOccurrence;
  TOccurrence = record
    idx: PSymbolIndex;
    file_, begin_, end_: longint;
    def: boolean;
  end;

  TTarget = record
    idx: PSymbolIndex;
    file_, sym, offset: longint;
    occs: TPtrList; { of POccurrence }
  end;

  PHit = ^THit;
  THit = record
    begin_: longint;
    special: boolean; { in a directive, or in a conditional section }
  end;

  PRankBox = ^TRankBox;
  TRankBox = record
    rank: longint;
    name: string;
    j: PJVal;
  end;

  PNewText = ^TNewText;
  TNewText = record
    path, text: string;
  end;

function baseName(const path: string): string;
begin
  baseName := copy(path, sysLastPathSep(path) + 1, length(path));
end;

function symKey(idx: PSymbolIndex; s: PSymbol): string;
begin
  symKey := indexFileName(idx, s^.file_) + '#' + intToStr(s^.nameBegin);
end;

function isDigitCh(c: char): boolean;
begin
  isDigitCh := (c >= '0') and (c <= '9');
end;

{ The places name is written as a word of t outside strings and comments (a
  directive's text counts, with the conditional sections). }
procedure scanWords(const t, name: string; var hits: TPtrList);
var
  cond, i, n, j, k, w: longint;
  c: char;
  d: string;

  procedure words(b, e: longint; special: boolean);
  var
    kk, ww: longint;
    h: PHit;
  begin
    kk := b;
    while kk < e do
    begin
      if isWordCh(ch(t, kk)) then
      begin
        ww := kk;
        while (kk < e) and isWordCh(ch(t, kk)) do
          kk := kk + 1;
        if not isDigitCh(ch(t, ww)) and (lowerStr(copy(t, ww + 1, kk - ww)) = lowerStr(name)) then
        begin
          h := PHit(arenaAlloc(sizeof(THit)));
          h^.begin_ := ww;
          h^.special := special;
          listAdd(hits, h);
        end;
      end
      else
        kk := kk + 1;
    end;
  end;

  procedure addHit(at: longint; special: boolean);
  var
    h: PHit;
  begin
    h := PHit(arenaAlloc(sizeof(THit)));
    h^.begin_ := at;
    h^.special := special;
    listAdd(hits, h);
  end;

begin
  listInit(hits);
  cond := 0;
  i := 0;
  n := length(t);
  while i < n do
  begin
    c := ch(t, i);
    if c = '''' then
    begin
      j := i + 1;
      while (j < n) and (ch(t, j) <> '''') and (ch(t, j) <> #10) do
        j := j + 1;
      i := j + 1;
    end
    else if (c = '/') and (i + 1 < n) and (ch(t, i + 1) = '/') then
    begin
      j := findChar(t, #10, i);
      if j < 0 then
        i := n
      else
        i := j;
    end
    else if c = '{' then
    begin
      j := findChar(t, '}', i);
      if j < 0 then
        j := n - 1;
      if (i + 1 < n) and (ch(t, i + 1) = '$') then
      begin
        d := lowerStr(copy(t, i + 3, j - (i + 2)));
        if (copy(d, 1, 5) = 'endif') or (copy(d, 1, 5) = 'ifend') then
        begin
          cond := cond - 1;
          if cond < 0 then
            cond := 0;
        end
        else if copy(d, 1, 2) = 'if' then
          cond := cond + 1;
        words(i + 2, j, true);
      end;
      i := j + 1;
    end
    else if (c = '(') and (i + 1 < n) and (ch(t, i + 1) = '*') then
    begin
      j := findText(t, '*)', i + 2);
      if j < 0 then
        i := n
      else
        i := j + 2;
    end
    else if isWordCh(c) then
    begin
      k := i;
      while (k < n) and isWordCh(ch(t, k)) do
        k := k + 1;
      if not isDigitCh(c) and (lowerStr(copy(t, i + 1, k - i)) = lowerStr(name)) then
        addHit(i, cond > 0);
      i := k;
    end
    else
      i := i + 1;
  end;
  w := 0;
  if w = 1 then
    exit;
end;

function lineNumberOf(const t: string; off: longint): string;
var
  i, n: longint;
begin
  n := 1;
  for i := 0 to off - 1 do
    if (i < length(t)) and (ch(t, i) = #10) then
      n := n + 1;
  lineNumberOf := intToStr(n);
end;

{ the indexes of the open files and of the projects, each once, by the name
  of its root }
procedure allIndexes(var l: TPtrList);
var
  names: TPtrList;
  i, j, at: longint;
  tmp: pointer;
  box: PIndexBox;
  dup: boolean;
begin
  listInit(l);
  listInit(names);
  for i := 0 to indexRoots.count - 1 do
  begin
    listAdd(names, listGet(indexRoots, i));
    at := names.count - 1;
    while (at > 0) and (nameStr(PName(listGet(names, at - 1))) > nameStr(PName(listGet(names, at)))) do
    begin
      tmp := listGet(names, at);
      listSet(names, at, listGet(names, at - 1));
      listSet(names, at - 1, tmp);
      at := at - 1;
    end;
  end;
  for i := 0 to names.count - 1 do
  begin
    box := PIndexBox(mapGet(indexes, PName(listGet(names, i))^.id));
    if (box = nil) or (box^.idx = nil) then
      continue;
    dup := false;
    for j := 0 to l.count - 1 do
      if listGet(l, j) = pointer(box^.idx) then
        dup := true;
    if not dup then
      listAdd(l, box^.idx);
  end;
  listFree(names);
end;

{ the main program of the project the file belongs to (its p3.json says), or '' }
function projectMain(const file_: string): string;
var
  dir, pj, up, m: string;
  data: PCharArray;
  len: int64;
  v: PJVal;
  err: string;
begin
  projectMain := '';
  dir := pathDirName(file_);
  while dir <> '' do
  begin
    pj := dir + '/p3.json';
    if sysFileExists(pj) then
    begin
      if not sysReadFile(pj, data, len) then
        exit;
      skipBytes(data, len, byteOrderMark(data, len));
      if not jParse(data, len, v, err) or not jIsKind(v, jkObject) then
        exit;
      if not jIsKind(jGet(v, 'main'), jkString) then
        exit;
      m := absolutePath(dir + '/' + jAsString(jGet(v, 'main'), ''));
      if sysFileExists(m) then
        projectMain := m;
      exit;
    end;
    up := pathDirName(dir);
    if (up = dir) or (up = '') then
      break;
    dir := up;
  end;
end;

procedure collectRoots(var open_, project: TPtrList);
var
  i, j, at: longint;
  ext, m: string;
  mains: TPtrList; { of PName, in order found, distinct }
  dup: boolean;
  tmp: pointer;

  procedure addMain(const mm: string);
  var
    q: longint;
    seen: boolean;
  begin
    if mm = '' then
      exit;
    seen := false;
    for q := 0 to mains.count - 1 do
      if nameStr(PName(listGet(mains, q))) = mm then
        seen := true;
    if not seen then
      listAdd(mains, intern(mm));
  end;

begin
  listInit(open_);
  listInit(project);
  listInit(mains);
  for i := 0 to docs.count - 1 do
  begin
    ext := extensionOf(PDoc(listGet(docs, i))^.path);
    if (ext = '.pas') or (ext = '.pp') then
    begin
      listAdd(open_, intern(PDoc(listGet(docs, i))^.path));
      at := open_.count - 1;
      while (at > 0) and (nameStr(PName(listGet(open_, at - 1))) > nameStr(PName(listGet(open_, at)))) do
      begin
        tmp := listGet(open_, at);
        listSet(open_, at, listGet(open_, at - 1));
        listSet(open_, at - 1, tmp);
        at := at - 1;
      end;
    end;
  end;
  for i := 0 to open_.count - 1 do
    addMain(projectMain(nameStr(PName(listGet(open_, i)))));
  for i := 0 to workspaceFolders.count - 1 do
    addMain(projectMain(nameStr(PName(listGet(workspaceFolders, i))) + '/x'));
  { (sorted, as a std::set is) }
  for i := 1 to mains.count - 1 do
  begin
    j := i;
    while (j > 0) and (nameStr(PName(listGet(mains, j - 1))) > nameStr(PName(listGet(mains, j)))) do
    begin
      tmp := listGet(mains, j);
      listSet(mains, j, listGet(mains, j - 1));
      listSet(mains, j - 1, tmp);
      j := j - 1;
    end;
  end;
  for i := 0 to mains.count - 1 do
  begin
    dup := findDoc(nameStr(PName(listGet(mains, i)))) <> nil;
    if not dup then
      listAdd(project, listGet(mains, i));
  end;
  listFree(mains);
end;

{ The projects' main programs that are not open, analysed for what they know
  and publishing nothing. }
procedure analyseProjects;
var
  open_, project: TPtrList;
  i: longint;
  root: string;
  idx: PSymbolIndex;
  noDirs: TPtrList;
  diags: PJVal;
begin
  if not projectsStale then
    exit;
  projectsStale := false;
  listInit(noDirs);
  collectRoots(open_, project);
  for i := 0 to project.count - 1 do
  begin
    root := nameStr(PName(listGet(project, i)));
    diags := analyse(root, noDirs, true, idx);
    if idx <> nil then
      putIndex(root, idx);
  end;
end;

procedure addOccurrence(var t: TTarget; var seen: TIntMap; idx: PSymbolIndex;
                        f, b, e: longint; def: boolean);
var
  k: PName;
  o: POccurrence;
begin
  k := intern(indexFileName(idx, f) + '#' + intToStr(b));
  if mapHas(seen, k^.id) then
    exit;
  mapPut(seen, k^.id, @seen);
  o := POccurrence(arenaAlloc(sizeof(TOccurrence)));
  o^.idx := idx;
  o^.file_ := f;
  o^.begin_ := b;
  o^.end_ := e;
  o^.def := def;
  listAdd(t.occs, o);
end;

function findTarget(params: PJVal; var t: TTarget): boolean;
var
  file_, off, s, i, j, k: longint;
  idx: PSymbolIndex;
  r: PReference;
  idxs: TPtrList;
  keys, seen: TIntMap;
  changed, hasA, hasB: boolean;
  sy, ov: PSymbol;
  ix: PSymbolIndex;
  match: array of boolean;
  rf: PReference;
begin
  findTarget := false;
  if not queryTarget(params, idx, file_, off, true) then
    exit;
  r := indexReferenceAt(idx, file_, off);
  if r <> nil then
    s := r^.sym
  else
    s := indexDeclarationAt(idx, file_, off);
  if s < 0 then
    exit;
  t.idx := idx;
  t.file_ := file_;
  t.sym := s;
  t.offset := off;
  listInit(t.occs);
  { the symbol, and the methods it overrides or is overridden by }
  allIndexes(idxs);
  mapInit(keys);
  mapInit(seen);
  mapPut(keys, intern(symKey(idx, indexSymbol(idx, s)))^.id, @keys);
  changed := true;
  while changed do
  begin
    changed := false;
    for i := 0 to idxs.count - 1 do
    begin
      ix := PSymbolIndex(listGet(idxs, i));
      for j := 0 to indexNumSymbols(ix) - 1 do
      begin
        sy := indexSymbol(ix, j);
        if sy^.overrides < 0 then
          continue;
        ov := indexSymbol(ix, sy^.overrides);
        hasA := mapHas(keys, intern(symKey(ix, sy))^.id);
        hasB := mapHas(keys, intern(symKey(ix, ov))^.id);
        if hasA and not hasB then
        begin
          mapPut(keys, intern(symKey(ix, ov))^.id, @keys);
          changed := true;
        end
        else if hasB and not hasA then
        begin
          mapPut(keys, intern(symKey(ix, sy))^.id, @keys);
          changed := true;
        end;
      end;
    end;
  end;
  for i := 0 to idxs.count - 1 do
  begin
    ix := PSymbolIndex(listGet(idxs, i));
    setlength(match, indexNumSymbols(ix));
    for k := 0 to indexNumSymbols(ix) - 1 do
    begin
      sy := indexSymbol(ix, k);
      match[k] := mapHas(keys, intern(symKey(ix, sy))^.id);
      if match[k] then
        addOccurrence(t, seen, ix, sy^.file_, sy^.nameBegin, sy^.nameEnd, true);
    end;
    for k := 0 to indexNumRefs(ix) - 1 do
    begin
      rf := indexRef(ix, k);
      if match[rf^.sym] then
        addOccurrence(t, seen, ix, rf^.file_, rf^.begin_, rf^.end_, false);
    end;
  end;
  findTarget := true;
end;

function references(params: PJVal): PJVal;
var
  t: TTarget;
  withDecl: boolean;
  ctx, out_, loc, rg: PJVal;
  i: longint;
  o: POccurrence;
begin
  references := jNull;
  if not findTarget(params, t) then
    exit;
  withDecl := true;
  ctx := jGet(params, 'context');
  if jIsKind(ctx, jkObject) then
    withDecl := jAsBool(jGet(ctx, 'includeDeclaration'), true);
  out_ := jArr;
  for i := 0 to t.occs.count - 1 do
  begin
    o := POccurrence(listGet(t.occs, i));
    if o^.def and not withDecl then
      continue;
    rg := rangeOf(o^.idx, o^.file_, o^.begin_, o^.end_);
    if rg = nil then
      continue;
    loc := jObj;
    jSet(loc, 'uri', jStr(pathToUri(indexFileName(o^.idx, o^.file_))));
    jSet(loc, 'range', rg);
    jAdd(out_, loc);
  end;
  references := out_;
end;

function documentHighlight(params: PJVal): PJVal;
var
  t: TTarget;
  here: string;
  out_, h, rg: PJVal;
  i: longint;
  o: POccurrence;
begin
  documentHighlight := jNull;
  if not findTarget(params, t) then
    exit;
  here := indexFileName(t.idx, t.file_);
  out_ := jArr;
  for i := 0 to t.occs.count - 1 do
  begin
    o := POccurrence(listGet(t.occs, i));
    if indexFileName(o^.idx, o^.file_) <> here then
      continue;
    rg := rangeOf(o^.idx, o^.file_, o^.begin_, o^.end_);
    if rg = nil then
      continue;
    h := jObj;
    jSet(h, 'range', rg);
    if o^.def then
      jSet(h, 'kind', jInt(3))
    else
      jSet(h, 'kind', jInt(2));
    jAdd(out_, h);
  end;
  documentHighlight := out_;
end;

{ the errors (file:line: message) of every root over the open texts, with the
  new texts instead where there are some }
function errorsOf(const roots: TPtrList; const newTexts: TPtrList; var errors: TPtrList): boolean;
var
  i, j, k: longint;
  req, ov, diags, d, b: PJVal;
  reply_: PJVal;
  noDirs: TPtrList;
  doc: PDoc;
  nt: PNewText;
  sb: PStrBox;
  replaced: boolean;
begin
  errorsOf := false;
  listInit(noDirs);
  for i := 0 to roots.count - 1 do
  begin
    req := jObj;
    ov := jObj;
    for j := 0 to docs.count - 1 do
    begin
      doc := PDoc(listGet(docs, j));
      replaced := false;
      for k := 0 to newTexts.count - 1 do
      begin
        nt := PNewText(listGet(newTexts, k));
        if nt^.path = doc^.path then
        begin
          jSet(ov, doc^.path, jStr(nt^.text));
          replaced := true;
        end;
      end;
      if not replaced then
        jSet(ov, doc^.path, jStr(doc^.text));
    end;
    for k := 0 to newTexts.count - 1 do
    begin
      nt := PNewText(listGet(newTexts, k));
      if findDoc(nt^.path) = nil then
        jSet(ov, nt^.path, jStr(nt^.text));
    end;
    jSet(req, 'overlay', ov);
    reply_ := runChild(nameStr(PName(listGet(roots, i))), noDirs, req);
    if reply_ = nil then
      exit;
    diags := jGet(reply_, 'diagnostics');
    if not jIsKind(diags, jkArray) then
      continue;
    for j := 0 to jCount(diags) - 1 do
    begin
      d := PJVal(listGet(diags^.items, j));
      if jAsInt(jGet(d, 'severity'), 1) <> 1 then
        continue;
      b := jGet(d, 'begin');
      sb := PStrBox(arenaAlloc(sizeof(TStrBox)));
      sb^.s := baseName(jAsString(jGet(d, 'path'), '')) + ':' +
               intToStr(jAsInt(jGet(b, 'line'), 0) + 1) + ': ' +
               jAsString(jGet(d, 'message'), '');
      listAdd(errors, sb);
    end;
  end;
  errorsOf := true;
end;

function hasError(const l: TPtrList; const s: string): boolean;
var
  i: longint;
begin
  hasError := false;
  for i := 0 to l.count - 1 do
    if PStrBox(listGet(l, i))^.s = s then
      exit(true);
end;

function afterColon(const s: string): string;
var
  i: longint;
begin
  for i := 1 to length(s) - 1 do
    if (s[i] = ':') and (s[i + 1] = ' ') then
      exit(copy(s, i + 2, length(s)));
  afterColon := s;
end;

function beforeColon(const s: string): string;
var
  i: longint;
begin
  for i := 1 to length(s) do
    if s[i] = ':' then
      exit(copy(s, 1, i - 1));
  beforeColon := s;
end;

{ why the project would have errors it does not have with the new texts
  (PNewText; what would do it), or '' (errors whose message starts with
  one of ignored, PStrBox, do not count) }
function newErrorProblem(const newTexts, ignored: TPtrList; const what: string): string;
var
  open_, project, roots, emptyTexts, errBefore, errAfter: TPtrList;
  i, j: longint;
  msg, m: string;
  old_: boolean;
begin
  newErrorProblem := '';
  collectRoots(open_, project);
  listInit(roots);
  for i := 0 to open_.count - 1 do
    listAdd(roots, listGet(open_, i));
  for i := 0 to project.count - 1 do
    listAdd(roots, listGet(project, i));
  listInit(emptyTexts);
  listInit(errBefore);
  listInit(errAfter);
  if not errorsOf(roots, emptyTexts, errBefore) or not errorsOf(roots, newTexts, errAfter) then
    exit('the analysis failed');
  for i := 0 to errAfter.count - 1 do
  begin
    msg := PStrBox(listGet(errAfter, i))^.s;
    if hasError(errBefore, msg) then
      continue;
    old_ := false;
    for j := 0 to errBefore.count - 1 do
      if (beforeColon(PStrBox(listGet(errBefore, j))^.s) = beforeColon(msg)) and
         (afterColon(PStrBox(listGet(errBefore, j))^.s) = afterColon(msg)) then
        old_ := true;
    m := afterColon(msg);
    for j := 0 to ignored.count - 1 do
      if copy(m, 1, length(PStrBox(listGet(ignored, j))^.s)) = PStrBox(listGet(ignored, j))^.s then
        old_ := true;
    if not old_ then
      exit(what + ' would make the project fail to compile (' + msg + ')');
  end;
end;

function newStrBox(const s: string): PStrBox;
var
  b: PStrBox;
begin
  b := PStrBox(arenaAlloc(sizeof(TStrBox)));
  b^.s := s;
  newStrBox := b;
end;

{ Why renaming the target to newName cannot be done ('' if it can); the new
  texts of the files to edit go to newTexts (of PNewText). }
{ the extension of a path's file name ('.pas'), and its name without it }
function pathExtOf(const path: string): string;
var
  k: longint;
begin
  pathExtOf := '';
  k := length(path);
  while (k > 0) and (path[k] <> '/') do
  begin
    if path[k] = '.' then
      exit(copy(path, k, length(path) - k + 1));
    k := k - 1;
  end;
end;

function pathStemOf(const path: string): string;
var
  n: string;
begin
  n := baseName(path);
  pathStemOf := copy(n, 1, length(n) - length(pathExtOf(path)));
end;

{ why t cannot be renamed to newName, or '' if it can (the edits made); a
  unit is renamed with its file, given allowUnit: unitPath is its new path
  (if '', set to the unit's directory, newName and its extension) }
function renameProblem(var t: TTarget; const newName: string; var newTexts: TPtrList; allowUnit: boolean;
                       var unitPath: string): string;
var
  idx: PSymbolIndex;
  sym, o: PSymbol;
  defPath, path, text, ext, dirName, listing, line, p2, tx, part, rest: string;
  valid: boolean;
  i, j, k, at, start, lenL: longint;
  files, hits, here, all, idxs, none, dirs, moved: TPtrList;
  oc, any_: POccurrence;
  h: PHit;
  nt, nt2: PNewText;
  isUnit: boolean;
  known: TIntMap;
  analysed: TIntMap;
  doc: PDoc;
  data: PCharArray;
  len: int64;
  ix: PSymbolIndex;
  sb: PStrBox;
  tmp: pointer;
  c: char;

  procedure addFile(const p: string);
  var
    q: longint;
  begin
    for q := 0 to files.count - 1 do
      if nameStr(PName(listGet(files, q))) = p then
        exit;
    listAdd(files, intern(p));
  end;

begin
  idx := t.idx;
  sym := indexSymbol(idx, t.sym);
  defPath := indexFileName(idx, sym^.file_);
  renameProblem := '';
  isUnit := sym^.kind = skUnit;
  if (sym^.kind = skProgram) or (isUnit and not allowUnit) then
    exit('a unit or program is named by its file; rename the file and the heading by hand');
  if (indexLibraryDir(idx) <> '') and (copy(defPath, 1, length(indexLibraryDir(idx))) = indexLibraryDir(idx)) then
    exit('''' + sym^.name + ''' is declared in p3''s unit library, which a project does not edit');
  if isUnit and (lowerStr(pathStemOf(defPath)) <> lowerStr(sym^.name)) then
    exit('the file of unit ''' + sym^.name + ''' is not named after it; rename the file and the heading by hand');
  if newName = '' then
    exit('');
  { a name; a unit's may have parts (Acme.Net.Http) }
  rest := newName;
  repeat
    i := 0;
    if isUnit then
      i := pos('.', rest);
    if i > 0 then
    begin
      part := copy(rest, 1, i - 1);
      rest := copy(rest, i + 1, length(rest));
    end
    else
      part := rest;
    valid := (part <> '') and not isDigitCh(part[1]);
    for j := 1 to length(part) do
      valid := valid and isWordCh(part[j]);
    if not valid then
      exit('''' + newName + ''' is not an identifier');
    if lexIsKeyword(lowerStr(part), lmObjFPC) then
      exit('''' + part + ''' is a reserved word');
  until i = 0;
  { a unit: its new file, and no other unit of the name }
  if isUnit then
  begin
    if unitPath = '' then
      unitPath := keyOf(pathJoin(pathDirName(defPath), newName + pathExtOf(defPath)));
    listInit(dirs);
    for i := 0 to indexNumSearchDirs(idx) - 1 do
      listAdd(dirs, intern(indexSearchDir(idx, i)));
    listAdd(dirs, intern(pathDirName(defPath)));
    if indexLibraryDir(idx) <> '' then
      listAdd(dirs, intern(indexLibraryDir(idx)));
    for i := 0 to dirs.count - 1 do
      for j := 1 to 2 do
      begin
        if j = 1 then
          p2 := pathJoin(nameStr(PName(listGet(dirs, i))), newName + '.pas')
        else
          p2 := pathJoin(nameStr(PName(listGet(dirs, i))), newName + '.pp');
        if (sysFileExists(p2) or (findDoc(keyOf(p2)) <> nil)) and (lowerStr(keyOf(p2)) <> lowerStr(defPath)) then
          exit('there is already a unit named ''' + newName + ''' (' + baseName(p2) + ')');
      end;
  end;
  { the same scope }
  for k := 0 to indexNumSymbols(idx) - 1 do
  begin
    o := indexSymbol(idx, k);
    if (k <> t.sym) and (o^.file_ = sym^.file_) and (o^.parent = sym^.parent) and o^.inOutline and
       (lowerStr(o^.name) = lowerStr(newName)) then
      exit('''' + newName + ''' is already declared in the same scope');
  end;
  { the files to edit: not changed since they were analysed }
  listInit(files);
  for i := 0 to t.occs.count - 1 do
  begin
    oc := POccurrence(listGet(t.occs, i));
    path := indexFileName(oc^.idx, oc^.file_);
    addFile(path);
    doc := findDoc(path);
    if (doc <> nil) and (doc^.text <> indexText(oc^.idx, oc^.file_)) then
      exit('''' + baseName(path) + ''' has changes that do not parse; fix them first');
  end;
  { (sorted by name, as a std::set is) }
  for i := 1 to files.count - 1 do
  begin
    j := i;
    while (j > 0) and (nameStr(PName(listGet(files, j - 1))) > nameStr(PName(listGet(files, j)))) do
    begin
      tmp := listGet(files, j);
      listSet(files, j, listGet(files, j - 1));
      listSet(files, j - 1, tmp);
      j := j - 1;
    end;
  end;
  { other places the name is written }
  mapInit(known);
  for i := 0 to t.occs.count - 1 do
  begin
    oc := POccurrence(listGet(t.occs, i));
    mapPut(known, intern(indexFileName(oc^.idx, oc^.file_) + '#' + intToStr(oc^.begin_))^.id, @known);
  end;
  for i := 0 to files.count - 1 do
  begin
    path := nameStr(PName(listGet(files, i)));
    any_ := nil;
    for j := 0 to t.occs.count - 1 do
    begin
      oc := POccurrence(listGet(t.occs, j));
      if (any_ = nil) and (indexFileName(oc^.idx, oc^.file_) = path) then
        any_ := oc;
    end;
    text := indexText(any_^.idx, any_^.file_);
    scanWords(text, sym^.name, hits);
    for j := 0 to hits.count - 1 do
    begin
      h := PHit(listGet(hits, j));
      if h^.special and not mapHas(known, intern(path + '#' + intToStr(h^.begin_))^.id) then
        exit('''' + sym^.name + ''' is also written in ' + baseName(path) + ':' +
             lineNumberOf(text, h^.begin_) +
             ', in a directive or a conditional section, which the analysis does not see');
    end;
  end;
  { units no analysed program uses }
  allIndexes(idxs);
  mapInit(analysed);
  for i := 0 to idxs.count - 1 do
  begin
    ix := PSymbolIndex(listGet(idxs, i));
    for j := 0 to ix^.files.count - 1 do
      mapPut(analysed, PName(listGet(ix^.files, j))^.id, @analysed);
  end;
  for i := 0 to indexNumSearchDirs(idx) - 1 do
  begin
    dirName := indexSearchDir(idx, i);
    listing := sysListUnits(dirName);
    start := 1;
    lenL := length(listing);
    for at := 1 to lenL do
      if listing[at] = #10 then
      begin
        line := copy(listing, start, at - start);
        start := at + 1;
        p2 := absolutePath(dirName + '/' + line);
        if mapHas(analysed, intern(p2)^.id) then
          continue;
        doc := findDoc(p2);
        if doc <> nil then
          tx := doc^.text
        else if sysReadFile(p2, data, len) then
        begin
          setlength(tx, len);
          for j := 1 to len do
            tx[j] := data^[j - 1];
        end
        else
          tx := '';
        scanWords(tx, sym^.name, hits);
        if hits.count > 0 then
          exit('''' + sym^.name + ''' is also written in ' + baseName(p2) +
               ', which no analysed program uses');
      end;
  end;
  { the new texts }
  listInit(newTexts);
  for i := 0 to files.count - 1 do
  begin
    path := nameStr(PName(listGet(files, i)));
    any_ := nil;
    listInit(here);
    for j := 0 to t.occs.count - 1 do
    begin
      oc := POccurrence(listGet(t.occs, j));
      if indexFileName(oc^.idx, oc^.file_) = path then
      begin
        if any_ = nil then
          any_ := oc;
        listAdd(here, oc);
      end;
    end;
    { last first }
    for j := 1 to here.count - 1 do
    begin
      k := j;
      while (k > 0) and (POccurrence(listGet(here, k - 1))^.begin_ < POccurrence(listGet(here, k))^.begin_) do
      begin
        tmp := listGet(here, k);
        listSet(here, k, listGet(here, k - 1));
        listSet(here, k - 1, tmp);
        k := k - 1;
      end;
    end;
    text := indexText(any_^.idx, any_^.file_);
    for j := 0 to here.count - 1 do
    begin
      oc := POccurrence(listGet(here, j));
      text := copy(text, 1, oc^.begin_) + newName + copy(text, oc^.end_ + 1, length(text));
    end;
    nt := PNewText(arenaAlloc(sizeof(TNewText)));
    nt^.path := path;
    nt^.text := text;
    listAdd(newTexts, nt);
  end;
  { and the project still has no errors it did not have (a unit's text at
    its new path) }
  listInit(none);
  if isUnit then
  begin
    listInit(moved);
    for i := 0 to newTexts.count - 1 do
    begin
      nt := PNewText(listGet(newTexts, i));
      if nt^.path = defPath then
      begin
        nt2 := PNewText(arenaAlloc(sizeof(TNewText)));
        nt2^.path := unitPath;
        nt2^.text := nt^.text;
        listAdd(moved, nt2);
      end
      else
        listAdd(moved, nt);
    end;
    exit(newErrorProblem(moved, none, 'renaming it'));
  end;
  renameProblem := newErrorProblem(newTexts, none, 'renaming it');
end;

function prepareRename(params: PJVal): PJVal;
var
  t: TTarget;
  problem, unitPath: string;
  unused: TPtrList;
  i: longint;
  o: POccurrence;
  rg, res: PJVal;
begin
  prepareRename := jNull;
  if not findTarget(params, t) then
  begin
    requestError := 'there is no name here that can be renamed';
    exit;
  end;
  unitPath := '';
  problem := renameProblem(t, '', unused, renameFiles, unitPath);
  if problem <> '' then
  begin
    requestError := problem;
    exit;
  end;
  for i := 0 to t.occs.count - 1 do
  begin
    o := POccurrence(listGet(t.occs, i));
    if (o^.idx = t.idx) and (o^.file_ = t.file_) and (o^.begin_ <= t.offset) and (t.offset <= o^.end_) then
    begin
      rg := rangeOf(t.idx, t.file_, o^.begin_, o^.end_);
      if rg = nil then
        break;
      res := jObj;
      jSet(res, 'range', rg);
      jSet(res, 'placeholder', jStr(indexSymbol(t.idx, t.sym)^.name));
      exit(res);
    end;
  end;
  requestError := 'there is no name here that can be renamed';
end;

{ the edits renaming t, by URI: an object of arrays }
function renameChanges(var t: TTarget; const newName: string): PJVal;
var
  path, text, uri: string;
  sorted: TPtrList;
  changes, edit, rg, list: PJVal;
  i, j, k: longint;
  o, a, b: POccurrence;
  tmp: pointer;
  less: boolean;
begin
  listInit(sorted);
  for i := 0 to t.occs.count - 1 do
  begin
    listAdd(sorted, listGet(t.occs, i));
    j := sorted.count - 1;
    while j > 0 do
    begin
      a := POccurrence(listGet(sorted, j - 1));
      b := POccurrence(listGet(sorted, j));
      path := indexFileName(a^.idx, a^.file_);
      text := indexFileName(b^.idx, b^.file_);
      less := (text < path) or ((text = path) and (b^.begin_ < a^.begin_));
      if not less then
        break;
      tmp := listGet(sorted, j);
      listSet(sorted, j, listGet(sorted, j - 1));
      listSet(sorted, j - 1, tmp);
      j := j - 1;
    end;
  end;
  changes := jObj;
  list := nil;
  uri := '';
  for k := 0 to sorted.count - 1 do
  begin
    o := POccurrence(listGet(sorted, k));
    text := indexText(o^.idx, o^.file_);
    if (list = nil) or (pathToUri(indexFileName(o^.idx, o^.file_)) <> uri) then
    begin
      uri := pathToUri(indexFileName(o^.idx, o^.file_));
      list := jArr;
      jSet(changes, uri, list);
    end;
    rg := jObj;
    jSet(rg, 'start', posJson(posOf(text, o^.begin_)));
    jSet(rg, 'end', posJson(posOf(text, o^.end_)));
    edit := jObj;
    jSet(edit, 'range', rg);
    jSet(edit, 'newText', jStr(newName));
    jAdd(list, edit);
  end;
  renameChanges := changes;
end;

function rename(params: PJVal): PJVal;
var
  t: TTarget;
  newName, problem, unitPath: string;
  newTexts: TPtrList;
  changes, res, dc, td, op: PJVal;
  i: longint;
begin
  rename := jNull;
  if not jIsKind(jGet(params, 'newName'), jkString) or not findTarget(params, t) then
  begin
    requestError := 'there is no name here that can be renamed';
    exit;
  end;
  newName := jAsString(jGet(params, 'newName'), '');
  if newName = indexSymbol(t.idx, t.sym)^.name then
  begin
    res := jObj;
    jSet(res, 'changes', jObj);
    exit(res);
  end;
  unitPath := '';
  problem := renameProblem(t, newName, newTexts, renameFiles, unitPath);
  if problem <> '' then
  begin
    requestError := problem;
    exit;
  end;
  changes := renameChanges(t, newName);
  res := jObj;
  if unitPath <> '' then { the text edits, then the file's new name }
  begin
    dc := jArr;
    for i := 0 to changes^.keys.count - 1 do
    begin
      op := jObj;
      td := jObj;
      jSet(td, 'uri', jStr(nameStr(PName(listGet(changes^.keys, i)))));
      jSet(td, 'version', jNull);
      jSet(op, 'textDocument', td);
      jSet(op, 'edits', PJVal(listGet(changes^.items, i)));
      jAdd(dc, op);
    end;
    op := jObj;
    jSet(op, 'kind', jStr('rename'));
    jSet(op, 'oldUri', jStr(pathToUri(indexFileName(t.idx, indexSymbol(t.idx, t.sym)^.file_))));
    jSet(op, 'newUri', jStr(pathToUri(unitPath)));
    jAdd(dc, op);
    jSet(res, 'documentChanges', dc);
    exit(res);
  end;
  jSet(res, 'changes', changes);
  rename := res;
end;

{ workspace/willRenameFiles: a unit's file renamed, the unit too }
function willRenameFiles(params: PJVal): PJVal;
var
  files, f, all, changes, q, td, lst: PJVal;
  i, k, j, s, fileNo: longint;
  oldUri, newUri, oldPath, newPath, ext, newName, text, problem, unitPath, key: string;
  idx: PSymbolIndex;
  doc: PDoc;
  t: TTarget;
  newTexts: TPtrList;
begin
  willRenameFiles := jNull;
  all := jObj;
  files := jGet(params, 'files');
  if jIsKind(files, jkArray) then
    for i := 0 to jCount(files) - 1 do
    begin
      f := PJVal(listGet(files^.items, i));
      oldUri := jAsString(jGet(f, 'oldUri'), '');
      newUri := jAsString(jGet(f, 'newUri'), '');
      if (oldUri = '') or (newUri = '') or not uriToPath(oldUri, oldPath) or not uriToPath(newUri, newPath) then
        continue;
      ext := lowerStr(pathExtOf(oldPath));
      if (ext <> '.pas') and (ext <> '.pp') then
        continue;
      idx := indexFor(keyOf(oldPath), fileNo);
      if idx = nil then
        continue;
      s := -1;
      for k := 0 to indexNumSymbols(idx) - 1 do
        if (indexSymbol(idx, k)^.kind = skUnit) and (indexSymbol(idx, k)^.file_ = fileNo) then
          s := k;
      newName := pathStemOf(newPath);
      if s < 0 then
        continue;
      if newName = indexSymbol(idx, s)^.name then
        continue;
      text := indexText(idx, fileNo);
      doc := findDoc(indexFileName(idx, fileNo));
      if doc <> nil then
        text := doc^.text;
      q := jObj;
      td := jObj;
      jSet(td, 'uri', jStr(oldUri));
      jSet(q, 'textDocument', td);
      jSet(q, 'position', posJson(posOf(text, indexSymbol(idx, s)^.nameBegin)));
      if not findTarget(q, t) then
        continue;
      unitPath := keyOf(newPath);
      problem := renameProblem(t, newName, newTexts, true, unitPath);
      if problem <> '' then
      begin
        requestError := problem;
        exit;
      end;
      changes := renameChanges(t, newName);
      for k := 0 to changes^.keys.count - 1 do
      begin
        key := nameStr(PName(listGet(changes^.keys, k)));
        lst := jGet(all, key);
        if not jIsKind(lst, jkArray) then
        begin
          lst := jArr;
          jSet(all, key, lst);
        end;
        for j := 0 to jCount(PJVal(listGet(changes^.items, k))) - 1 do
          jAdd(lst, PJVal(listGet(PJVal(listGet(changes^.items, k))^.items, j)));
      end;
    end;
  if all^.keys.count = 0 then
    exit;
  q := jObj;
  jSet(q, 'changes', all);
  willRenameFiles := q;
end;

{ --- change signature ---
  From a heading: on a parameter, move it, remove it (if nothing uses it),
  change its mode; on the routine's name, when its other headings have
  other parameters, make them and the calls agree with this one. Every
  heading of the routine and every call changes; parameters go together by
  name. The edits are made when the action is resolved, and refused if the
  project would then have errors it did not have. }

type
  PSigChange = ^TSigChange;
  TSigChange = record
    title, name: string;
    routine: TTarget;
    old_, new_: TPtrList; { PParam }
    from: TIntArray;      { for each of new_, its index in old_ or -1 }
    placeholders: TPtrList; { PStrBox: errors that do not count }
  end;

  PHead = ^THead;
  THead = record
    path: string;
    begin_: longint;
    sig: PSignature;
  end;

  PFileEdits = ^TFileEdits;
  TFileEdits = record
    path, text: string; { the text the edits are to }
    edits: TPtrList;    { PTextEdit, in order }
  end;

{ the heading whose name is at b, if it is one }
function headingAt(const text: string; b: longint): PSignature;
var
  s: PSignature;
begin
  s := signatureAt(text, b);
  if (s <> nil) and (s^.nameB <> b) then
    s := nil;
  headingAt := s;
end;

{ whether b is the name of a parameter in a heading }
function inParamList(const text: string; b: longint): boolean;
var
  s: PSignature;
  k: longint;
begin
  inParamList := false;
  s := signatureAt(text, b);
  if s <> nil then
    for k := 0 to s^.paramNames.count - 1 do
      if PTextEdit(listGet(s^.paramNames, k))^.b = b then
        exit(true);
end;

{ the parameters' defaults in order and modes allowed }
function validParams(const ps: TPtrList): boolean;
var
  k: longint;
  def: boolean;
  p: PParam;
begin
  validParams := false;
  def := false;
  for k := 0 to ps.count - 1 do
  begin
    p := PParam(listGet(ps, k));
    if (p^.default_ <> '') and ((p^.mode = 'var') or (p^.mode = 'out')) then
      exit;
    if def and (p^.default_ = '') then
      exit;
    if p^.default_ <> '' then
      def := true;
  end;
  validParams := true;
end;

function copyParams(const ps: TPtrList): TPtrList;
var
  r: TPtrList;
  k: longint;
  p: PParam;
begin
  listInit(r);
  for k := 0 to ps.count - 1 do
  begin
    p := PParam(listGet(ps, k));
    listAdd(r, newParam(p^.name, p^.mode, p^.ty, p^.default_));
  end;
  copyParams := r;
end;

{ the target at offset of the document (uri, text) }
function targetAt(const uri, text: string; off: longint; var t: TTarget): boolean;
var
  q, td: PJVal;
begin
  q := jObj;
  td := jObj;
  jSet(td, 'uri', jStr(uri));
  jSet(q, 'textDocument', td);
  jSet(q, 'position', posJson(posOf(text, off)));
  targetAt := findTarget(q, t);
end;

procedure signatureChanges(const uri: string; offset: longint; var res: TPtrList);
var
  path, text, name, title: string;
  doc: PDoc;
  sig, decl, other, hs: PSignature;
  at, k, j, n, i, f: longint;
  onName, used: boolean;
  c, x: PSigChange;
  sym: PSymbol;
  heads: TPtrList;
  hd, ha, hb: PHead;
  o: POccurrence;
  pt: TTarget;
  tmp: pointer;
  np: TPtrList;
  fr: TIntArray;
  p: PParam;
  mode: string;

  procedure add(const ttl: string; const nw: TPtrList; const fm: TIntArray);
  begin
    if not validParams(nw) then
      exit;
    x := PSigChange(arenaAlloc(sizeof(TSigChange)));
    x^ := c^;
    x^.title := ttl;
    x^.new_ := nw;
    x^.from := fm;
    listAdd(res, x);
  end;

  function identity: TIntArray;
  var
    r: TIntArray;
    q: longint;
  begin
    setlength(r, n);
    for q := 0 to n - 1 do
      r[q] := q;
    identity := r;
  end;

  procedure swapped(a, b: longint);
  var
    ps: TPtrList;
    fm: TIntArray;
    t2: pointer;
    v: longint;
    dir: string;
  begin
    ps := copyParams(c^.old_);
    fm := identity;
    t2 := listGet(ps, a);
    listSet(ps, a, listGet(ps, b));
    listSet(ps, b, t2);
    v := fm[a];
    fm[a] := fm[b];
    fm[b] := v;
    if b < a then
      dir := 'left'
    else
      dir := 'right';
    add('Move parameter ''' + name + ''' ' + dir, ps, fm);
  end;

begin
  listInit(res);
  if not uriToPath(uri, path) then
    exit;
  doc := findDoc(keyOf(path));
  if doc = nil then
    exit;
  text := doc^.text;
  sig := signatureAt(text, offset);
  if sig = nil then
    exit;
  at := -1;
  for k := 0 to sig^.paramNames.count - 1 do
    if (PTextEdit(listGet(sig^.paramNames, k))^.b <= offset) and
       (offset <= PTextEdit(listGet(sig^.paramNames, k))^.e) then
      at := k;
  onName := (sig^.nameB <= offset) and (offset <= sig^.nameE);
  if (at < 0) and not onName then
    exit;
  c := PSigChange(arenaAlloc(sizeof(TSigChange)));
  listInit(c^.placeholders);
  if not targetAt(uri, text, sig^.nameB, c^.routine) then
    exit;
  sym := indexSymbol(c^.routine.idx, c^.routine.sym);
  if (sym^.kind <> skRoutine) and (sym^.kind <> skMethod) and (sym^.kind <> skConstructor) then
    exit;
  if indexText(c^.routine.idx, c^.routine.file_) <> text then
    exit; { (not the text analysed) }
  c^.name := sym^.name;
  { its headings (a body's name is a reference), in order (file, offset) }
  listInit(heads);
  for k := 0 to c^.routine.occs.count - 1 do
  begin
    o := POccurrence(listGet(c^.routine.occs, k));
    hs := headingAt(indexText(o^.idx, o^.file_), o^.begin_);
    if hs = nil then
      continue;
    hd := PHead(arenaAlloc(sizeof(THead)));
    hd^.path := indexFileName(o^.idx, o^.file_);
    hd^.begin_ := o^.begin_;
    hd^.sig := hs;
    listAdd(heads, hd);
    j := heads.count - 1;
    while j > 0 do
    begin
      ha := PHead(listGet(heads, j - 1));
      hb := PHead(listGet(heads, j));
      if (ha^.path < hb^.path) or ((ha^.path = hb^.path) and (ha^.begin_ <= hb^.begin_)) then
        break;
      tmp := listGet(heads, j);
      listSet(heads, j, listGet(heads, j - 1));
      listSet(heads, j - 1, tmp);
      j := j - 1;
    end;
  end;
  decl := nil; { the first that is not a body }
  for k := 0 to heads.count - 1 do
    if (decl = nil) and not PHead(listGet(heads, k))^.sig^.body then
      decl := PHead(listGet(heads, k))^.sig;
  if (at >= 0) and ((decl = nil) or sameParams(decl^.params, sig^.params)) then
  begin
    if decl <> nil then
      c^.old_ := decl^.params
    else
      c^.old_ := sig^.params;
    n := c^.old_.count;
    i := at;
    name := PParam(listGet(c^.old_, i))^.name;
    if i > 0 then
      swapped(i, i - 1);
    if i + 1 < n then
      swapped(i, i + 1);
    used := not targetAt(uri, text, PTextEdit(listGet(sig^.paramNames, i))^.b, pt);
    if not used then
      for k := 0 to pt.occs.count - 1 do
      begin
        o := POccurrence(listGet(pt.occs, k));
        if not o^.def and not inParamList(indexText(o^.idx, o^.file_), o^.begin_) then
          used := true;
      end;
    if not used then
    begin
      setlength(fr, n - 1);
      j := 0;
      listInit(np);
      for k := 0 to n - 1 do
        if k <> i then
        begin
          p := PParam(listGet(c^.old_, k));
          listAdd(np, newParam(p^.name, p^.mode, p^.ty, p^.default_));
          fr[j] := k;
          j := j + 1;
        end;
      add('Remove parameter ''' + name + '''', np, fr);
    end;
    for k := 0 to 2 do
    begin
      if k = 0 then
        mode := 'var'
      else if k = 1 then
        mode := 'const'
      else
        mode := '';
      if PParam(listGet(c^.old_, i))^.mode = mode then
        continue;
      np := copyParams(c^.old_);
      PParam(listGet(np, i))^.mode := mode;
      if mode <> '' then
        title := 'Make parameter ''' + name + ''' ' + mode
      else
        title := 'Make ''' + name + ''' a value parameter';
      add(title, np, identity);
    end;
  end;
  if onName then
  begin
    { another heading with other parameters: they were these }
    other := nil;
    for k := 0 to heads.count - 1 do
      if (other = nil) and not sameParams(PHead(listGet(heads, k))^.sig^.params, sig^.params) then
        other := PHead(listGet(heads, k))^.sig;
    if other <> nil then
    begin
      if (decl <> nil) and sameParams(decl^.params, other^.params) then
        c^.old_ := decl^.params
      else
        c^.old_ := other^.params;
      c^.new_ := copyParams(sig^.params);
      setlength(c^.from, c^.new_.count);
      for k := 0 to c^.new_.count - 1 do
      begin
        p := PParam(listGet(c^.new_, k));
        f := -1;
        for j := 0 to c^.old_.count - 1 do
          if lowerStr(PParam(listGet(c^.old_, j))^.name) = lowerStr(p^.name) then
            f := j;
        c^.from[k] := f;
        if sig^.body and (f >= 0) then
          p^.default_ := PParam(listGet(c^.old_, f))^.default_;
        if (f < 0) and (p^.default_ = '') then
          listAdd(c^.placeholders, newStrBox('use of undeclared identifier ''' + p^.name + ''''));
      end;
      if validParams(c^.new_) then
      begin
        c^.title := 'Change the signature of ''' + c^.name + ''' everywhere to this one';
        listAdd(res, c);
      end;
    end;
  end;
end;

{ the edits (PFileEdits, by file in order) and new texts (PNewText) of a
  change, or why it cannot be made }
function signatureEdits(c: PSigChange; var edits, newTexts: TPtrList): string;
var
  idx: PSymbolIndex;
  sym: PSymbol;
  defPath, path, text, nw, a: string;
  files, hits, ends, calls: TPtrList;
  k, j, q: longint;
  o: POccurrence;
  doc: PDoc;
  known: TIntMap;
  h: PHit;
  allBodies, defaults, found: boolean;
  s: PSignature;
  fe: PFileEdits;
  ed: PTextEdit;
  ca: PCallArgs;
  nt: PNewText;
  tmp: pointer;
  ntext: string;
begin
  signatureEdits := '';
  listInit(edits);
  listInit(newTexts);
  idx := c^.routine.idx;
  sym := indexSymbol(idx, c^.routine.sym);
  defPath := indexFileName(idx, sym^.file_);
  if (indexLibraryDir(idx) <> '') and (copy(defPath, 1, length(indexLibraryDir(idx))) = indexLibraryDir(idx)) then
    exit('''' + sym^.name + ''' is declared in p3''s unit library, which a project does not edit');
  { the files, in order; not changed since they were analysed }
  listInit(files);
  mapInit(known);
  for k := 0 to c^.routine.occs.count - 1 do
  begin
    o := POccurrence(listGet(c^.routine.occs, k));
    path := indexFileName(o^.idx, o^.file_);
    mapPut(known, intern(path + '#' + intToStr(o^.begin_))^.id, @known);
    found := false;
    for j := 0 to files.count - 1 do
      if POccurrence(listGet(files, j))^.idx <> nil then
        if indexFileName(POccurrence(listGet(files, j))^.idx, POccurrence(listGet(files, j))^.file_) = path then
          found := true;
    if not found then
    begin
      listAdd(files, o);
      j := files.count - 1;
      while (j > 0) and (indexFileName(POccurrence(listGet(files, j - 1))^.idx, POccurrence(listGet(files, j - 1))^.file_) > path) do
      begin
        tmp := listGet(files, j);
        listSet(files, j, listGet(files, j - 1));
        listSet(files, j - 1, tmp);
        j := j - 1;
      end;
    end;
    doc := findDoc(path);
    if (doc <> nil) and (doc^.text <> indexText(o^.idx, o^.file_)) then
      exit('''' + baseName(path) + ''' has changes that do not parse; fix them first');
  end;
  for k := 0 to files.count - 1 do
  begin
    o := POccurrence(listGet(files, k));
    path := indexFileName(o^.idx, o^.file_);
    text := indexText(o^.idx, o^.file_);
    scanWords(text, sym^.name, hits);
    for j := 0 to hits.count - 1 do
    begin
      h := PHit(listGet(hits, j));
      if h^.special and not mapHas(known, intern(path + '#' + intToStr(h^.begin_))^.id) then
        exit('''' + sym^.name + ''' is also written in ' + baseName(path) + ':' +
             lineNumberOf(text, h^.begin_) +
             ', in a directive or a conditional section, which the analysis does not see');
    end;
  end;
  { bodies leave the default values out, unless no other heading has them }
  allBodies := true;
  for k := 0 to c^.routine.occs.count - 1 do
  begin
    o := POccurrence(listGet(c^.routine.occs, k));
    s := headingAt(indexText(o^.idx, o^.file_), o^.begin_);
    if (s <> nil) and not s^.body then
      allBodies := false;
  end;
  for k := 0 to files.count - 1 do
  begin
    path := indexFileName(POccurrence(listGet(files, k))^.idx, POccurrence(listGet(files, k))^.file_);
    text := indexText(POccurrence(listGet(files, k))^.idx, POccurrence(listGet(files, k))^.file_);
    fe := PFileEdits(arenaAlloc(sizeof(TFileEdits)));
    fe^.path := path;
    fe^.text := text;
    listInit(fe^.edits);
    listInit(ends);
    for j := 0 to c^.routine.occs.count - 1 do
    begin
      o := POccurrence(listGet(c^.routine.occs, j));
      if indexFileName(o^.idx, o^.file_) <> path then
        continue;
      s := headingAt(text, o^.begin_);
      if (s = nil) and o^.def then
        exit('the heading at ' + baseName(path) + ':' + lineNumberOf(text, o^.begin_) +
             ' is not one this can change');
      if s = nil then
      begin
        listAdd(ends, newEdit(o^.begin_, o^.end_, ''));
        continue;
      end;
      defaults := not s^.body or allBodies;
      nw := renderParams(c^.new_, defaults);
      if copy(text, s^.listB + 1, s^.listE - s^.listB) <> nw then
        listAdd(fe^.edits, newEdit(s^.listB, s^.listE, nw));
    end;
    { (by where they end) }
    for j := 1 to ends.count - 1 do
    begin
      q := j;
      while (q > 0) and (PTextEdit(listGet(ends, q - 1))^.e > PTextEdit(listGet(ends, q))^.e) do
      begin
        tmp := listGet(ends, q);
        listSet(ends, q, listGet(ends, q - 1));
        listSet(ends, q - 1, tmp);
        q := q - 1;
      end;
    end;
    callArguments(text, ends, calls);
    for j := 0 to calls.count - 1 do
    begin
      ca := PCallArgs(listGet(calls, j));
      if newArguments(ca, c^.old_, c^.new_, c^.from, a) then
        listAdd(fe^.edits, newEdit(ca^.b, ca^.e, a));
    end;
    for j := 1 to fe^.edits.count - 1 do
    begin
      q := j;
      while (q > 0) and (PTextEdit(listGet(fe^.edits, q - 1))^.b > PTextEdit(listGet(fe^.edits, q))^.b) do
      begin
        tmp := listGet(fe^.edits, q);
        listSet(fe^.edits, q, listGet(fe^.edits, q - 1));
        listSet(fe^.edits, q - 1, tmp);
        q := q - 1;
      end;
    end;
    for j := 1 to fe^.edits.count - 1 do
      if PTextEdit(listGet(fe^.edits, j))^.b < PTextEdit(listGet(fe^.edits, j - 1))^.e then
        exit('the edits at ' + baseName(path) + ':' +
             lineNumberOf(text, PTextEdit(listGet(fe^.edits, j))^.b) + ' overlap');
    if fe^.edits.count = 0 then
      continue;
    ntext := text;
    for j := fe^.edits.count - 1 downto 0 do
    begin
      ed := PTextEdit(listGet(fe^.edits, j));
      ntext := copy(ntext, 1, ed^.b) + ed^.newText + copy(ntext, ed^.e + 1, length(ntext));
    end;
    listAdd(edits, fe);
    nt := PNewText(arenaAlloc(sizeof(TNewText)));
    nt^.path := path;
    nt^.text := ntext;
    listAdd(newTexts, nt);
  end;
end;

{ inline variable: the variable at offset of the document; nil, and why not }
function inlineAt(const uri: string; offset: longint; var why: string): PExtraction;
var
  path: string;
  doc: PDoc;
  t: TTarget;
  k, decl, j: longint;
  o: POccurrence;
  refs: TPtrList;
  tmp: pointer;
begin
  inlineAt := nil;
  doc := nil;
  if uriToPath(uri, path) then
    doc := findDoc(keyOf(path));
  if doc = nil then
    exit;
  if not targetAt(uri, doc^.text, offset, t) or (indexSymbol(t.idx, t.sym)^.kind <> skVar) or
     (indexText(t.idx, t.file_) <> doc^.text) then
  begin
    why := 'there is no variable here';
    exit;
  end;
  decl := -1;
  listInit(refs);
  for k := 0 to t.occs.count - 1 do
  begin
    o := POccurrence(listGet(t.occs, k));
    if indexFileName(o^.idx, o^.file_) <> doc^.path then
    begin
      why := 'the variable is used in another file';
      exit;
    end;
    if o^.def then
      decl := o^.begin_
    else
    begin
      listAdd(refs, newEdit(o^.begin_, o^.begin_, ''));
      j := refs.count - 1;
      while (j > 0) and (PTextEdit(listGet(refs, j - 1))^.b > PTextEdit(listGet(refs, j))^.b) do
      begin
        tmp := listGet(refs, j);
        listSet(refs, j, listGet(refs, j - 1));
        listSet(refs, j - 1, tmp);
        j := j - 1;
      end;
    end;
  end;
  if decl < 0 then
  begin
    why := 'the variable''s declaration is not in this file';
    exit;
  end;
  inlineAt := inlineVariable(doc^.text, decl, refs, why);
end;

{ remove with: the with statement whose header holds offset }
function withAt(const uri: string; offset: longint; var why: string): PExtraction;
var
  path: string;
  doc: PDoc;
  q, td: PJVal;
  idx: PSymbolIndex;
  file_, off, k: longint;
  rf: PReference;
  uses_: TPtrList;
  calls: TIntMap;
  kind: TSymKind;
begin
  withAt := nil;
  doc := nil;
  if uriToPath(uri, path) then
    doc := findDoc(keyOf(path));
  if doc = nil then
    exit;
  q := jObj;
  td := jObj;
  jSet(td, 'uri', jStr(uri));
  jSet(q, 'textDocument', td);
  jSet(q, 'position', posJson(posOf(doc^.text, offset)));
  if not queryTarget(q, idx, file_, off, true) or (indexText(idx, file_) <> doc^.text) then
  begin
    why := 'the file has not been analysed';
    exit;
  end;
  listInit(uses_);
  mapInit(calls);
  for k := 0 to idx^.refs.count - 1 do
  begin
    rf := PReference(listGet(idx^.refs, k));
    if rf^.file_ <> file_ then
      continue;
    if rf^.with_ >= 0 then
      listAdd(uses_, newEdit(rf^.begin_, rf^.with_, ''));
    kind := indexSymbol(idx, rf^.sym)^.kind;
    if (kind = skRoutine) or (kind = skMethod) or (kind = skConstructor) then
      mapPut(calls, rf^.begin_, rf);
  end;
  withAt := removeWith(doc^.text, offset, uses_, calls, why);
end;

{ extract procedure or variable from [b, e), inline the variable at b (op:
  procedure, variable, inline): the edit, or why not (requestError) }
function resolveExtraction(params: PJVal; const uri: string; b, e: longint; const op: string): PJVal;
var
  path, why, problem, nt: string;
  doc: PDoc;
  x: PExtraction;
  k, j: longint;
  ed: PTextEdit;
  sorted, newTexts, none: TPtrList;
  tmp: pointer;
  nx: PNewText;
  lst, rg, je, edit, changes: PJVal;
begin
  resolveExtraction := jNull;
  doc := nil;
  if uriToPath(uri, path) then
    doc := findDoc(keyOf(path));
  if doc = nil then
  begin
    requestError := 'the file is not open';
    exit;
  end;
  if op = 'variable' then
    x := extractVariable(doc^.text, b, e, why)
  else if op = 'inline' then
    x := inlineAt(uri, b, why)
  else if op = 'with' then
    x := withAt(uri, b, why)
  else
    x := extractProcedure(doc^.text, b, e, why);
  if x = nil then
  begin
    requestError := why;
    exit;
  end;
  listInit(sorted);
  for k := 0 to x^.edits.count - 1 do
  begin
    listAdd(sorted, listGet(x^.edits, k));
    j := sorted.count - 1;
    while (j > 0) and (PTextEdit(listGet(sorted, j - 1))^.b < PTextEdit(listGet(sorted, j))^.b) do
    begin
      tmp := listGet(sorted, j);
      listSet(sorted, j, listGet(sorted, j - 1));
      listSet(sorted, j - 1, tmp);
      j := j - 1;
    end;
  end;
  nt := doc^.text;
  for k := 0 to sorted.count - 1 do
  begin
    ed := PTextEdit(listGet(sorted, k));
    nt := copy(nt, 1, ed^.b) + ed^.newText + copy(nt, ed^.e + 1, length(nt));
  end;
  listInit(newTexts);
  nx := PNewText(arenaAlloc(sizeof(TNewText)));
  nx^.path := doc^.path;
  nx^.text := nt;
  listAdd(newTexts, nx);
  listInit(none);
  if op = 'inline' then
    problem := newErrorProblem(newTexts, none, 'inlining it')
  else if op = 'with' then
    problem := newErrorProblem(newTexts, none, 'removing it')
  else
    problem := newErrorProblem(newTexts, none, 'extracting it');
  if problem <> '' then
  begin
    requestError := problem;
    exit;
  end;
  lst := jArr;
  for k := 0 to x^.edits.count - 1 do
  begin
    ed := PTextEdit(listGet(x^.edits, k));
    rg := jObj;
    jSet(rg, 'start', posJson(posOf(doc^.text, ed^.b)));
    jSet(rg, 'end', posJson(posOf(doc^.text, ed^.e)));
    je := jObj;
    jSet(je, 'range', rg);
    jSet(je, 'newText', jStr(ed^.newText));
    jAdd(lst, je);
  end;
  changes := jObj;
  jSet(changes, uri, lst);
  edit := jObj;
  jSet(edit, 'changes', changes);
  jSet(params, 'edit', edit);
  resolveExtraction := params;
end;

{ encapsulate field, the field at offset of the document: the edits of each
  file (PFileEdits, by path) and its new text (PNewText); or why not }
function encapsulationEdits(const uri: string; offset: longint; var edits, newTexts: TPtrList): string;
var
  path, defPath, p, nw, ntext: string;
  doc: PDoc;
  t: TTarget;
  sym: PSymbol;
  k, j, q: longint;
  o, def: POccurrence;
  x: PEncapsulation;
  why: string;
  fe, defFe: PFileEdits;
  ed: PTextEdit;
  nt: PNewText;
  tmp: pointer;
  inside: boolean;

  function fileEdits(const fp, text: string): PFileEdits;
  var
    i: longint;
    f: PFileEdits;
  begin
    for i := 0 to edits.count - 1 do
      if PFileEdits(listGet(edits, i))^.path = fp then
        exit(PFileEdits(listGet(edits, i)));
    f := PFileEdits(arenaAlloc(sizeof(TFileEdits)));
    f^.path := fp;
    f^.text := text;
    listInit(f^.edits);
    listAdd(edits, f);
    i := edits.count - 1;
    while (i > 0) and (PFileEdits(listGet(edits, i - 1))^.path > fp) do
    begin
      tmp := listGet(edits, i);
      listSet(edits, i, listGet(edits, i - 1));
      listSet(edits, i - 1, tmp);
      i := i - 1;
    end;
    fileEdits := f;
  end;

begin
  encapsulationEdits := '';
  listInit(edits);
  listInit(newTexts);
  doc := nil;
  if uriToPath(uri, path) then
    doc := findDoc(keyOf(path));
  if doc = nil then
    exit('the document is not open');
  if not targetAt(uri, doc^.text, offset, t) or (indexSymbol(t.idx, t.sym)^.kind <> skField) then
    exit('there is no field here');
  sym := indexSymbol(t.idx, t.sym);
  defPath := indexFileName(t.idx, sym^.file_);
  if (indexLibraryDir(t.idx) <> '') and
     (copy(defPath, 1, length(indexLibraryDir(t.idx))) = indexLibraryDir(t.idx)) then
    exit('''' + sym^.name + ''' is declared in p3''s unit library, which a project does not edit');
  def := nil;
  for k := 0 to t.occs.count - 1 do
  begin
    o := POccurrence(listGet(t.occs, k));
    p := indexFileName(o^.idx, o^.file_);
    doc := findDoc(p);
    if (doc <> nil) and (doc^.text <> indexText(o^.idx, o^.file_)) then
      exit('''' + baseName(p) + ''' has changes that do not parse; fix them first');
    if o^.def then
      def := o;
  end;
  if def = nil then
    exit('the field''s declaration is not in the project');
  defPath := indexFileName(def^.idx, def^.file_);
  x := encapsulateField(indexText(def^.idx, def^.file_), def^.begin_, why);
  if x = nil then
    exit(why);
  defFe := fileEdits(defPath, indexText(def^.idx, def^.file_));
  for k := 0 to x^.edits.count - 1 do
    listAdd(defFe^.edits, listGet(x^.edits, k));
  for k := 0 to t.occs.count - 1 do
  begin
    o := POccurrence(listGet(t.occs, k));
    if o^.def then
      continue;
    p := indexFileName(o^.idx, o^.file_);
    inside := false;
    if p = defPath then
      for j := 0 to x^.inside.count - 1 do
      begin
        ed := PTextEdit(listGet(x^.inside, j));
        if (ed^.b <= o^.begin_) and (o^.begin_ < ed^.e) then
          inside := true;
      end;
    if inside then
      nw := x^.field
    else
      nw := x^.prop;
    if copy(indexText(o^.idx, o^.file_), o^.begin_ + 1, o^.end_ - o^.begin_) <> nw then
    begin
      fe := fileEdits(p, indexText(o^.idx, o^.file_));
      listAdd(fe^.edits, newEdit(o^.begin_, o^.end_, nw));
    end;
  end;
  for k := 0 to edits.count - 1 do
  begin
    fe := PFileEdits(listGet(edits, k));
    for j := 1 to fe^.edits.count - 1 do
    begin
      q := j;
      while (q > 0) and (PTextEdit(listGet(fe^.edits, q - 1))^.b > PTextEdit(listGet(fe^.edits, q))^.b) do
      begin
        tmp := listGet(fe^.edits, q);
        listSet(fe^.edits, q, listGet(fe^.edits, q - 1));
        listSet(fe^.edits, q - 1, tmp);
        q := q - 1;
      end;
    end;
    for j := 1 to fe^.edits.count - 1 do
      if PTextEdit(listGet(fe^.edits, j))^.b < PTextEdit(listGet(fe^.edits, j - 1))^.e then
        exit('the edits at ' + baseName(fe^.path) + ':' +
             lineNumberOf(fe^.text, PTextEdit(listGet(fe^.edits, j))^.b) + ' overlap');
    ntext := fe^.text;
    for j := fe^.edits.count - 1 downto 0 do
    begin
      ed := PTextEdit(listGet(fe^.edits, j));
      ntext := copy(ntext, 1, ed^.b) + ed^.newText + copy(ntext, ed^.e + 1, length(ntext));
    end;
    nt := PNewText(arenaAlloc(sizeof(TNewText)));
    nt^.path := fe^.path;
    nt^.text := ntext;
    listAdd(newTexts, nt);
  end;
end;

{ the edits as a resolved code action's workspace edit }
procedure setEdit(params: PJVal; const edits: TPtrList);
var
  changes, lst, rg, ed, edit: PJVal;
  j, i: longint;
  fe: PFileEdits;
  te: PTextEdit;
begin
  changes := jObj;
  for j := 0 to edits.count - 1 do
  begin
    fe := PFileEdits(listGet(edits, j));
    lst := jArr;
    for i := 0 to fe^.edits.count - 1 do
    begin
      te := PTextEdit(listGet(fe^.edits, i));
      rg := jObj;
      jSet(rg, 'start', posJson(posOf(fe^.text, te^.b)));
      jSet(rg, 'end', posJson(posOf(fe^.text, te^.e)));
      ed := jObj;
      jSet(ed, 'range', rg);
      jSet(ed, 'newText', jStr(te^.newText));
      jAdd(lst, ed);
    end;
    jSet(changes, pathToUri(fe^.path), lst);
  end;
  edit := jObj;
  jSet(edit, 'changes', changes);
  jSet(params, 'edit', edit);
end;

function resolveEncapsulation(params: PJVal; const uri: string; offset: longint): PJVal;
var
  edits, newTexts: TPtrList;
  problem: string;
  none: TPtrList;
begin
  problem := encapsulationEdits(uri, offset, edits, newTexts);
  listInit(none);
  if problem = '' then
    problem := newErrorProblem(newTexts, none, 'encapsulating it');
  if problem <> '' then
  begin
    requestError := problem;
    exit(jNull);
  end;
  setEdit(params, edits);
  resolveEncapsulation := params;
end;

{ the edits of file fp (PFileEdits in edits, kept by path), made if new }
function editsOfFile(var edits: TPtrList; const fp, text: string): PFileEdits;
var
  i: longint;
  f: PFileEdits;
  tmp: pointer;
begin
  for i := 0 to edits.count - 1 do
    if PFileEdits(listGet(edits, i))^.path = fp then
      exit(PFileEdits(listGet(edits, i)));
  f := PFileEdits(arenaAlloc(sizeof(TFileEdits)));
  f^.path := fp;
  f^.text := text;
  listInit(f^.edits);
  listAdd(edits, f);
  i := edits.count - 1;
  while (i > 0) and (PFileEdits(listGet(edits, i - 1))^.path > fp) do
  begin
    tmp := listGet(edits, i);
    listSet(edits, i, listGet(edits, i - 1));
    listSet(edits, i - 1, tmp);
    i := i - 1;
  end;
  editsOfFile := f;
end;

{ each file's edits in order, and its new text (PNewText); or why not }
function finishEdits(const edits: TPtrList; var newTexts: TPtrList): string;
var
  k, j, q: longint;
  fe: PFileEdits;
  ed: PTextEdit;
  nt: PNewText;
  tmp: pointer;
  ntext: string;
begin
  finishEdits := '';
  listInit(newTexts);
  for k := 0 to edits.count - 1 do
  begin
    fe := PFileEdits(listGet(edits, k));
    for j := 1 to fe^.edits.count - 1 do
    begin
      q := j;
      while (q > 0) and (PTextEdit(listGet(fe^.edits, q - 1))^.b > PTextEdit(listGet(fe^.edits, q))^.b) do
      begin
        tmp := listGet(fe^.edits, q);
        listSet(fe^.edits, q, listGet(fe^.edits, q - 1));
        listSet(fe^.edits, q - 1, tmp);
        q := q - 1;
      end;
    end;
    for j := 1 to fe^.edits.count - 1 do
      if PTextEdit(listGet(fe^.edits, j))^.b < PTextEdit(listGet(fe^.edits, j - 1))^.e then
        exit('the edits at ' + baseName(fe^.path) + ':' +
             lineNumberOf(fe^.text, PTextEdit(listGet(fe^.edits, j))^.b) + ' overlap');
    ntext := fe^.text;
    for j := fe^.edits.count - 1 downto 0 do
    begin
      ed := PTextEdit(listGet(fe^.edits, j));
      ntext := copy(ntext, 1, ed^.b) + ed^.newText + copy(ntext, ed^.e + 1, length(ntext));
    end;
    nt := PNewText(arenaAlloc(sizeof(TNewText)));
    nt^.path := fe^.path;
    nt^.text := ntext;
    listAdd(newTexts, nt);
  end;
end;

{ make the routine at offset public or private (op), or move it to unitName
  (move): the edits of each file (PFileEdits) and their new texts; or why
  not. asName: the other unit's name as written. }
function routineEdits(const uri: string; offset: longint; const op, unitName: string;
                      var edits, newTexts: TPtrList; var asName: string): string;
var
  path, defPath, p, defText, why, used, srcName, destPath, destName, destText, ft, fu: string;
  doc: PDoc;
  t: TTarget;
  sym, s2: PSymbol;
  k, j, us, qb, srcFile: longint;
  o: POccurrence;
  names, uses_, es, srcEdits, destEdits, added: TPtrList;
  sig: PSignature;
  fe: PFileEdits;
  ed: PTextEdit;
  others, dup: boolean;
  firstOther: string;
  tmp: pointer;
begin
  routineEdits := '';
  listInit(edits);
  listInit(newTexts);
  doc := nil;
  if uriToPath(uri, path) then
    doc := findDoc(keyOf(path));
  if doc = nil then
    exit('the document is not open');
  if not targetAt(uri, doc^.text, offset, t) or (indexSymbol(t.idx, t.sym)^.kind <> skRoutine) then
    exit('there is no routine here');
  sym := indexSymbol(t.idx, t.sym);
  if (sym^.parent >= 0) and (indexSymbol(t.idx, sym^.parent)^.kind <> skUnit) and
     (indexSymbol(t.idx, sym^.parent)^.kind <> skProgram) then
    exit('a local routine cannot move');
  defPath := indexFileName(t.idx, sym^.file_);
  if (indexLibraryDir(t.idx) <> '') and
     (copy(defPath, 1, length(indexLibraryDir(t.idx))) = indexLibraryDir(t.idx)) then
    exit('''' + sym^.name + ''' is declared in p3''s unit library, which a project does not edit');
  for k := 0 to t.occs.count - 1 do
  begin
    o := POccurrence(listGet(t.occs, k));
    p := indexFileName(o^.idx, o^.file_);
    doc := findDoc(p);
    if (doc <> nil) and (doc^.text <> indexText(o^.idx, o^.file_)) then
      exit('''' + baseName(p) + ''' has changes that do not parse; fix them first');
  end;
  defText := indexText(t.idx, sym^.file_);
  listInit(names);
  listInit(uses_);
  others := false;
  firstOther := '';
  for k := 0 to t.occs.count - 1 do
  begin
    o := POccurrence(listGet(t.occs, k));
    p := indexFileName(o^.idx, o^.file_);
    if p <> defPath then
    begin
      if not others or (p < firstOther) then
        firstOther := p;
      others := true;
      continue;
    end;
    sig := signatureAt(defText, o^.begin_);
    if (sig <> nil) and (sig^.nameB = o^.begin_) then
    begin
      dup := false;
      for j := 0 to names.count - 1 do
        if PTextEdit(listGet(names, j))^.b = o^.begin_ then
          dup := true;
      if not dup then
      begin
        listAdd(names, newEdit(o^.begin_, o^.begin_, ''));
        j := names.count - 1;
        while (j > 0) and (PTextEdit(listGet(names, j - 1))^.b > PTextEdit(listGet(names, j))^.b) do
        begin
          tmp := listGet(names, j);
          listSet(names, j, listGet(names, j - 1));
          listSet(names, j - 1, tmp);
          j := j - 1;
        end;
      end;
    end
    else
      listAdd(uses_, newEdit(o^.begin_, o^.begin_, ''));
  end;
  why := '';
  if (op = 'public') or (op = 'private') then
  begin
    if (op = 'private') and others then
      exit('''' + sym^.name + ''' is used in ' + baseName(firstOther) + ', which could not see it then');
    if not changeVisibility(defText, names, uses_, op = 'public', es, why) then
      exit(why);
    fe := editsOfFile(edits, defPath, defText);
    for k := 0 to es.count - 1 do
      listAdd(fe^.edits, listGet(es, k));
  end
  else
  begin
    used := usedUnits(defText);
    if pos('|' + lowerStr(unitName) + '|', used) = 0 then
      exit('the file does not use unit ''' + unitName + '''');
    us := -1;
    srcName := '';
    for k := 0 to indexNumSymbols(t.idx) - 1 do
    begin
      s2 := indexSymbol(t.idx, k);
      if (s2^.kind = skUnit) and (lowerStr(s2^.name) = lowerStr(unitName)) then
        us := k;
      if ((s2^.kind = skUnit) or (s2^.kind = skProgram)) and (s2^.file_ = sym^.file_) then
        srcName := s2^.name;
    end;
    if us < 0 then
      exit('unit ''' + unitName + ''' has not been analysed');
    destPath := indexFileName(t.idx, indexSymbol(t.idx, us)^.file_);
    destName := indexSymbol(t.idx, us)^.name;
    asName := destName;
    if destPath = defPath then
      exit('the routine is in that unit');
    if (indexLibraryDir(t.idx) <> '') and
       (copy(destPath, 1, length(indexLibraryDir(t.idx))) = indexLibraryDir(t.idx)) then
      exit('unit ''' + destName + ''' is in p3''s unit library, which a project does not edit');
    doc := findDoc(destPath);
    destText := indexText(t.idx, indexSymbol(t.idx, us)^.file_);
    if (doc <> nil) and (doc^.text <> destText) then
      exit('''' + baseName(destPath) + ''' has changes that do not parse; fix them first');
    if not moveRoutine(defText, names, destText, srcEdits, destEdits, why) then
      exit(why);
    fe := editsOfFile(edits, defPath, defText);
    for k := 0 to srcEdits.count - 1 do
      listAdd(fe^.edits, listGet(srcEdits, k));
    fe := editsOfFile(edits, destPath, destText);
    for k := 0 to destEdits.count - 1 do
      listAdd(fe^.edits, listGet(destEdits, k));
    { its uses elsewhere: unit.name qualified with the other unit, which
      their files use }
    listInit(added);
    for k := 0 to t.occs.count - 1 do
    begin
      o := POccurrence(listGet(t.occs, k));
      p := indexFileName(o^.idx, o^.file_);
      if p = defPath then
        continue;
      ft := indexText(o^.idx, o^.file_);
      if (o^.begin_ > 1) and (ft[o^.begin_] = '.') then
      begin
        qb := o^.begin_ - 1;
        while (qb > 0) and isWordCh(ft[qb]) do
          qb := qb - 1;
        if lowerStr(copy(ft, qb + 1, o^.begin_ - 1 - qb)) = lowerStr(srcName) then
        begin
          fe := editsOfFile(edits, p, ft);
          listAdd(fe^.edits, newEdit(qb, o^.begin_ - 1, destName));
        end;
      end;
      dup := false;
      for j := 0 to added.count - 1 do
        if nameStr(PName(listGet(added, j))) = p then
          dup := true;
      if (p <> destPath) and not dup then
      begin
        listAdd(added, intern(p));
        fu := usedUnits(ft);
        if pos('|' + lowerStr(destName) + '|', fu) = 0 then
        begin
          ed := addToUses(ft, o^.begin_, destName);
          if ed <> nil then
          begin
            fe := editsOfFile(edits, p, ft);
            listAdd(fe^.edits, ed);
          end;
        end;
      end;
    end;
  end;
  routineEdits := finishEdits(edits, newTexts);
end;

function resolveRoutine(params: PJVal; const uri: string; offset: longint; const op, unitName: string): PJVal;
var
  edits, newTexts, none: TPtrList;
  problem, asName: string;
begin
  problem := routineEdits(uri, offset, op, unitName, edits, newTexts, asName);
  listInit(none);
  if problem = '' then
  begin
    if op = 'move' then
      problem := newErrorProblem(newTexts, none, 'moving it')
    else
      problem := newErrorProblem(newTexts, none, 'the change');
  end;
  if problem <> '' then
  begin
    requestError := problem;
    exit(jNull);
  end;
  setEdit(params, edits);
  resolveRoutine := params;
end;

function resolveCodeAction(params: PJVal): PJVal;
var
  d, changes, lst, rg, ed, edit: PJVal;
  title, uri, problem: string;
  changes_, edits, newTexts: TPtrList;
  k, j, i: longint;
  c: PSigChange;
  fe: PFileEdits;
  te: PTextEdit;
begin
  resolveCodeAction := params;
  d := jGet(params, 'data');
  title := jAsString(jGet(params, 'title'), '');
  if not jIsKind(d, jkObject) or not jIsKind(jGet(d, 'uri'), jkString) or
     not jIsKind(jGet(d, 'offset'), jkInt) or (title = '') then
    exit;
  uri := jAsString(jGet(d, 'uri'), '');
  if jAsString(jGet(d, 'op'), '') = 'encapsulate' then
    exit(resolveEncapsulation(params, uri, jAsInt(jGet(d, 'offset'), 0)));
  if (jAsString(jGet(d, 'op'), '') = 'public') or (jAsString(jGet(d, 'op'), '') = 'private') or
     (jAsString(jGet(d, 'op'), '') = 'move') then
    exit(resolveRoutine(params, uri, jAsInt(jGet(d, 'offset'), 0), jAsString(jGet(d, 'op'), ''),
                        jAsString(jGet(d, 'unit'), '')));
  if jIsKind(jGet(d, 'op'), jkString) then { extract procedure or variable, inline variable }
    exit(resolveExtraction(params, uri, jAsInt(jGet(d, 'offset'), 0),
                           jAsInt(jGet(d, 'end'), jAsInt(jGet(d, 'offset'), 0)), jAsString(jGet(d, 'op'), '')));
  signatureChanges(uri, jAsInt(jGet(d, 'offset'), 0), changes_);
  for k := 0 to changes_.count - 1 do
  begin
    c := PSigChange(listGet(changes_, k));
    if c^.title <> title then
      continue;
    problem := signatureEdits(c, edits, newTexts);
    if (problem = '') and (newTexts.count = 0) then
      problem := 'there is nothing to change';
    if problem = '' then
      problem := newErrorProblem(newTexts, c^.placeholders, 'the change');
    if problem <> '' then
    begin
      requestError := problem;
      exit(jNull);
    end;
    changes := jObj;
    for j := 0 to edits.count - 1 do
    begin
      fe := PFileEdits(listGet(edits, j));
      lst := jArr;
      for i := 0 to fe^.edits.count - 1 do
      begin
        te := PTextEdit(listGet(fe^.edits, i));
        rg := jObj;
        jSet(rg, 'start', posJson(posOf(fe^.text, te^.b)));
        jSet(rg, 'end', posJson(posOf(fe^.text, te^.e)));
        ed := jObj;
        jSet(ed, 'range', rg);
        jSet(ed, 'newText', jStr(te^.newText));
        jAdd(lst, ed);
      end;
      jSet(changes, pathToUri(fe^.path), lst);
    end;
    edit := jObj;
    jSet(edit, 'changes', changes);
    jSet(params, 'edit', edit);
    exit(params);
  end;
  requestError := 'the code has changed: ask for the action again';
  resolveCodeAction := jNull;
end;

function workspaceSymbols(params: PJVal): PJVal;
var
  q, l: string;
  idxs, items: TPtrList;
  i, j, k, rank, at: longint;
  ix: PSymbolIndex;
  s, par: PSymbol;
  seen: TIntMap;
  out_, o, loc, rg: PJVal;
  ranks: TPtrList; { of PRankBox }
  sk: TSymKind;
  rb: PRankBox;
  x, y: PRankBox;
  tmp: pointer;

  function matches(const name: string): boolean;
  var
    ll: string;
    kk, cc: longint;
  begin
    ll := lowerStr(name);
    kk := 1;
    for cc := 1 to length(ll) do
      if (kk <= length(q)) and (ll[cc] = q[kk]) then
        kk := kk + 1;
    matches := kk = length(q) + 1;
  end;

begin
  q := lowerStr(jAsString(jGet(params, 'query'), ''));
  allIndexes(idxs);
  mapInit(seen);
  listInit(ranks);
  for i := 0 to idxs.count - 1 do
  begin
    ix := PSymbolIndex(listGet(idxs, i));
    for j := 0 to indexNumSymbols(ix) - 1 do
    begin
      s := indexSymbol(ix, j);
      if not s^.inOutline or (s^.kind = skParam) or (s^.kind = skLabel) then
        continue;
      if s^.parent >= 0 then
      begin
        par := indexSymbol(ix, s^.parent);
        sk := par^.kind;
        if ((sk = skRoutine) or (sk = skMethod) or (sk = skConstructor)) and (s^.kind <> skRoutine) then
          continue; { a local }
      end;
      if not matches(s^.name) then
        continue;
      k := intern(indexFileName(ix, s^.file_) + '#' + intToStr(s^.nameBegin))^.id;
      if mapHas(seen, k) then
        continue;
      mapPut(seen, k, @seen);
      rg := rangeOf(ix, s^.file_, s^.nameBegin, s^.nameEnd);
      if rg = nil then
        continue;
      l := lowerStr(s^.name);
      if l = q then
        rank := 0
      else if copy(l, 1, length(q)) = q then
        rank := 1
      else if (length(q) = 0) or (pos(q, l) > 0) then
        rank := 2
      else
        rank := 3;
      o := jObj;
      jSet(o, 'name', jStr(s^.name));
      jSet(o, 'kind', jInt(lspSymbolKind(s^.kind)));
      loc := jObj;
      jSet(loc, 'uri', jStr(pathToUri(indexFileName(ix, s^.file_))));
      jSet(loc, 'range', rg);
      jSet(o, 'location', loc);
      if s^.parent >= 0 then
        jSet(o, 'containerName', jStr(indexSymbol(ix, s^.parent)^.name));
      rb := PRankBox(arenaAlloc(sizeof(TRankBox)));
      rb^.rank := rank;
      rb^.name := l;
      rb^.j := o;
      listAdd(ranks, rb);
    end;
  end;
  { a stable sort by (rank, name) }
  for i := 1 to ranks.count - 1 do
  begin
    j := i;
    while j > 0 do
    begin
      x := PRankBox(listGet(ranks, j - 1));
      y := PRankBox(listGet(ranks, j));
      if (y^.rank < x^.rank) or ((y^.rank = x^.rank) and (y^.name < x^.name)) then
      begin
        tmp := listGet(ranks, j);
        listSet(ranks, j, listGet(ranks, j - 1));
        listSet(ranks, j - 1, tmp);
        j := j - 1;
      end
      else
        break;
    end;
  end;
  out_ := jArr;
  for i := 0 to ranks.count - 1 do
  begin
    if i >= 200 then
      break;
    jAdd(out_, PRankBox(listGet(ranks, i))^.j);
  end;
  workspaceSymbols := out_;
end;

{ --- Folding, semantic tokens, inlay hints, quick fixes --- }

type
  PFold = ^TFold;
  TFold = record
    start, end_: longint; { lines, 0-based; end_ is the last line folded }
    kind: string;         { 'comment', 'region' or '' }
  end;

  TOpenBlock = record
    line, kind: longint; { 0 begin-like (ends with `end`), 1 repeat, 2 record-like }
  end;

function isIdentStart(c: char): boolean;
begin
  isIdentStart := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or (c = '_');
end;

function wordAt(const t: string; from: longint): string;
var
  j: longint;
begin
  j := from;
  while (j < length(t)) and isWordCh(ch(t, j)) do
    j := j + 1;
  wordAt := copy(t, from + 1, j - from);
end;

function foldingRanges(params: PJVal): PJVal;
var
  td, res, o: PJVal;
  path, t, prev, w, d, nxt: string;
  doc: PDoc;
  folds: TPtrList;
  stack: array of TOpenBlock;
  sp: longint;
  regions, ifs: array of longint;
  nReg, nIf: longint;
  line, i, n, b, j, s, bodyBegin: longint;
  c: char;
  brace, paren, forward_, modifier: boolean;
  tmp: pointer;
  f, f2: PFold;

  procedure fold(s0, e0: longint; const k: string);
  var
    ff: PFold;
  begin
    if e0 > s0 then
    begin
      ff := PFold(arenaAlloc(sizeof(TFold)));
      ff^.start := s0;
      ff^.end_ := e0;
      ff^.kind := k;
      listAdd(folds, ff);
    end;
  end;

  procedure push(l, k: longint);
  begin
    if sp >= length(stack) then
      setlength(stack, sp + 64);
    stack[sp].line := l;
    stack[sp].kind := k;
    sp := sp + 1;
  end;

begin
  res := jArr;
  foldingRanges := res;
  td := jGet(params, 'textDocument');
  if not jIsKind(jGet(td, 'uri'), jkString) or not uriToPath(jAsString(jGet(td, 'uri'), ''), path) then
    exit;
  doc := findDoc(keyOf(path));
  if doc = nil then
    exit;
  t := doc^.text;
  listInit(folds);
  setlength(stack, 64);
  setlength(regions, 16);
  setlength(ifs, 16);
  sp := 0;
  nReg := 0;
  nIf := 0;
  line := 0;
  prev := '';
  i := 0;
  n := length(t);
  while i < n do
  begin
    c := ch(t, i);
    if c = #10 then
    begin
      line := line + 1;
      i := i + 1;
      continue;
    end;
    if c = '''' then
    begin { a string: to the closing quote on the line }
      i := i + 1;
      while (i < n) and (ch(t, i) <> #10) do
      begin
        if ch(t, i) = '''' then
        begin
          if (i + 1 < n) and (ch(t, i + 1) = '''') then
          begin
            i := i + 2;
            continue;
          end;
          i := i + 1;
          break;
        end;
        i := i + 1;
      end;
      prev := '';
      continue;
    end;
    if (c = '/') and (i + 1 < n) and (ch(t, i + 1) = '/') then
    begin
      while (i < n) and (ch(t, i) <> #10) do
        i := i + 1;
      continue;
    end;
    brace := c = '{';
    paren := (c = '(') and (i + 1 < n) and (ch(t, i + 1) = '*');
    if brace or paren then
    begin
      s := line;
      b := i;
      if paren then
        i := i + 2
      else
        i := i + 1;
      while i < n do
      begin
        if brace then
        begin
          if ch(t, i) = '}' then
            break;
        end
        else if (ch(t, i) = '*') and (i + 1 < n) and (ch(t, i + 1) = ')') then
          break;
        if ch(t, i) = #10 then
          line := line + 1;
        i := i + 1;
      end;
      bodyBegin := b;
      j := i;
      if paren then
        i := i + 2
      else
        i := i + 1;
      if i > n then
        i := n;
      if brace and (j - bodyBegin > 1) and (ch(t, bodyBegin + 1) = '$') then
      begin { a directive }
        d := lowerStr(wordAt(t, bodyBegin + 2));
        if d = 'region' then
        begin
          if nReg >= length(regions) then
            setlength(regions, nReg + 16);
          regions[nReg] := s;
          nReg := nReg + 1;
        end
        else if d = 'endregion' then
        begin
          if nReg > 0 then
          begin
            fold(regions[nReg - 1], line, 'region'); { the whole region, its end too }
            nReg := nReg - 1;
          end;
        end
        else if (d = 'ifdef') or (d = 'ifndef') or (d = 'if') or (d = 'ifopt') then
        begin
          if nIf >= length(ifs) then
            setlength(ifs, nIf + 16);
          ifs[nIf] := s;
          nIf := nIf + 1;
        end
        else if (d = 'endif') or (d = 'ifend') then
        begin
          if nIf > 0 then
          begin
            fold(ifs[nIf - 1], line - 1, 'region'); { $endif stays visible }
            nIf := nIf - 1;
          end;
        end;
      end
      else
        fold(s, line, 'comment');
      continue;
    end;
    if isIdentStart(c) then
    begin
      b := i;
      while (i < n) and isWordCh(ch(t, i)) do
        i := i + 1;
      w := lowerStr(copy(t, b + 1, i - b));
      if (b > 0) and (ch(t, b - 1) = '@') then { (@end in an asm block is a label) }
        w := '@' + w;
      if (w = 'begin') or (w = 'try') or (w = 'asm') then
        push(line, 0)
      else if w = 'repeat' then
        push(line, 1)
      else if w = 'case' then
      begin
        if (sp = 0) or (stack[sp - 1].kind <> 2) then
          push(line, 0);
      end
      else if (w = 'record') or (w = 'object') or (w = 'class') or (w = 'interface') or
              (w = 'dispinterface') then
      begin
        { a type: after `=` (or `packed`), and not `class of`, `class;`, `class procedure` }
        j := i;
        while (j < n) and ((ch(t, j) = ' ') or (ch(t, j) = #9)) do
          j := j + 1;
        nxt := lowerStr(wordAt(t, j));
        forward_ := (j < n) and (ch(t, j) = ';');
        modifier := (w = 'class') and ((nxt = 'of') or (nxt = 'procedure') or (nxt = 'function') or
                    (nxt = 'constructor') or (nxt = 'destructor') or (nxt = 'operator') or
                    (nxt = 'var') or (nxt = 'property'));
        if ((prev = '=') or (prev = 'packed')) and not forward_ and not modifier then
          push(line, 2);
      end
      else if w = 'end' then
      begin
        if (sp > 0) and (stack[sp - 1].kind <> 1) then
        begin
          { the lines up to the one before `end`: the closing line stays visible }
          fold(stack[sp - 1].line, line - 1, '');
          sp := sp - 1;
        end;
      end
      else if w = 'until' then
      begin
        if (sp > 0) and (stack[sp - 1].kind = 1) then
        begin
          fold(stack[sp - 1].line, line - 1, '');
          sp := sp - 1;
        end;
      end;
      prev := w;
      continue;
    end;
    if c = '=' then
      prev := '='
    else if not isSpaceCh(c) then
      prev := '';
    i := i + 1;
  end;
  { sorted by start, the longer first }
  for i := 1 to folds.count - 1 do
  begin
    f := PFold(listGet(folds, i));
    j := i - 1;
    while j >= 0 do
    begin
      f2 := PFold(listGet(folds, j));
      if (f2^.start > f^.start) or ((f2^.start = f^.start) and (f2^.end_ < f^.end_)) then
      begin
        listSet(folds, j + 1, f2);
        j := j - 1;
      end
      else
        break;
    end;
    listSet(folds, j + 1, f);
  end;
  for i := 0 to folds.count - 1 do
  begin
    f := PFold(listGet(folds, i));
    o := jObj;
    jSet(o, 'startLine', jInt(f^.start));
    jSet(o, 'endLine', jInt(f^.end_));
    if f^.kind <> '' then
      jSet(o, 'kind', jStr(f^.kind));
    jAdd(res, o);
  end;
  tmp := nil;
end;

function tokenType(k: TSymKind): longint;
begin
  case k of
    skProgram, skUnit: tokenType := 0;
    skType: tokenType := 1;
    skClass: tokenType := 2;
    skInterface: tokenType := 3;
    skRecord: tokenType := 4;
    skEnum: tokenType := 5;
    skEnumMember: tokenType := 6;
    skRoutine: tokenType := 7;
    skMethod, skConstructor: tokenType := 8;
    skProperty: tokenType := 9;
    skVar, skConst, skField: tokenType := 10;
    skParam: tokenType := 11;
  else
    tokenType := -1;
  end;
end;

function semanticTokensLegend: PJVal;
const
  types: array[0..11] of string = ('namespace', 'type', 'class', 'interface', 'struct', 'enum',
                                   'enumMember', 'function', 'method', 'property', 'variable',
                                   'parameter');
  mods: array[0..2] of string = ('declaration', 'readonly', 'defaultLibrary');
var
  l, a, b: PJVal;
  i: longint;
begin
  a := jArr;
  for i := 0 to 11 do
    jAdd(a, jStr(types[i]));
  b := jArr;
  for i := 0 to 2 do
    jAdd(b, jStr(mods[i]));
  l := jObj;
  jSet(l, 'tokenTypes', a);
  jSet(l, 'tokenModifiers', b);
  semanticTokensLegend := l;
end;

type
  PTok = ^TTok;
  TTok = record
    b, e, ty, mods: longint;
  end;

procedure sortTokens(var l: TPtrList);
var
  i, j: longint;
  t: PTok;
begin
  for i := 1 to l.count - 1 do
  begin
    t := PTok(listGet(l, i));
    j := i - 1;
    while (j >= 0) and (PTok(listGet(l, j))^.b > t^.b) do
    begin
      listSet(l, j + 1, listGet(l, j));
      j := j - 1;
    end;
    listSet(l, j + 1, t);
  end;
end;

function semanticTokens(params: PJVal): PJVal;
var
  idx: PSymbolIndex;
  file_, off, i, nb, ne, dl, dc, prevLine, prevChar, prevEnd: longint;
  m: TEditMap;
  text: string;
  data, res: PJVal;
  toks: TPtrList;
  first: boolean;
  doc: PDoc;
  rf: PReference;
  tk: PTok;
  pb, pe: TPosition;

  procedure add(sy: longint; b, e: longint; decl: boolean);
  var
    s: PSymbol;
    ty, mods, nb2, ne2, q: longint;
    skip: boolean;
    t2: PTok;
  begin
    s := indexSymbol(idx, sy);
    ty := tokenType(s^.kind);
    if ty < 0 then
      exit;
    mods := 0;
    if decl then
      mods := 1;
    if (s^.kind = skConst) or (s^.kind = skEnumMember) then
      mods := mods + 2;
    if (indexLibraryDir(idx) <> '') and (s^.file_ < idx^.files.count) and
       (copy(indexFileName(idx, s^.file_), 1, length(indexLibraryDir(idx))) = indexLibraryDir(idx)) then
      mods := mods + 4;
    nb2 := b;
    ne2 := e;
    if not m.same then
      if not editToNew(m, b, nb2) or not editToNew(m, e, ne2) then
        exit;
    if (ne2 <= nb2) or (ne2 > length(text)) then
      exit;
    skip := false;
    for q := nb2 to ne2 - 1 do
      if ch(text, q) = #10 then
        skip := true;
    if skip then
      exit;
    t2 := PTok(arenaAlloc(sizeof(TTok)));
    t2^.b := nb2;
    t2^.e := ne2;
    t2^.ty := ty;
    t2^.mods := mods;
    listAdd(toks, t2);
  end;

begin
  data := jArr;
  res := jObj;
  jSet(res, 'data', data);
  semanticTokens := res;
  if not queryTarget(params, idx, file_, off, false) then
    exit;
  m := editMapFor(idx, file_);
  text := indexText(idx, file_);
  if not m.same then
  begin
    doc := findDoc(indexFileName(idx, file_));
    if doc <> nil then
      text := doc^.text;
  end;
  listInit(toks);
  for i := 0 to indexNumSymbols(idx) - 1 do
    if (indexSymbol(idx, i)^.file_ = file_) and
       (indexSymbol(idx, i)^.nameEnd > indexSymbol(idx, i)^.nameBegin) then
      add(i, indexSymbol(idx, i)^.nameBegin, indexSymbol(idx, i)^.nameEnd, true);
  for i := 0 to indexNumRefs(idx) - 1 do
  begin
    rf := indexRef(idx, i);
    if rf^.file_ = file_ then
      add(rf^.sym, rf^.begin_, rf^.end_, false);
  end;
  sortTokens(toks);
  prevLine := 0;
  prevChar := 0;
  prevEnd := 0;
  first := true;
  for i := 0 to toks.count - 1 do
  begin
    tk := PTok(listGet(toks, i));
    if not first and (tk^.b < prevEnd) then
      continue; { a name written twice for the same place }
    first := false;
    prevEnd := tk^.e;
    pb := posOf(text, tk^.b);
    pe := posOf(text, tk^.e);
    dl := pb.line - prevLine;
    if dl <> 0 then
      dc := pb.character
    else
      dc := pb.character - prevChar;
    jAdd(data, jInt(dl));
    jAdd(data, jInt(dc));
    jAdd(data, jInt(pe.character - pb.character));
    jAdd(data, jInt(tk^.ty));
    jAdd(data, jInt(tk^.mods));
    prevLine := pb.line;
    prevChar := pb.character;
  end;
  nb := 0;
  ne := 0;
  if nb < ne then
    exit;
end;

function inlayHints(params: PJVal): PJVal;
var
  idx: PSymbolIndex;
  file_, off, i, at, from, to_: longint;
  m: TEditMap;
  text: string;
  res, rg, o, lab: PJVal;
  doc: PDoc;
  h: PHint;

  function pointOf(p: PJVal): longint;
  var
    ps: TPosition;
  begin
    ps.line := jAsInt(jGet(p, 'line'), 0);
    ps.character := jAsInt(jGet(p, 'character'), 0);
    if length(text) = 0 then
      pointOf := 0
    else
      pointOf := offsetAt(PCharArray(@text[1]), length(text), ps, utf16);
  end;

begin
  res := jArr;
  inlayHints := res;
  if not queryTarget(params, idx, file_, off, false) then
    exit;
  m := editMapFor(idx, file_);
  text := indexText(idx, file_);
  if not m.same then
  begin
    doc := findDoc(indexFileName(idx, file_));
    if doc <> nil then
      text := doc^.text;
  end;
  from := 0;
  to_ := length(text);
  rg := jGet(params, 'range');
  if jIsKind(rg, jkObject) then
  begin
    if jIsKind(jGet(rg, 'start'), jkObject) then
      from := pointOf(jGet(rg, 'start'));
    if jIsKind(jGet(rg, 'end'), jkObject) then
      to_ := pointOf(jGet(rg, 'end'));
  end;
  for i := 0 to indexNumHints(idx) - 1 do
  begin
    h := indexHint(idx, i);
    if h^.file_ <> file_ then
      continue;
    at := h^.offset;
    if not m.same then
      if not editToNew(m, h^.offset, at) then
        continue;
    if (at < from) or (at > to_) then
      continue;
    o := jObj;
    jSet(o, 'position', posJson(posOf(text, at)));
    lab := jStr(h^.label_);
    jSet(o, 'label', lab);
    if h^.isType then
      jSet(o, 'kind', jInt(1));
    if h^.padLeft then
      jSet(o, 'paddingLeft', jBool(true));
    jAdd(res, o);
  end;
end;

{ the text of a unit: the editor's if it is open, else the file's }
function unitText(const path: string; var tx: string): boolean;
var
  doc: PDoc;
  data: PCharArray;
  len: int64;
  j: longint;
begin
  unitText := false;
  doc := findDoc(path);
  if doc <> nil then
    tx := doc^.text
  else
  begin
    if not sysIsRegularFile(path) or not sysReadFile(path, data, len) then
      exit;
    setlength(tx, len);
    for j := 1 to len do
      tx[j] := data^[j - 1];
  end;
  unitText := true;
end;

{ the names of a usedUnits answer, '|a|b|', added to names (unless seen,
  at most 64 in all) }
procedure addUsedNames(const used: string; var names: TPtrList);
var
  k, start, q: longint;
  n: string;
  seen: boolean;
begin
  start := 2;
  for k := 2 to length(used) do
    if used[k] = '|' then
    begin
      n := copy(used, start, k - start);
      start := k + 1;
      seen := false;
      for q := 0 to names.count - 1 do
        if nameStr(PName(listGet(names, q))) = n then
          seen := true;
      if not seen and (names.count < 64) then
        listAdd(names, intern(n));
    end;
end;

{ the texts (PUnitText) of the units file_ (its text t) uses, and of those
  they use, and so on (at most 64), in the order their uses clauses name them }
procedure usedUnitTexts(const file_, t: string; var texts: TPtrList);
var
  units, names: TPtrList;
  k, q: longint;
  u, found: PUnitInfo;
  tx: string;
  ut: PUnitText;
begin
  listInit(texts);
  unitsFor(file_, units);
  listInit(names);
  addUsedNames(usedUnits(t), names);
  k := 0;
  while k < names.count do
  begin
    found := nil;
    for q := 0 to units.count - 1 do
    begin
      u := PUnitInfo(listGet(units, q));
      if (found = nil) and (lowerStr(u^.ui^.name) = nameStr(PName(listGet(names, k)))) then
        found := u;
    end;
    if (found <> nil) and unitText(found^.path, tx) then
    begin
      addUsedNames(usedUnits(tx), names);
      ut := PUnitText(arenaAlloc(sizeof(TUnitText)));
      ut^.text := tx;
      listAdd(texts, ut);
    end;
    k := k + 1;
  end;
end;

{ Quick fixes: from the diagnostics the client sends back (their messages),
  over the text as it is. Each is one edit to the file. Class completion
  (pcrefactor), from the type or method body at the range, or as a quick fix. }
function codeActions(params: PJVal): PJVal;
var
  res, td, ctx, diags, dv, rg, dm, act, edit, ch_, chs, ds, only, kept: PJVal;
  path, uri, t, msg, name, rest, line_, tl, completed, kind: string;
  doc: PDoc;
  i, q, endq, ms, k, lb, le, atOff, nDiags, nFound: longint;
  b, e, at: TPosition;
  keep: boolean;
  lead, used: string;
  units, ranges, uses_, orgEdits: TPtrList;
  u: PUnitInfo;
  te: PTextEdit;
  found: array[0..4] of string;
  idx: PSymbolIndex;
  fileNo, impl, f: longint;
  words, byFile: TIntMap;
  ref: PReference;
  inUses: boolean;
  fl: PLongintCell;
  uu: PUnitUse;
  lst: PJVal;
  implemented: string; { the titles offered, '|' between }
  sigs: TPtrList;      { PSigChange }
  ex: PExtraction;
  encEdits, encTexts: TPtrList;
  rt: TTarget;
  rname, asName, usedList, uname: string;
  ui, uj: longint;
  a3, d3: PJVal;
  others: TPtrList;    { PUnitText }
  othersRead: boolean;

  function posIn(p: PJVal): TPosition;
  var
    r: TPosition;
  begin
    r.line := jAsInt(jGet(p, 'line'), 0);
    r.character := jAsInt(jGet(p, 'character'), 0);
    posIn := r;
  end;

  procedure action(const title: string; diag: PJVal; pb, pe: TPosition; const newText: string;
                   preferred: boolean);
  var
    a2, ed, cs, lst, rr: PJVal;
  begin
    ed := jObj;
    rr := jObj;
    jSet(rr, 'start', posJson(pb));
    jSet(rr, 'end', posJson(pe));
    jSet(ed, 'range', rr);
    jSet(ed, 'newText', jStr(newText));
    lst := jArr;
    jAdd(lst, ed);
    cs := jObj;
    jSet(cs, uri, lst);
    a2 := jObj;
    jSet(a2, 'title', jStr(title));
    jSet(a2, 'kind', jStr('quickfix'));
    ds := jArr;
    jAdd(ds, diag);
    jSet(a2, 'diagnostics', ds);
    rr := jObj;
    jSet(rr, 'changes', cs);
    jSet(a2, 'edit', rr);
    if preferred then
      jSet(a2, 'isPreferred', jBool(true));
    jAdd(res, a2);
  end;

  { class completion: its edits, in one action; once for each type }
  procedure implementations(at: longint; diag: PJVal);
  var
    acts: TPtrList;
    a2, lst, ed, rr, cs: PJVal;
    j, q: longint;
    te: PTextEdit;
    im: PImplementation;
  begin
    if not inClassDecl(t, at) then
      exit;
    if not othersRead then
    begin
      usedUnitTexts(keyOf(path), t, others);
      othersRead := true;
    end;
    implementAt(t, at, others, acts);
    for q := 0 to acts.count - 1 do
    begin
      im := PImplementation(listGet(acts, q));
      if (diag <> nil) and (copy(im^.title, 1, 19) <> 'Implement interface') then
        continue;
      if pos('|' + im^.title + '|', implemented) > 0 then
        continue;
      implemented := implemented + im^.title + '|';
      lst := jArr;
      for j := 0 to im^.edits.count - 1 do
      begin
        te := PTextEdit(listGet(im^.edits, j));
        ed := jObj;
        rr := jObj;
        jSet(rr, 'start', posJson(posOf(t, te^.b)));
        jSet(rr, 'end', posJson(posOf(t, te^.e)));
        jSet(ed, 'range', rr);
        jSet(ed, 'newText', jStr(te^.newText));
        jAdd(lst, ed);
      end;
      cs := jObj;
      jSet(cs, uri, lst);
      a2 := jObj;
      jSet(a2, 'title', jStr(im^.title));
      if diag <> nil then
      begin
        jSet(a2, 'kind', jStr('quickfix'));
        ds := jArr;
        jAdd(ds, diag);
        jSet(a2, 'diagnostics', ds);
      end
      else
        jSet(a2, 'kind', jStr('refactor.rewrite'));
      rr := jObj;
      jSet(rr, 'changes', cs);
      jSet(a2, 'edit', rr);
      jAdd(res, a2);
    end;
  end;

  procedure offerRefactor(const title, kind, op: string; ob, oe: longint);
  var
    a2, dt: PJVal;
  begin
    a2 := jObj;
    jSet(a2, 'title', jStr(title));
    jSet(a2, 'kind', jStr(kind));
    dt := jObj;
    jSet(dt, 'uri', jStr(uri));
    jSet(dt, 'op', jStr(op));
    jSet(dt, 'offset', jInt(ob));
    jSet(dt, 'end', jInt(oe));
    jSet(a2, 'data', dt);
    jAdd(res, a2);
  end;

  procedure completion(cc: PClassCompletion; diag: PJVal);
  var
    a2, lst, ed, rr, cs: PJVal;
    j: longint;
    te: PTextEdit;
  begin
    if cc = nil then
      exit;
    if pos('|' + lowerStr(cc^.className) + '|', completed) > 0 then
      exit;
    completed := completed + lowerStr(cc^.className) + '|';
    lst := jArr;
    for j := 0 to cc^.edits.count - 1 do
    begin
      te := PTextEdit(listGet(cc^.edits, j));
      ed := jObj;
      rr := jObj;
      jSet(rr, 'start', posJson(posOf(t, te^.b)));
      jSet(rr, 'end', posJson(posOf(t, te^.e)));
      jSet(ed, 'range', rr);
      jSet(ed, 'newText', jStr(te^.newText));
      jAdd(lst, ed);
    end;
    cs := jObj;
    jSet(cs, uri, lst);
    a2 := jObj;
    jSet(a2, 'title', jStr('Complete class ''' + cc^.className + ''''));
    if diag <> nil then
    begin
      jSet(a2, 'kind', jStr('quickfix'));
      ds := jArr;
      jAdd(ds, diag);
      jSet(a2, 'diagnostics', ds);
    end
    else
      jSet(a2, 'kind', jStr('refactor.rewrite'));
    rr := jObj;
    jSet(rr, 'changes', cs);
    jSet(a2, 'edit', rr);
    jAdd(res, a2);
  end;

begin
  res := jArr;
  codeActions := res;
  completed := '|';
  td := jGet(params, 'textDocument');
  ctx := jGet(params, 'context');
  if not jIsKind(td, jkObject) or not jIsKind(ctx, jkObject) then
    exit;
  if not jIsKind(jGet(td, 'uri'), jkString) then
    exit;
  uri := jAsString(jGet(td, 'uri'), '');
  if not uriToPath(uri, path) then
    exit;
  doc := findDoc(keyOf(path));
  diags := jGet(ctx, 'diagnostics');
  if doc = nil then
    exit;
  t := doc^.text;
  nDiags := 0;
  if jIsKind(diags, jkArray) then
    nDiags := jCount(diags);
  for i := 0 to nDiags - 1 do
  begin
    dv := PJVal(listGet(diags^.items, i));
    rg := jGet(dv, 'range');
    if not jIsKind(rg, jkObject) or not jIsKind(jGet(rg, 'start'), jkObject) or
       not jIsKind(jGet(rg, 'end'), jkObject) or not jIsKind(jGet(dv, 'message'), jkString) then
      continue;
    b := posIn(jGet(rg, 'start'));
    e := posIn(jGet(rg, 'end'));
    msg := jAsString(jGet(dv, 'message'), '');
    { "method 'C.M' is declared but never implemented", "class 'C' has no method 'M'" }
    if (copy(msg, 1, 8) = 'method ''') and (length(msg) > 43) and
       (copy(msg, length(msg) - 34, 35) = ''' is declared but never implemented') then
    begin
      rest := copy(msg, 9, length(msg) - 43);
      q := length(rest);
      while (q > 0) and (rest[q] <> '.') do
        q := q - 1;
      if q > 0 then
        completion(completeClassNamed(t, copy(rest, 1, q - 1)), dv);
    end;
    if (copy(msg, 1, 7) = 'class ''') and (findText(msg, ''' has no method ''', 0) >= 0) then
    begin
      rest := copy(msg, 8, length(msg));
      completion(completeClassNamed(t, copy(rest, 1, findChar(rest, '''', 0))), dv);
    end;
    { "use of undeclared identifier 'X'", "unknown type name 'X'": the units
      that declare it, added to uses }
    lead := '';
    if copy(msg, 1, 30) = 'use of undeclared identifier ''' then
      lead := 'use of undeclared identifier '''
    else if copy(msg, 1, 19) = 'unknown type name ''' then
      lead := 'unknown type name ''';
    if lead <> '' then
    begin
      rest := copy(msg, length(lead) + 1, length(msg));
      endq := findChar(rest, '''', 0);
      if endq >= 0 then
        rest := copy(rest, 1, endq);
      name := lowerStr(rest);
      used := usedUnits(t);
      unitsFor(keyOf(path), units);
      nFound := 0;
      for k := 0 to units.count - 1 do
      begin
        u := PUnitInfo(listGet(units, k));
        if (pos('|' + name + '|', u^.lower) > 0) and
           (pos('|' + lowerStr(u^.ui^.name) + '|', used) = 0) then
        begin
          if nFound < 5 then
            found[nFound] := u^.ui^.name;
          nFound := nFound + 1;
        end;
      end;
      atOff := 0;
      if length(t) > 0 then
        atOff := offsetAt(PCharArray(@t[1]), length(t), b, utf16);
      for k := 0 to nFound - 1 do
        if k < 5 then
        begin
          te := addToUses(t, atOff, found[k]);
          if te <> nil then
            action('Add ''' + found[k] + ''' to uses', dv, posOf(t, te^.b), posOf(t, te^.e),
                   te^.newText, nFound = 1);
        end;
    end;
    { "...; did you mean 'name'?" }
    q := findText(msg, 'did you mean ''', 0);
    if q >= 0 then
    begin
      rest := copy(msg, q + 15, length(msg));
      endq := findChar(rest, '''', 0);
      if endq > 0 then
        action('Change to ''' + copy(rest, 1, endq) + '''', dv, b, e, copy(rest, 1, endq), true);
    end;
    { "expected ';' ...": the ';' goes where the token before it ends }
    if copy(msg, 1, 12) = 'expected '';''' then
      action('Insert '';''', dv, e, e, ';', true);
    { a missing modeswitch: after the header ; }
    ms := findText(msg, '{$modeswitch ', 0);
    if ms >= 0 then
    begin
      name := wordAt(msg, ms + 13);
      if (name <> '') and (findText(t, '{$modeswitch ' + name, 0) < 0) then
      begin
        { the first ';' outside a comment or string: the end of `program x;` }
        k := 0;
        while (k < length(t)) and (ch(t, k) <> ';') do
        begin
          if ch(t, k) = '{' then
            k := findChar(t, '}', k)
          else if copy(t, k + 1, 2) = '(*' then
          begin
            q := findText(t, '*)', k);
            if q < 0 then
              k := -1
            else
              k := q + 1;
          end
          else if copy(t, k + 1, 2) = '//' then
            k := findChar(t, #10, k);
          if k < 0 then
            break;
          k := k + 1;
        end;
        if (k >= 0) and (k < length(t)) then
        begin
          at := posOf(t, k + 1);
          action('Add {$modeswitch ' + name + '}', dv, at, at, #10'{$modeswitch ' + name + '}', false);
        end;
      end;
    end;
    { "variable 'x' is declared but never used": the line, if it holds just that }
    if (copy(msg, 1, 10) = 'variable ''') and (findText(msg, 'is declared but never used', 0) >= 0) then
    begin
      rest := copy(msg, 11, length(msg));
      endq := findChar(rest, '''', 0);
      if endq < 0 then
        endq := length(rest);
      name := copy(rest, 1, endq);
      lb := b.line;
      { the start of the line }
      atOff := 0;
      k := 0;
      while (k < b.line) and (atOff < length(t)) do
      begin
        if ch(t, atOff) = #10 then
          k := k + 1;
        atOff := atOff + 1;
      end;
      lb := atOff;
      le := findChar(t, #10, lb);
      if le >= 0 then
      begin
        line_ := copy(t, lb + 1, le - lb);
        while (line_ <> '') and isSpaceCh(line_[length(line_)]) do
          line_ := copy(line_, 1, length(line_) - 1);
        tl := line_;
        while (tl <> '') and isSpaceCh(tl[1]) do
          tl := copy(tl, 2, length(tl));
        rest := copy(tl, length(name) + 1, length(tl));
        while (rest <> '') and isSpaceCh(rest[1]) do
          rest := copy(rest, 2, length(rest));
        if (copy(tl, 1, length(name)) = name) and
           ((length(tl) <= length(name)) or not isWordCh(tl[length(name) + 1])) and
           (copy(rest, 1, 1) = ':') and (copy(tl, length(tl), 1) = ';') and
           (findChar(tl, ',', 0) < 0) and (findChar(tl, '=', 0) < 0) then
        begin
          at.line := b.line;
          at.character := 0;
          rg := nil;
          dm := nil;
          edit := nil;
          ch_ := nil;
          chs := nil;
          act := nil;
          e.line := b.line + 1;
          e.character := 0;
          action('Remove the unused variable ''' + name + '''', dv, at, e, '', false);
        end;
      end;
    end;
  end;
  { organise uses: from what the analysis saw (the text unchanged since) and
    the words of the text }
  idx := indexFor(keyOf(path), fileNo);
  if (idx <> nil) and (fileNo >= 0) and (indexText(idx, fileNo) = t) then
  begin
    used := usedUnits(t);
    wordsUsed(t, words);
    usesRanges(t, ranges);
    impl := implementationAt(t);
    mapInit(byFile);
    for k := 0 to idx^.refs.count - 1 do
    begin
      ref := PReference(listGet(idx^.refs, k));
      if (ref^.file_ <> fileNo) or (ref^.sym < 0) or (ref^.sym >= indexNumSymbols(idx)) then
        continue;
      inUses := false;
      for q := 0 to ranges.count - 1 do
        if (PTextEdit(listGet(ranges, q))^.b <= ref^.begin_) and
           (ref^.begin_ < PTextEdit(listGet(ranges, q))^.e) then
          inUses := true;
      if inUses then
        continue;
      fl := PLongintCell(mapGet(byFile, indexSymbol(idx, ref^.sym)^.file_ + 1));
      if fl = nil then
      begin
        fl := PLongintCell(arenaAlloc(sizeof(longint)));
        fl^ := 0;
        mapPut(byFile, indexSymbol(idx, ref^.sym)^.file_ + 1, fl);
      end;
      if (impl < 0) or (ref^.begin_ < impl) then
        fl^ := fl^ or 1
      else
        fl^ := fl^ or 2;
    end;
    unitsFor(keyOf(path), units);
    listInit(uses_);
    for k := 0 to units.count - 1 do
    begin
      u := PUnitInfo(listGet(units, k));
      name := lowerStr(u^.ui^.name);
      f := indexFileOf(idx, u^.path);
      if (f < 0) or (pos('|' + name + '|', used) = 0) then
        continue; { (a unit the analysis did not read: as it is) }
      uu := PUnitUse(arenaAlloc(sizeof(TUnitUse)));
      uu^.name := name;
      uu^.keep := u^.keep;
      uu^.names := u^.lowerNames;
      uu^.where := 0;
      fl := PLongintCell(mapGet(byFile, f + 1));
      if fl <> nil then
        uu^.where := fl^;
      for q := 0 to u^.lowerNames.count - 1 do
        uu^.where := uu^.where or wordFlags(words, nameStr(PName(listGet(u^.lowerNames, q))));
      uu^.where := uu^.where or wordFlags(words, name);
      listAdd(uses_, uu);
    end;
    organiseUses(t, uses_, orgEdits);
    if orgEdits.count > 0 then
    begin
      lst := jArr;
      for k := 0 to orgEdits.count - 1 do
      begin
        te := PTextEdit(listGet(orgEdits, k));
        edit := jObj;
        rg := jObj;
        jSet(rg, 'start', posJson(posOf(t, te^.b)));
        jSet(rg, 'end', posJson(posOf(t, te^.e)));
        jSet(edit, 'range', rg);
        jSet(edit, 'newText', jStr(te^.newText));
        jAdd(lst, edit);
      end;
      chs := jObj;
      jSet(chs, uri, lst);
      edit := jObj;
      jSet(edit, 'changes', chs);
      act := jObj;
      jSet(act, 'title', jStr('Organise uses'));
      jSet(act, 'kind', jStr('source.organizeImports'));
      jSet(act, 'edit', edit);
      jAdd(res, act);
    end;
  end;
  { from the type declaration, or a method body, at the start of the range }
  rg := jGet(params, 'range');
  if jIsKind(rg, jkObject) and jIsKind(jGet(rg, 'start'), jkObject) and (length(t) > 0) then
  begin
    b := posIn(jGet(rg, 'start'));
    completion(completeClassAt(t, offsetAt(PCharArray(@t[1]), length(t), b, utf16)), nil);
  end;
  { implement an interface, override a virtual method: the class there (a
    quick fix for an interface's methods not implemented) }
  implemented := '|';
  othersRead := false;
  for i := 0 to nDiags - 1 do
  begin
    dv := PJVal(listGet(diags^.items, i));
    msg := jAsString(jGet(dv, 'message'), '');
    if (copy(msg, 1, 7) = 'class ''') and (pos(''' does not implement ''', msg) > 0) and
       jIsKind(jGet(dv, 'range'), jkObject) and jIsKind(jGet(jGet(dv, 'range'), 'start'), jkObject) and
       (length(t) > 0) then
      implementations(offsetAt(PCharArray(@t[1]), length(t), posIn(jGet(jGet(dv, 'range'), 'start')), utf16), dv);
  end;
  rg := jGet(params, 'range');
  if jIsKind(rg, jkObject) and jIsKind(jGet(rg, 'start'), jkObject) and (length(t) > 0) then
    implementations(offsetAt(PCharArray(@t[1]), length(t), posIn(jGet(rg, 'start')), utf16), nil);
  { change signature, at a heading's parameter or name: the edits when chosen }
  rg := jGet(params, 'range');
  if resolveEdits and jIsKind(rg, jkObject) and jIsKind(jGet(rg, 'start'), jkObject) and (length(t) > 0) then
  begin
    atOff := offsetAt(PCharArray(@t[1]), length(t), posIn(jGet(rg, 'start')), utf16);
    signatureChanges(uri, atOff, sigs);
    for k := 0 to sigs.count - 1 do
    begin
      act := jObj;
      jSet(act, 'title', jStr(PSigChange(listGet(sigs, k))^.title));
      jSet(act, 'kind', jStr('refactor.rewrite'));
      edit := jObj;
      jSet(edit, 'uri', jStr(uri));
      jSet(edit, 'offset', jInt(atOff));
      jSet(act, 'data', edit);
      jAdd(res, act);
    end;
  end;
  { extract procedure, from the statements selected: the edits when chosen }
  rg := jGet(params, 'range');
  if resolveEdits and jIsKind(rg, jkObject) and jIsKind(jGet(rg, 'start'), jkObject) and
     jIsKind(jGet(rg, 'end'), jkObject) and (length(t) > 0) then
  begin
    lb := offsetAt(PCharArray(@t[1]), length(t), posIn(jGet(rg, 'start')), utf16);
    le := offsetAt(PCharArray(@t[1]), length(t), posIn(jGet(rg, 'end')), utf16);
    if (lb < le) and (extractProcedure(t, lb, le, msg) <> nil) then
      offerRefactor('Extract procedure', 'refactor.extract', 'procedure', lb, le);
    if (lb < le) and (extractVariable(t, lb, le, msg) <> nil) then
      offerRefactor('Extract variable', 'refactor.extract', 'variable', lb, le);
    if lb = le then
    begin
      ex := inlineAt(uri, lb, msg);
      if ex <> nil then
        offerRefactor('Inline variable ''' + ex^.name + '''', 'refactor.inline', 'inline', lb, lb);
      if withAt(uri, lb, msg) <> nil then
        offerRefactor('Remove with', 'refactor.rewrite', 'with', lb, lb);
      if encapsulationEdits(uri, lb, encEdits, encTexts) = '' then
        offerRefactor('Encapsulate field', 'refactor.rewrite', 'encapsulate', lb, lb);
      { a unit's routine: public, private, or to a unit its file uses }
      if targetAt(uri, t, lb, rt) and (indexSymbol(rt.idx, rt.sym)^.kind = skRoutine) then
      begin
        rname := indexSymbol(rt.idx, rt.sym)^.name;
        if routineEdits(uri, lb, 'public', '', encEdits, encTexts, asName) = '' then
          offerRefactor('Make ''' + rname + ''' public', 'refactor.rewrite', 'public', lb, lb);
        if routineEdits(uri, lb, 'private', '', encEdits, encTexts, asName) = '' then
          offerRefactor('Make ''' + rname + ''' private', 'refactor.rewrite', 'private', lb, lb);
        usedList := usedUnits(indexText(rt.idx, indexSymbol(rt.idx, rt.sym)^.file_));
        ui := 2;
        while ui <= length(usedList) do
        begin
          uj := ui;
          while (uj <= length(usedList)) and (usedList[uj] <> '|') do
            uj := uj + 1;
          uname := copy(usedList, ui, uj - ui);
          ui := uj + 1;
          if uname = '' then
            continue;
          asName := '';
          if routineEdits(uri, lb, 'move', uname, encEdits, encTexts, asName) = '' then
          begin
            a3 := jObj;
            jSet(a3, 'title', jStr('Move ''' + rname + ''' to unit ''' + asName + ''''));
            jSet(a3, 'kind', jStr('refactor.rewrite'));
            d3 := jObj;
            jSet(d3, 'uri', jStr(uri));
            jSet(d3, 'op', jStr('move'));
            jSet(d3, 'unit', jStr(asName));
            jSet(d3, 'offset', jInt(lb));
            jSet(d3, 'end', jInt(lb));
            jSet(a3, 'data', d3);
            jAdd(res, a3);
          end;
        end;
      end;
    end;
  end;
  { what the client asked for (context.only): a kind or its subkinds }
  only := jGet(ctx, 'only');
  if jIsKind(only, jkArray) then
  begin
    kept := jArr;
    for i := 0 to jCount(res) - 1 do
    begin
      act := PJVal(listGet(res^.items, i));
      kind := jAsString(jGet(act, 'kind'), '');
      keep := false;
      for k := 0 to jCount(only) - 1 do
      begin
        name := jAsString(PJVal(listGet(only^.items, k)), '');
        if (kind = name) or (copy(kind, 1, length(name) + 1) = name + '.') then
          keep := true;
      end;
      if keep then
        jAdd(kept, act);
    end;
    codeActions := kept;
  end;
end;

function initializeResult(params: PJVal): PJVal;
var
  caps, general, encs, io, res, c, sync, save, info, pat, opts, flt, flts: PJVal;
  i: longint;
  chosen: string;
begin
  { UTF-8 positions if the client offers them; else UTF-16, the default }
  chosen := 'utf-16';
  utf16 := true;
  general := jGet(jGet(params, 'capabilities'), 'general');
  encs := jGet(general, 'positionEncodings');
  if jIsKind(encs, jkArray) then
    for i := 0 to jCount(encs) - 1 do
      if jAsString(PJVal(listGet(encs^.items, i)), '') = 'utf-8' then
      begin
        chosen := 'utf-8';
        utf16 := false;
      end;
  { code actions whose edit the client asks for when one is chosen }
  encs := jGet(jGet(jGet(jGet(jGet(params, 'capabilities'), 'textDocument'), 'codeAction'),
                    'resolveSupport'), 'properties');
  if jIsKind(encs, jkArray) then
    for i := 0 to jCount(encs) - 1 do
      if jAsString(PJVal(listGet(encs^.items, i)), '') = 'edit' then
        resolveEdits := true;
  { renaming a unit renames its file, if the client can (a RenameFile operation) }
  encs := jGet(jGet(jGet(params, 'capabilities'), 'workspace'), 'workspaceEdit');
  if jAsBool(jGet(encs, 'documentChanges'), false) and jIsKind(jGet(encs, 'resourceOperations'), jkArray) then
    for i := 0 to jCount(jGet(encs, 'resourceOperations')) - 1 do
      if jAsString(PJVal(listGet(jGet(encs, 'resourceOperations')^.items, i)), '') = 'rename' then
        renameFiles := true;
  encs := jGet(params, 'workspaceFolders');
  if jIsKind(encs, jkArray) then
    for i := 0 to jCount(encs) - 1 do
      if jIsKind(jGet(PJVal(listGet(encs^.items, i)), 'uri'), jkString) and
         uriToPath(jAsString(jGet(PJVal(listGet(encs^.items, i)), 'uri'), ''), chosen) then
        listAdd(workspaceFolders, intern(keyOf(chosen)));
  if (workspaceFolders.count = 0) and jIsKind(jGet(params, 'rootUri'), jkString) and
     uriToPath(jAsString(jGet(params, 'rootUri'), ''), chosen) then
    listAdd(workspaceFolders, intern(keyOf(chosen)));
  chosen := 'utf-16';
  if not utf16 then
    chosen := 'utf-8';
  io := jGet(params, 'initializationOptions');
  if jIsKind(jGet(io, 'defaultMode'), jkString) then
    options.defaultMode := jAsString(jGet(io, 'defaultMode'), options.defaultMode);
  caps := jObj;
  jSet(caps, 'positionEncoding', jStr(chosen));
  jSet(caps, 'definitionProvider', jBool(true));
  jSet(caps, 'hoverProvider', jBool(true));
  jSet(caps, 'documentSymbolProvider', jBool(true));
  jSet(caps, 'referencesProvider', jBool(true));
  jSet(caps, 'documentHighlightProvider', jBool(true));
  c := jObj;
  jSet(c, 'prepareProvider', jBool(true));
  jSet(caps, 'renameProvider', c);
  jSet(caps, 'workspaceSymbolProvider', jBool(true));
  { a unit's file renamed: workspace/willRenameFiles }
  pat := jObj;
  jSet(pat, 'glob', jStr('**/*.{pas,pp}'));
  opts := jObj;
  jSet(opts, 'ignoreCase', jBool(true));
  jSet(pat, 'options', opts);
  flt := jObj;
  jSet(flt, 'scheme', jStr('file'));
  jSet(flt, 'pattern', pat);
  flts := jArr;
  jAdd(flts, flt);
  opts := jObj;
  jSet(opts, 'filters', flts);
  flt := jObj;
  jSet(flt, 'willRename', opts);
  opts := jObj;
  jSet(opts, 'fileOperations', flt);
  jSet(caps, 'workspace', opts);
  jSet(caps, 'foldingRangeProvider', jBool(true));
  jSet(caps, 'inlayHintProvider', jBool(true));
  c := jObj;
  jSet(c, 'codeActionKinds', jArr);
  jAdd(jGet(c, 'codeActionKinds'), jStr('quickfix'));
  jAdd(jGet(c, 'codeActionKinds'), jStr('refactor.extract'));
  jAdd(jGet(c, 'codeActionKinds'), jStr('refactor.inline'));
  jAdd(jGet(c, 'codeActionKinds'), jStr('refactor.rewrite'));
  jAdd(jGet(c, 'codeActionKinds'), jStr('source.organizeImports'));
  jSet(c, 'resolveProvider', jBool(true));
  jSet(caps, 'codeActionProvider', c);
  c := jObj;
  jSet(c, 'legend', semanticTokensLegend);
  jSet(c, 'full', jBool(true));
  jSet(caps, 'semanticTokensProvider', c);
  c := jObj;
  jSet(c, 'triggerCharacters', jArr);
  jAdd(jGet(c, 'triggerCharacters'), jStr('.'));
  jSet(c, 'resolveProvider', jBool(false));
  jSet(caps, 'completionProvider', c);
  c := jObj;
  jSet(c, 'triggerCharacters', jArr);
  jAdd(jGet(c, 'triggerCharacters'), jStr('('));
  jAdd(jGet(c, 'triggerCharacters'), jStr(','));
  jSet(c, 'retriggerCharacters', jArr);
  jAdd(jGet(c, 'retriggerCharacters'), jStr(','));
  jSet(caps, 'signatureHelpProvider', c);
  sync := jObj;
  jSet(sync, 'openClose', jBool(true));
  jSet(sync, 'change', jInt(1)); { the whole text }
  save := jObj;
  jSet(save, 'includeText', jBool(false));
  jSet(sync, 'save', save);
  jSet(caps, 'textDocumentSync', sync);
  info := jObj;
  jSet(info, 'name', jStr('p3-lsp'));
  jSet(info, 'version', jStr('0.1'));
  c := jObj;
  jSet(c, 'capabilities', caps);
  jSet(c, 'serverInfo', info);
  res := c;
  initializeResult := res;
end;

procedure didOpen(p: PJVal);
var
  td: PJVal;
  path: string;
  doc: PDoc;
begin
  td := jGet(p, 'textDocument');
  if not jIsKind(jGet(td, 'uri'), jkString) or not jIsKind(jGet(td, 'text'), jkString) then
    exit;
  if not uriToPath(jAsString(jGet(td, 'uri'), ''), path) then
    exit;
  path := keyOf(path);
  doc := findDoc(path);
  if doc = nil then
  begin
    doc := PDoc(arenaAlloc(sizeof(TDoc)));
    doc^.path := path;
    listAdd(docs, doc);
  end;
  doc^.text := jAsString(jGet(td, 'text'), '');
  doc^.version := jAsInt(jGet(td, 'version'), 0);
  dirty := true;
end;

procedure didChange(p: PJVal);
var
  td, changes, last: PJVal;
  path: string;
  doc: PDoc;
begin
  td := jGet(p, 'textDocument');
  changes := jGet(p, 'contentChanges');
  if not jIsKind(changes, jkArray) or (jCount(changes) = 0) then
    exit;
  if not jIsKind(jGet(td, 'uri'), jkString) then
    exit;
  if not uriToPath(jAsString(jGet(td, 'uri'), ''), path) then
    exit;
  doc := findDoc(keyOf(path));
  if doc = nil then
    exit;
  { full-text sync: the last change holds the whole text }
  last := PJVal(listGet(changes^.items, jCount(changes) - 1));
  if jIsKind(jGet(last, 'text'), jkString) then
    doc^.text := jAsString(jGet(last, 'text'), '');
  doc^.version := jAsInt(jGet(td, 'version'), doc^.version + 1);
  dirty := true;
end;

procedure didClose(p: PJVal);
var
  td, old: PJVal;
  path, key: string;
  i, id: longint;
  last: PStrBox;
  box: PIndexBox;
begin
  td := jGet(p, 'textDocument');
  if not jIsKind(jGet(td, 'uri'), jkString) then
    exit;
  if not uriToPath(jAsString(jGet(td, 'uri'), ''), path) then
    exit;
  key := keyOf(path);
  removeDoc(key);
  box := PIndexBox(mapGet(indexes, intern(key)^.id));
  if box <> nil then
    box^.idx := nil;
  { (the clearing below is always sent) }
  last := PStrBox(mapGet(lastPublished, intern(key)^.id));
  if last <> nil then
    last^.s := '';
  { what the closed file's analysis published goes away with it }
  id := intern(key)^.id;
  old := PJVal(mapGet(publishedBy, id));
  if old <> nil then
  begin
    for i := 0 to jCount(old) - 1 do
    begin
      last := PStrBox(mapGet(lastPublished, intern(PJVal(listGet(old^.items, i))^.s)^.id));
      if last <> nil then
        last^.s := '';
      publishNone(PJVal(listGet(old^.items, i))^.s);
    end;
    mapPut(publishedBy, id, nil);
  end;
  dirty := true; { the others may have used its text }
end;

{ Handles a message; false at "exit". }
function handle(msg: PJVal; var exitCode: longint): boolean;
var
  method: string;
  id, params, empty, settings, p3s: PJVal;
begin
  handle := true;
  if not jIsKind(msg, jkObject) then
    exit;
  if not jIsKind(jGet(msg, 'method'), jkString) then
    exit; { a response to us: none are sent }
  method := jAsString(jGet(msg, 'method'), '');
  id := jGet(msg, 'id');
  empty := jObj;
  params := jGet(msg, 'params');
  if not jIsKind(params, jkObject) then
    params := empty;
  if method = 'exit' then
  begin
    if shutdownRequested then
      exitCode := 0
    else
      exitCode := 1;
    handle := false;
    exit;
  end;
  if method = 'initialize' then
  begin
    if id = nil then
      exit;
    initialized := true;
    reply(id, initializeResult(params));
    exit;
  end;
  if not initialized then
  begin
    if id <> nil then
      replyError(id, -32002, 'the server is not initialized');
    exit;
  end;
  if method = 'shutdown' then
  begin
    shutdownRequested := true;
    if id <> nil then
      reply(id, jNull);
    exit;
  end;
  if shutdownRequested then
  begin
    if id <> nil then
      replyError(id, -32600, 'the server is shutting down');
    exit;
  end;
  if (method = 'textDocument/definition') or (method = 'textDocument/hover') or
     (method = 'textDocument/documentSymbol') then
  begin
    if id = nil then
      exit;
    if dirty then { the answer is about the text as it is now }
      analyseAll;
    if method = 'textDocument/definition' then
      reply(id, definition(params))
    else if method = 'textDocument/hover' then
      reply(id, hover(params))
    else
      reply(id, documentSymbols(params));
    exit;
  end;
  if (method = 'textDocument/references') or (method = 'textDocument/documentHighlight') or
     (method = 'textDocument/prepareRename') or (method = 'textDocument/rename') or
     (method = 'workspace/symbol') or (method = 'workspace/willRenameFiles') then
  begin
    if id = nil then
      exit;
    if dirty then { the answer is about the text as it is now }
      analyseAll;
    analyseProjects;
    requestError := '';
    if method = 'textDocument/references' then
      settings := references(params)
    else if method = 'textDocument/documentHighlight' then
      settings := documentHighlight(params)
    else if method = 'textDocument/prepareRename' then
      settings := prepareRename(params)
    else if method = 'textDocument/rename' then
      settings := rename(params)
    else if method = 'workspace/willRenameFiles' then
      settings := willRenameFiles(params)
    else
      settings := workspaceSymbols(params);
    if requestError <> '' then
      replyError(id, -32803, requestError)
    else
      reply(id, settings);
    exit;
  end;
  if method = 'codeAction/resolve' then
  begin
    if id = nil then
      exit;
    if dirty then
      analyseAll;
    analyseProjects;
    requestError := '';
    settings := resolveCodeAction(params);
    if requestError <> '' then
      replyError(id, -32803, requestError)
    else
      reply(id, settings);
    exit;
  end;
  if (method = 'textDocument/foldingRange') or (method = 'textDocument/codeAction') then
  begin
    if id <> nil then
      if method = 'textDocument/codeAction' then
        reply(id, codeActions(params))
      else
        reply(id, foldingRanges(params));
    exit;
  end;
  if (method = 'textDocument/semanticTokens/full') or (method = 'textDocument/inlayHint') then
  begin
    if id = nil then
      exit;
    if dirty then
      analyseAll;
    if method = 'textDocument/inlayHint' then
      reply(id, inlayHints(params))
    else
      reply(id, semanticTokens(params));
    exit;
  end;
  if (method = 'textDocument/completion') or (method = 'textDocument/signatureHelp') then
  begin
    if id = nil then
      exit;
    if method = 'textDocument/completion' then
      reply(id, completion(params))
    else
      reply(id, signatureHelp(params));
    exit;
  end;
  if method = 'textDocument/didOpen' then
    didOpen(params)
  else if method = 'textDocument/didChange' then
    didChange(params)
  else if method = 'textDocument/didClose' then
    didClose(params)
  else if method = 'textDocument/didSave' then
    dirty := true
  else if method = 'workspace/didChangeConfiguration' then
  begin
    settings := jGet(params, 'settings');
    p3s := jGet(settings, 'p3');
    if jIsKind(jGet(p3s, 'defaultMode'), jkString) then
    begin
      options.defaultMode := jAsString(jGet(p3s, 'defaultMode'), options.defaultMode);
      dirty := true;
    end;
  end
  else if id <> nil then
    replyError(id, -32601, 'method not found: ' + method);
  { (other notifications, "initialized" and "$/..." among them, are ignored) }
end;

function lspRun(const opts: TLspOptions): longint;
var
  running, closed, broken: boolean;
  exitCode: longint;
  body, err: string;
  msg: PJVal;
  wait: longint;
begin
  options := opts;
  inbuf := '';
  initialized := false;
  shutdownRequested := false;
  utf16 := true;
  listInit(docs);
  listInit(workspaceFolders);
  projectsStale := true;
  dirty := false;
  mapInit(lastPublished);
  mapInit(rootInputs);
  mapInit(publishedBy);
  mapInit(indexes);
  listInit(indexRoots);
  exitCode := 1;
  running := true;
  closed := false;
  while running do
  begin
    if takeMessage(body, broken) then
    begin
      if body = '' then
        continue;
      if jParse(PCharArray(@body[1]), length(body), msg, err) then
        running := handle(msg, exitCode);
      continue;
    end;
    if broken then
    begin
      { no usable header: the stream cannot be followed }
      closed := true;
      inbuf := '';
    end;
    if closed then
    begin
      if dirty and initialized and not shutdownRequested then
        analyseAll;
      break;
    end;
    { quiet for the debounce time: analyse }
    if dirty and initialized then
      wait := options.debounceMs
    else
      wait := -1;
    if sysStdinWait(wait) then
    begin
      if not fillInput then
        closed := true;
    end
    else if dirty and initialized and not shutdownRequested then
      analyseAll;
  end;
  lspRun := exitCode;
end;

function lspDumpIndex(const opts: TLspOptions; const file_: string;
                      const includeDirs: TPtrList): longint;
var
  diags: PJVal;
  idx: PSymbolIndex;
  root: string;
  i: longint;
  d: PJVal;
begin
  options := opts;
  listInit(docs);
  utf16 := false;
  root := absolutePath(file_);
  diags := analyse(root, includeDirs, false, idx);
  if idx = nil then
  begin
    for i := 0 to jCount(diags) - 1 do
    begin
      d := PJVal(listGet(diags^.items, i));
      sysWrite(sysErr, jAsString(jGet(d, 'path'), '') + ':' +
               intToStr(jAsInt(jGet(jGet(d, 'begin'), 'line'), 0) + 1) + ':' +
               intToStr(jAsInt(jGet(jGet(d, 'begin'), 'character'), 0) + 1) + ': ' +
               jAsString(jGet(d, 'message'), '') + #10);
    end;
    sysWrite(sysErr, 'p3-lsp: no index (the file does not parse)' + #10);
    exit(1);
  end;
  sysWrite(sysOut, dumpIndex(idx));
  sysFlush;
  lspDumpIndex := 0;
end;

function lspTruncationCheck(const opts: TLspOptions; const file_: string; step: longint;
                            const includeDirs: TPtrList): longint;
var
  data: PCharArray;
  len: int64;
  text, root: string;
  n, runs, indexed, crashes: longint;
  doc: PDoc;
  diags: PJVal;
  idx: PSymbolIndex;
begin
  options := opts;
  utf16 := false;
  if not sysReadFile(file_, data, len) then
  begin
    sysWrite(sysErr, 'p3-lsp: cannot read ''' + file_ + '''' + #10);
    exit(2);
  end;
  setlength(text, len);
  for n := 1 to len do
    text[n] := data^[n - 1];
  if step < 1 then
    step := 1;
  root := absolutePath(file_);
  runs := 0;
  indexed := 0;
  crashes := 0;
  n := 0;
  while n <= length(text) do
  begin
    listInit(docs);
    doc := PDoc(arenaAlloc(sizeof(TDoc)));
    doc^.path := root;
    doc^.text := copy(text, 1, n);
    listAdd(docs, doc);
    diags := analyse(root, includeDirs, true, idx);
    runs := runs + 1;
    if idx <> nil then
      indexed := indexed + 1;
    if diags = nil then
    begin
      crashes := crashes + 1;
      if crashes <= 5 then
        sysWrite(sysErr, file_ + ': crash at byte ' + intToStr(n) + #10);
    end;
    n := n + step;
  end;
  sysWrite(sysOut, file_ + ': ' + intToStr(runs) + ' prefixes, ' + intToStr(indexed) +
                   ' with an index, ' + intToStr(crashes) + ' crashes' + #10);
  sysFlush;
  if crashes > 0 then
    lspTruncationCheck := 1
  else
    lspTruncationCheck := 0;
end;

end.
