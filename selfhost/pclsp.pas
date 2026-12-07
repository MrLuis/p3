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

uses pcsys, pcutil, pcjson, pcpos, pcproject, pcindex;

type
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
  docs: TPtrList;      { of PDoc, in the order opened }
  dirty: boolean;
  indexes: TIntMap;       { by the id of the root's name: PIndexBox, its last good index }
  indexRoots: TPtrList;   { of PName: the roots, in the order they were first indexed }
  lastPublished: TIntMap; { by the id of the path's name: PStrBox, the message }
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

function analyse(const root: string; const includeDirs: TPtrList; useOverlay: boolean;
                 var index: PSymbolIndex): PJVal;
var
  req, ov, reply_: PJVal;
  i: longint;
  d: PDoc;
  v: PJVal;
begin
  analyse := nil;
  index := nil;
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
    analyse := v;
  if jIsKind(jGet(reply_, 'index'), jkObject) then
    index := indexFromJson(jGet(reply_, 'index'));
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
  and names with commas between? }
function inUsesClause(const t: string; pos_: longint): boolean;
var
  i, e: longint;
begin
  i := pos_;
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
  path, ext, t, text, what, placeholder: string;
  off, wordBegin, wordEnd, lineBegin, open_, i, after: longint;
  lineEnd: boolean;
  ans, items, o, res, it: PJVal;
  k: TSymKind;
  detail: string;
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
  if inUsesClause(t, wordBegin) then
  begin
    what := 'uses';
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
    end;
  res := jObj;
  jSet(res, 'isIncomplete', jBool(false));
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

function initializeResult(params: PJVal): PJVal;
var
  caps, general, encs, io, res, c, sync, save, info: PJVal;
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
  io := jGet(params, 'initializationOptions');
  if jIsKind(jGet(io, 'defaultMode'), jkString) then
    options.defaultMode := jAsString(jGet(io, 'defaultMode'), options.defaultMode);
  caps := jObj;
  jSet(caps, 'positionEncoding', jStr(chosen));
  jSet(caps, 'definitionProvider', jBool(true));
  jSet(caps, 'hoverProvider', jBool(true));
  jSet(caps, 'documentSymbolProvider', jBool(true));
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
  dirty := false;
  mapInit(lastPublished);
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
