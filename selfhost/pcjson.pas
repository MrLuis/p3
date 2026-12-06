{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcjson;
{$H+} { strings of any length (DIALECT.md section 2) }
{ JSON values for the language server (selfhost/pclsp.pas): a reader and a
  writer. The writer's text is that of llvm::json (what p3-lsp writes): an
  object's keys in order, with ", " between members and ": " after a key; so
  the transcripts of tests/lsp read the same from both servers. Objects here
  keep their keys sorted, as llvm::json::Object does when it is printed. }

interface

uses pcsys, pcutil;

type
  TJKind = (jkNull, jkBool, jkInt, jkFloat, jkString, jkArray, jkObject);

  PJVal = ^TJVal;
  TJVal = record
    kind: TJKind;
    b: boolean;
    i: int64;
    f: double;
    s: string;
    items: TPtrList; { an array's elements, an object's values (PJVal) }
    keys: TPtrList;  { an object's keys (PName), sorted, parallel to items }
  end;

function jNull: PJVal;
function jBool(v: boolean): PJVal;
function jInt(v: int64): PJVal;
function jFloat(v: double): PJVal;
function jStr(const v: string): PJVal;
function jArr: PJVal;
function jObj: PJVal;

{ appends v to an array }
procedure jAdd(a, v: PJVal);
{ sets key of an object to v (replacing it), keeping the keys sorted }
procedure jSet(o: PJVal; const key: string; v: PJVal);
{ the member of an object, or nil if it has none (or o is not an object) }
function jGet(o: PJVal; const key: string): PJVal;
function jCount(v: PJVal): longint;

{ the value if it is of that kind, else the default }
function jAsString(v: PJVal; const def: string): string;
function jAsInt(v: PJVal; def: int64): int64;
function jAsBool(v: PJVal; def: boolean): boolean;
function jIsKind(v: PJVal; k: TJKind): boolean;

{ Reads one JSON value from the n characters at p (nothing may follow it
  but white space); false and err (the reason) if it is not. }
function jParse(p: PCharArray; n: int64; var v: PJVal; var err: string): boolean;

{ The text of v. }
function jWrite(v: PJVal): string;

implementation

function newVal(k: TJKind): PJVal;
var
  v: PJVal;
begin
  v := PJVal(arenaAlloc(sizeof(TJVal)));
  v^.kind := k;
  v^.b := false;
  v^.i := 0;
  v^.f := 0;
  v^.s := '';
  listInit(v^.items);
  listInit(v^.keys);
  newVal := v;
end;

function jNull: PJVal;
begin
  jNull := newVal(jkNull);
end;

function jBool(v: boolean): PJVal;
var
  r: PJVal;
begin
  r := newVal(jkBool);
  r^.b := v;
  jBool := r;
end;

function jInt(v: int64): PJVal;
var
  r: PJVal;
begin
  r := newVal(jkInt);
  r^.i := v;
  jInt := r;
end;

function jFloat(v: double): PJVal;
var
  r: PJVal;
begin
  r := newVal(jkFloat);
  r^.f := v;
  jFloat := r;
end;

function jStr(const v: string): PJVal;
var
  r: PJVal;
begin
  r := newVal(jkString);
  r^.s := v;
  jStr := r;
end;

function jArr: PJVal;
begin
  jArr := newVal(jkArray);
end;

function jObj: PJVal;
begin
  jObj := newVal(jkObject);
end;

procedure jAdd(a, v: PJVal);
begin
  listAdd(a^.items, v);
end;

{ the position of key among o's keys: where it is, or would go }
function keyPos(o: PJVal; const key: string; var found: boolean): longint;
var
  lo, hi, mid: longint;
  k: string;
begin
  lo := 0;
  hi := o^.keys.count;
  found := false;
  while lo < hi do
  begin
    mid := (lo + hi) div 2;
    k := nameStr(PName(listGet(o^.keys, mid)));
    if k = key then
    begin
      found := true;
      keyPos := mid;
      exit;
    end;
    if k < key then
      lo := mid + 1
    else
      hi := mid;
  end;
  keyPos := lo;
end;

procedure jSet(o: PJVal; const key: string; v: PJVal);
var
  at, i: longint;
  found: boolean;
begin
  at := keyPos(o, key, found);
  if found then
  begin
    listSet(o^.items, at, v);
    exit;
  end;
  listAdd(o^.keys, intern(key));
  listAdd(o^.items, v);
  i := o^.keys.count - 1;
  while i > at do
  begin
    listSet(o^.keys, i, listGet(o^.keys, i - 1));
    listSet(o^.items, i, listGet(o^.items, i - 1));
    i := i - 1;
  end;
  listSet(o^.keys, at, intern(key));
  listSet(o^.items, at, v);
end;

function jGet(o: PJVal; const key: string): PJVal;
var
  at: longint;
  found: boolean;
begin
  jGet := nil;
  if (o = nil) or (o^.kind <> jkObject) then
    exit;
  at := keyPos(o, key, found);
  if found then
    jGet := PJVal(listGet(o^.items, at));
end;

function jCount(v: PJVal): longint;
begin
  if v = nil then
    jCount := 0
  else
    jCount := v^.items.count;
end;

function jIsKind(v: PJVal; k: TJKind): boolean;
begin
  jIsKind := (v <> nil) and (v^.kind = k);
end;

function jAsString(v: PJVal; const def: string): string;
begin
  if jIsKind(v, jkString) then
    jAsString := v^.s
  else
    jAsString := def;
end;

function jAsInt(v: PJVal; def: int64): int64;
begin
  if jIsKind(v, jkInt) then
    jAsInt := v^.i
  else if jIsKind(v, jkFloat) and (v^.f >= -9.0e15) and (v^.f <= 9.0e15) then
    jAsInt := trunc(v^.f)
  else
    jAsInt := def;
end;

function jAsBool(v: PJVal; def: boolean): boolean;
begin
  if jIsKind(v, jkBool) then
    jAsBool := v^.b
  else
    jAsBool := def;
end;

{ --- The reader --- }

type
  TJReader = record
    p: PCharArray;
    n, at: int64;
    err: string;
    depth: longint;
  end;

procedure rdFail(var r: TJReader; const msg: string);
begin
  if r.err = '' then
    r.err := msg + ' at byte ' + intToStr(r.at);
end;

procedure rdSpace(var r: TJReader);
begin
  while (r.at < r.n) and ((r.p^[r.at] = ' ') or (r.p^[r.at] = #9) or
        (r.p^[r.at] = #10) or (r.p^[r.at] = #13)) do
    r.at := r.at + 1;
end;

function hexVal(c: char): longint;
begin
  if (c >= '0') and (c <= '9') then
    hexVal := ord(c) - ord('0')
  else if (c >= 'a') and (c <= 'f') then
    hexVal := ord(c) - ord('a') + 10
  else if (c >= 'A') and (c <= 'F') then
    hexVal := ord(c) - ord('A') + 10
  else
    hexVal := -1;
end;

{ four hex digits at r.at: the value, or -1 }
function rdHex4(var r: TJReader): longint;
var
  i, d, v: longint;
begin
  v := 0;
  if r.at + 4 > r.n then
    exit(-1);
  for i := 0 to 3 do
  begin
    d := hexVal(r.p^[r.at + i]);
    if d < 0 then
      exit(-1);
    v := v * 16 + d;
  end;
  r.at := r.at + 4;
  rdHex4 := v;
end;

function utf8Of(cp: longint): string;
begin
  if cp < $80 then
    utf8Of := chr(cp)
  else if cp < $800 then
    utf8Of := chr($C0 or (cp shr 6)) + chr($80 or (cp and $3F))
  else if cp < $10000 then
    utf8Of := chr($E0 or (cp shr 12)) + chr($80 or ((cp shr 6) and $3F)) +
              chr($80 or (cp and $3F))
  else
    utf8Of := chr($F0 or (cp shr 18)) + chr($80 or ((cp shr 12) and $3F)) +
              chr($80 or ((cp shr 6) and $3F)) + chr($80 or (cp and $3F));
end;

{ a string; r.at is after the opening quote }
function rdString(var r: TJReader; var s: string): boolean;
var
  c: char;
  cp, lo: longint;
begin
  rdString := false;
  s := '';
  while r.at < r.n do
  begin
    c := r.p^[r.at];
    r.at := r.at + 1;
    if c = '"' then
    begin
      rdString := true;
      exit;
    end;
    if ord(c) < 32 then
    begin
      rdFail(r, 'control character in a string');
      exit;
    end;
    if c <> '\' then
    begin
      s := s + c;
      continue;
    end;
    if r.at >= r.n then
      break;
    c := r.p^[r.at];
    r.at := r.at + 1;
    case c of
      '"': s := s + '"';
      '\': s := s + '\';
      '/': s := s + '/';
      'b': s := s + #8;
      'f': s := s + #12;
      'n': s := s + #10;
      'r': s := s + #13;
      't': s := s + #9;
      'u':
        begin
          cp := rdHex4(r);
          if cp < 0 then
          begin
            rdFail(r, 'bad \u escape');
            exit;
          end;
          if (cp >= $D800) and (cp < $DC00) then
          begin
            { a surrogate pair }
            if (r.at + 1 < r.n) and (r.p^[r.at] = '\') and (r.p^[r.at + 1] = 'u') then
            begin
              r.at := r.at + 2;
              lo := rdHex4(r);
              if (lo >= $DC00) and (lo < $E000) then
                cp := $10000 + ((cp - $D800) shl 10) + (lo - $DC00)
              else
              begin
                rdFail(r, 'bad surrogate pair');
                exit;
              end;
            end
            else
            begin
              rdFail(r, 'lone surrogate');
              exit;
            end;
          end
          else if (cp >= $DC00) and (cp < $E000) then
          begin
            rdFail(r, 'lone surrogate');
            exit;
          end;
          s := s + utf8Of(cp);
        end;
    else
      begin
        rdFail(r, 'bad escape in a string');
        exit;
      end;
    end;
  end;
  rdFail(r, 'unterminated string');
end;

function rdValue(var r: TJReader): PJVal; forward;

function rdLiteral(var r: TJReader; const word: string): boolean;
var
  i: longint;
begin
  rdLiteral := false;
  if r.at + length(word) > r.n then
    exit;
  for i := 1 to length(word) do
    if r.p^[r.at + i - 1] <> word[i] then
      exit;
  r.at := r.at + length(word);
  rdLiteral := true;
end;

function rdNumber(var r: TJReader): PJVal;
var
  start: int64;
  isFloat, neg: boolean;
  v: int64;
  digits: longint;
  text: string;
  ok: boolean;
  d: double;
  c: char;
begin
  rdNumber := nil;
  start := r.at;
  isFloat := false;
  neg := false;
  if (r.at < r.n) and (r.p^[r.at] = '-') then
  begin
    neg := true;
    r.at := r.at + 1;
  end;
  digits := 0;
  v := 0;
  while (r.at < r.n) and (r.p^[r.at] >= '0') and (r.p^[r.at] <= '9') do
  begin
    if isFloat or (v > 922337203685477580) or
       ((v = 922337203685477580) and (ord(r.p^[r.at]) - ord('0') > 7)) then
      isFloat := true { (too big for an int64) }
    else
      v := v * 10 + (ord(r.p^[r.at]) - ord('0'));
    digits := digits + 1;
    r.at := r.at + 1;
  end;
  if digits = 0 then
  begin
    rdFail(r, 'bad number');
    exit;
  end;
  if (r.at < r.n) and (r.p^[r.at] = '.') then
  begin
    isFloat := true;
    r.at := r.at + 1;
    while (r.at < r.n) and (r.p^[r.at] >= '0') and (r.p^[r.at] <= '9') do
      r.at := r.at + 1;
  end;
  if (r.at < r.n) and ((r.p^[r.at] = 'e') or (r.p^[r.at] = 'E')) then
  begin
    isFloat := true;
    r.at := r.at + 1;
    if (r.at < r.n) and ((r.p^[r.at] = '+') or (r.p^[r.at] = '-')) then
      r.at := r.at + 1;
    while (r.at < r.n) and (r.p^[r.at] >= '0') and (r.p^[r.at] <= '9') do
      r.at := r.at + 1;
  end;
  if not isFloat then
  begin
    if neg then
      v := -v;
    rdNumber := jInt(v);
    exit;
  end;
  text := '';
  while start < r.at do
  begin
    c := r.p^[start];
    text := text + c;
    start := start + 1;
  end;
  d := sysStrToReal(text, ok);
  if not ok then
  begin
    rdFail(r, 'bad number');
    exit;
  end;
  rdNumber := jFloat(d);
end;

function rdArray(var r: TJReader): PJVal;
var
  a, v: PJVal;
begin
  rdArray := nil;
  a := jArr;
  rdSpace(r);
  if (r.at < r.n) and (r.p^[r.at] = ']') then
  begin
    r.at := r.at + 1;
    exit(a);
  end;
  while true do
  begin
    v := rdValue(r);
    if v = nil then
      exit;
    jAdd(a, v);
    rdSpace(r);
    if r.at >= r.n then
    begin
      rdFail(r, 'unterminated array');
      exit;
    end;
    if r.p^[r.at] = ',' then
    begin
      r.at := r.at + 1;
      continue;
    end;
    if r.p^[r.at] = ']' then
    begin
      r.at := r.at + 1;
      exit(a);
    end;
    rdFail(r, 'expected , or ] in an array');
    exit;
  end;
end;

function rdObject(var r: TJReader): PJVal;
var
  o, v: PJVal;
  key: string;
begin
  rdObject := nil;
  o := jObj;
  rdSpace(r);
  if (r.at < r.n) and (r.p^[r.at] = '}') then
  begin
    r.at := r.at + 1;
    exit(o);
  end;
  while true do
  begin
    rdSpace(r);
    if (r.at >= r.n) or (r.p^[r.at] <> '"') then
    begin
      rdFail(r, 'expected a key in an object');
      exit;
    end;
    r.at := r.at + 1;
    if not rdString(r, key) then
      exit;
    rdSpace(r);
    if (r.at >= r.n) or (r.p^[r.at] <> ':') then
    begin
      rdFail(r, 'expected : after a key');
      exit;
    end;
    r.at := r.at + 1;
    v := rdValue(r);
    if v = nil then
      exit;
    jSet(o, key, v);
    rdSpace(r);
    if r.at >= r.n then
    begin
      rdFail(r, 'unterminated object');
      exit;
    end;
    if r.p^[r.at] = ',' then
    begin
      r.at := r.at + 1;
      continue;
    end;
    if r.p^[r.at] = '}' then
    begin
      r.at := r.at + 1;
      exit(o);
    end;
    rdFail(r, 'expected , or } in an object');
    exit;
  end;
end;

function rdValue(var r: TJReader): PJVal;
var
  s: string;
  c: char;
  v: PJVal;
begin
  rdValue := nil;
  rdSpace(r);
  if r.at >= r.n then
  begin
    rdFail(r, 'unexpected end of the text');
    exit;
  end;
  if r.depth >= 256 then
  begin
    rdFail(r, 'nested too deep');
    exit;
  end;
  c := r.p^[r.at];
  if c = '{' then
  begin
    r.at := r.at + 1;
    r.depth := r.depth + 1;
    v := rdObject(r);
    r.depth := r.depth - 1;
    exit(v);
  end;
  if c = '[' then
  begin
    r.at := r.at + 1;
    r.depth := r.depth + 1;
    v := rdArray(r);
    r.depth := r.depth - 1;
    exit(v);
  end;
  if c = '"' then
  begin
    r.at := r.at + 1;
    if rdString(r, s) then
      rdValue := jStr(s);
    exit;
  end;
  if (c = '-') or ((c >= '0') and (c <= '9')) then
  begin
    rdValue := rdNumber(r);
    exit;
  end;
  if rdLiteral(r, 'true') then
    exit(jBool(true));
  if rdLiteral(r, 'false') then
    exit(jBool(false));
  if rdLiteral(r, 'null') then
    exit(jNull);
  rdFail(r, 'unexpected character');
end;

function jParse(p: PCharArray; n: int64; var v: PJVal; var err: string): boolean;
var
  r: TJReader;
begin
  r.p := p;
  r.n := n;
  r.at := 0;
  r.err := '';
  r.depth := 0;
  v := rdValue(r);
  if v <> nil then
  begin
    rdSpace(r);
    if r.at < r.n then
    begin
      rdFail(r, 'text after the value');
      v := nil;
    end;
  end;
  err := r.err;
  jParse := v <> nil;
end;

{ --- The writer --- }

procedure wrString(var b: TBuf; const s: string);
const
  hex = '0123456789abcdef';
var
  i: longint;
  c: char;
begin
  bufAddChar(b, '"');
  for i := 1 to length(s) do
  begin
    c := s[i];
    if c = '"' then
      bufAdd(b, '\"')
    else if c = '\' then
      bufAdd(b, '\\')
    else if c = #8 then
      bufAdd(b, '\b')
    else if c = #12 then
      bufAdd(b, '\f')
    else if c = #10 then
      bufAdd(b, '\n')
    else if c = #13 then
      bufAdd(b, '\r')
    else if c = #9 then
      bufAdd(b, '\t')
    else if ord(c) < 32 then
    begin
      bufAdd(b, '\u00');
      bufAddChar(b, hex[ord(c) div 16 + 1]);
      bufAddChar(b, hex[ord(c) mod 16 + 1]);
    end
    else
      bufAddChar(b, c);
  end;
  bufAddChar(b, '"');
end;

procedure wrValue(var b: TBuf; v: PJVal);
var
  i: longint;
begin
  if v = nil then
  begin
    bufAdd(b, 'null');
    exit;
  end;
  case v^.kind of
    jkNull: bufAdd(b, 'null');
    jkBool:
      if v^.b then
        bufAdd(b, 'true')
      else
        bufAdd(b, 'false');
    jkInt: bufAddInt(b, v^.i);
    jkFloat: bufAdd(b, formatG(v^.f, 17));
    jkString: wrString(b, v^.s);
    jkArray:
      begin
        bufAddChar(b, '[');
        for i := 0 to v^.items.count - 1 do
        begin
          if i > 0 then
            bufAdd(b, ', ');
          wrValue(b, PJVal(listGet(v^.items, i)));
        end;
        bufAddChar(b, ']');
      end;
    jkObject:
      begin
        bufAddChar(b, '{');
        for i := 0 to v^.items.count - 1 do
        begin
          if i > 0 then
            bufAdd(b, ', ');
          wrString(b, nameStr(PName(listGet(v^.keys, i))));
          bufAdd(b, ': ');
          wrValue(b, PJVal(listGet(v^.items, i)));
        end;
        bufAddChar(b, '}');
      end;
  end;
end;

function jWrite(v: PJVal): string;
var
  b: TBuf;
  i: int64;
  s: string;
begin
  bufInit(b);
  wrValue(b, v);
  s := '';
  for i := 0 to b.len - 1 do
    s := s + b.data^[i];
  jWrite := s;
end;

end.
