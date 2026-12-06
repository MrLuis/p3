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
  end;
  box^.idx := idx;
end;

{ runs the compiler on root over the open documents: the diagnostics (an
  array), or nil if the analysis failed }
function analyse(const root: string; const includeDirs: TPtrList; useOverlay: boolean;
                 var index: PSymbolIndex): PJVal;
var
  req, ov, reply_: PJVal;
  args: TPtrList;
  i: longint;
  d: PDoc;
  cap: TBuf;
  code: longint;
  text, err: string;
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

{ --- Requests --- }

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
begin
  td := jGet(p, 'textDocument');
  if not jIsKind(jGet(td, 'uri'), jkString) then
    exit;
  if not uriToPath(jAsString(jGet(td, 'uri'), ''), path) then
    exit;
  key := keyOf(path);
  removeDoc(key);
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

end.
