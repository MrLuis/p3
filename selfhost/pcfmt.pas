{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit pcfmt;
{$H+} { strings of any length (DIALECT.md section 2) }
{ p3 fmt [--check] [--stdout] [--indent=N] <file|directory|->...: the source
  formatter. A port of src/driver/Format.cpp, with the same output: the
  text is scanned into tokens (words, numbers, strings, symbols, comments)
  with the white space before each; the tokens are laid out, keeping the
  line breaks, with a stack of the open constructs giving each line's
  indentation; and the result is checked to have the tokens of the input. }

interface

uses pcsys, pcutil;

{ The formatted text of the len characters at p, with indent spaces per
  level, in outBuf (initialized by the caller). False (err set) if the
  result would not have the tokens of the input. }
function formatSource(p: PCharArray; len: int64; indent: longint;
                      var outBuf: TBuf; var err: string): boolean;

{ Runs p3 fmt with the arguments from the first-th on (the ones after the
  word "fmt"), and exits: 0, or 1 after an error (or with --check, if a file
  would change). }
procedure runFormat(first: longint);

implementation

type
  TFKind = (fkWord, fkNumber, fkString, fkSym, fkBlock, fkLine);
  PFTok = ^TFTok;
  TFTok = record
    kind: TFKind;
    gb, b, e: longint;  { the white space before it is src[gb, b), its text src[b, e) }
    newlines: longint;  { line breaks in the white space }
    w: string;          { a word: in lower case; a symbol: its text }
    binary: boolean;    { + or - with two operands }
    postfix: boolean;   { ^ that follows an operand }
    generic: boolean;   { the < and > (or >>) of type arguments }
    nest: boolean;      { (and generic) of a list with constraints }
  end;

  TFCtx = (cxBlock, cxTry, cxCase, cxRepeat, cxRecord, cxClass, cxDecl, cxAsm,
           cxRoutine, cxVariant, cxFlat);
  { cxFlat: an unsafe, checked, unchecked or scope block (its statements are
    not indented, as in p3's own sources). cxRoutine: a procedure or function
    whose body is not over (the routines declared in it are indented under
    it). }

const
  maxDepth = 8192;
  keywordList =
    '|and|array|begin|case|const|div|do|downto|else|end|file|for|function|goto|if|in|' +
    'label|mod|not|of|or|packed|procedure|program|record|repeat|set|then|to|type|' +
    'until|var|while|with|unit|interface|implementation|uses|initialization|' +
    'finalization|shl|shr|xor|inline|asm|object|constructor|destructor|class|' +
    'inherited|is|as|property|try|except|finally|raise|operator|';
  spaceBeforeOpenList =
    '|if|while|until|case|and|or|not|xor|in|then|do|else|of|to|downto|is|as|div|' +
    'mod|shl|shr|with|for|raise|';
  twoCharSyms = '|:=|<>|<=|>=|..|+=|-=|*=|/=|**|><|<<|>>|@@|=>|';

var
  src: PCharArray;      { the text being formatted, line ends #10 }
  srcLen: int64;
  toks: TPtrList;       { of PFTok }
  fout: TBuf;
  indentWidth: longint;

  stKind: array[0..maxDepth] of TFCtx;
  stSaved: array[0..maxDepth] of longint;
  stTop: 0..maxDepth;   { the number of entries }
  ifDepth: array[0..maxDepth] of longint; { the open if statements: the depth of the stack }
  ifCont: array[0..maxDepth] of longint;  { and Cont where each began }
  ifTop: 0..maxDepth;
  tooDeep: boolean;     { a stack is full }
  cont: longint;        { single-statement bodies open (if, else, do) }
  paren: longint;
  inHeader: boolean;    { in the directives after a routine's header }
  inInterface: boolean; { in the interface part of a unit }
  elseCase: boolean;    { the last else is a case's }
  prevSig: longint;     { the last token that is not a comment }
  lineOld, lineNew: longint;     { the indentation of the current line, as written and as made }
  stmtOld, stmtNew: longint;     { the same for the last line that is not a continuation }
  anchorOld, anchorNew: longint; { the same for the line that opened the outermost open paren }

function inList(const w, list: string): boolean;
begin
  inList := (w <> '') and (pos('|' + w + '|', list) > 0);
end;

function isKeyword(const w: string): boolean;
begin
  isKeyword := inList(w, keywordList);
end;

function isWordChar(c: char): boolean;
begin
  isWordChar := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
                ((c >= '0') and (c <= '9')) or (c = '_') or (ord(c) >= 128);
end;

function isDigit(c: char): boolean;
begin
  isDigit := (c >= '0') and (c <= '9');
end;

function isAlnum(c: char): boolean;
begin
  isAlnum := ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or isDigit(c);
end;

function isHexDigit(c: char): boolean;
begin
  isHexDigit := isDigit(c) or ((c >= 'a') and (c <= 'f')) or ((c >= 'A') and (c <= 'F'));
end;

function isBlank(c: char): boolean;
begin
  isBlank := (c = ' ') or (c = #9) or (c = #10) or (c = #13) or (c = #12) or (c = #11);
end;

{ The scanner }

{ The character at i of the n characters at p (#0 beyond them). }
function charAt(p: PCharArray; n: int64; i: int64): char;
begin
  if (i >= 0) and (i < n) then
    charAt := p^[i]
  else
    charAt := #0;
end;

function templateEnd(p: PCharArray; n: int64; i: int64; raw: boolean): int64; forward;

{ The index after the closing brace of an interpolation whose text starts at i. }
function interpolationEnd(p: PCharArray; n: int64; i: int64): int64;
var
  depth: longint;
  c: char;
begin
  depth := 1;
  while i < n do
  begin
    c := p^[i];
    if c = '{' then
    begin
      depth := depth + 1;
      i := i + 1;
    end
    else if c = '}' then
    begin
      i := i + 1;
      depth := depth - 1;
      if depth = 0 then
      begin
        interpolationEnd := i;
        exit;
      end;
    end
    else if c = '''' then
    begin
      i := i + 1;
      while (i < n) and (p^[i] <> #10) do
      begin
        c := p^[i];
        i := i + 1;
        if c = '''' then
        begin
          if charAt(p, n, i) = '''' then
            i := i + 1
          else
            break;
        end;
      end;
    end
    else if c = '`' then
      i := templateEnd(p, n, i + 1, false)
    else
      i := i + 1;
  end;
  interpolationEnd := i;
end;

{ The index after the closing backtick of a template string (with
  interpolations) whose text starts at i. }
function templateEnd(p: PCharArray; n: int64; i: int64; raw: boolean): int64;
var
  c: char;
begin
  while i < n do
  begin
    c := p^[i];
    if c = '`' then
    begin
      if charAt(p, n, i + 1) = '`' then
      begin
        i := i + 2;
        continue;
      end;
      templateEnd := i + 1;
      exit;
    end;
    if (not raw) and (c = '$') and (charAt(p, n, i + 1) = '{') then
    begin
      i := interpolationEnd(p, n, i + 2);
      continue;
    end;
    i := i + 1;
  end;
  templateEnd := i;
end;

function isTwoCharSym(c, c1: char): boolean;
begin
  isTwoCharSym := (c <> '|') and (c1 <> '|') and (pos(c + c1, twoCharSyms) > 0);
end;

function tokenString(p: PCharArray; b, e: int64): string;
var
  i: int64;
  s: string;
begin
  s := '';
  for i := b to e - 1 do
    s := s + p^[i];
  tokenString := s;
end;

{ Is token i of list the symbol s? }
function listSym(const list: TPtrList; i: longint; const s: string): boolean;
var
  t: PFTok;
begin
  t := PFTok(listGet(list, i));
  listSym := (t^.kind = fkSym) and (t^.w = s);
end;

{ Is token i of list a word? }
function listWord(const list: TPtrList; i: longint): boolean;
begin
  listWord := PFTok(listGet(list, i))^.kind = fkWord;
end;

{ Is the < at i the one of a generic's type parameters: `generic TList<`,
  `function TFoo.Map<`? With args, or of `specialize TList<`. }
function typeListOpens(const list: TPtrList; i: longint; args: boolean): boolean;
var
  j: longint; { the first word of the name }
  w: string;
begin
  typeListOpens := false;
  j := i - 1;
  if (j < 1) or not listWord(list, j) then
    exit;
  while (j >= 2) and listSym(list, j - 1, '.') and listWord(list, j - 2) do
    j := j - 2;
  if (j < 1) or not listWord(list, j - 1) then
    exit;
  w := PFTok(listGet(list, j - 1))^.w;
  typeListOpens := (w = 'generic') or (w = 'function') or (w = 'procedure') or
                   (args and (w = 'specialize'));
end;

{ Does the > of a `>=` after the tokens of list end type parameters or
  arguments (generic TList<T>=class)? It is then two symbols. }
function typeListEnds(const list: TPtrList): boolean;
var
  i, depth: longint;
  x: PFTok;
begin
  typeListEnds := false;
  depth := 1;
  for i := list.count - 1 downto 0 do
  begin
    x := PFTok(listGet(list, i));
    if (x^.kind = fkWord) or (x^.kind = fkBlock) or (x^.kind = fkLine) then
      continue;
    if x^.kind <> fkSym then
      exit;
    if x^.w = '>' then
      depth := depth + 1
    else if x^.w = '>>' then
      depth := depth + 2
    else if x^.w = '<' then
    begin
      depth := depth - 1;
      if depth = 0 then
        exit(typeListOpens(list, i, true));
    end
    else if (x^.w <> ',') and (x^.w <> ';') and (x^.w <> ':') and (x^.w <> '.') then
      exit;
  end;
end;

{ Scans the n characters at p into list (of PFTok). }
procedure scan(p: PCharArray; n: int64; var list: TPtrList);
var
  i, g, b, j, e2: int64;
  nl: longint;
  kind: TFKind;
  c, c1: char;
  t: PFTok;
  closed: boolean;
begin
  i := 0;
  while true do
  begin
    g := i;
    nl := 0;
    while (i < n) and isBlank(p^[i]) do
    begin
      if p^[i] = #10 then
        nl := nl + 1;
      i := i + 1;
    end;
    if i >= n then
      exit;
    b := i;
    kind := fkSym;
    c := p^[i];
    c1 := charAt(p, n, i + 1);
    if c = '{' then
    begin
      while (i < n) and (p^[i] <> '}') do
        i := i + 1;
      if i < n then
        i := i + 1;
      kind := fkBlock;
    end
    else if (c = '(') and (c1 = '*') then
    begin
      i := i + 2;
      closed := false;
      while i < n do
      begin
        if (p^[i] = '*') and (charAt(p, n, i + 1) = ')') then
        begin
          i := i + 2;
          closed := true;
          break;
        end;
        i := i + 1;
      end;
      if not closed then
        i := n;
      kind := fkBlock;
    end
    else if (c = '/') and (c1 = '/') then
    begin
      while (i < n) and (p^[i] <> #10) do
        i := i + 1;
      kind := fkLine;
    end
    else if c = '''' then
    begin
      i := i + 1;
      while (i < n) and (p^[i] <> #10) do
      begin
        c := p^[i];
        i := i + 1;
        if c = '''' then
        begin
          if charAt(p, n, i) = '''' then
            i := i + 1
          else
            break;
        end;
      end;
      kind := fkString;
    end
    else if c = '`' then
    begin
      i := templateEnd(p, n, i + 1, false);
      kind := fkString;
    end
    else if ((c = 'r') or (c = 'R')) and (c1 = '`') then
    begin
      i := templateEnd(p, n, i + 2, true);
      kind := fkString;
    end
    else if c = '#' then
    begin
      i := i + 1;
      if charAt(p, n, i) = '$' then
        i := i + 1;
      while (i < n) and isAlnum(p^[i]) do
        i := i + 1;
      kind := fkString;
    end
    else if isDigit(c) then
    begin
      while (i < n) and (isDigit(p^[i]) or (p^[i] = '_')) do
        i := i + 1;
      if (charAt(p, n, i) = '.') and isDigit(charAt(p, n, i + 1)) then
      begin
        i := i + 1;
        while (i < n) and (isDigit(p^[i]) or (p^[i] = '_')) do
          i := i + 1;
      end;
      if (charAt(p, n, i) = 'e') or (charAt(p, n, i) = 'E') then
      begin
        j := i + 1;
        if (charAt(p, n, j) = '+') or (charAt(p, n, j) = '-') then
          j := j + 1;
        if isDigit(charAt(p, n, j)) then
        begin
          while (j < n) and isDigit(p^[j]) do
            j := j + 1;
          i := j;
        end;
      end;
      kind := fkNumber;
    end
    else if ((c = '$') and isHexDigit(c1)) or ((c = '%') and ((c1 = '0') or (c1 = '1'))) or
            ((c = '&') and (c1 >= '0') and (c1 <= '7')) then
    begin
      i := i + 1;
      while (i < n) and (isAlnum(p^[i]) or (p^[i] = '_')) do
        i := i + 1;
      kind := fkNumber;
    end
    else if isWordChar(c) or ((c = '&') and isWordChar(c1)) then
    begin
      i := i + 1;
      while (i < n) and isWordChar(p^[i]) do
        i := i + 1;
      kind := fkWord;
    end
    else
    begin
      i := i + 1;
      if isTwoCharSym(c, c1) and
         not ((c = '>') and (c1 = '=') and typeListEnds(list)) then
        i := b + 2;
    end;
    e2 := i;
    if kind = fkLine then
      while (e2 > b) and ((p^[e2 - 1] = ' ') or (p^[e2 - 1] = #9) or (p^[e2 - 1] = #13)) do
        e2 := e2 - 1;
    t := PFTok(arenaAlloc(sizeof(TFTok)));
    t^.kind := kind;
    t^.gb := g;
    t^.b := b;
    t^.e := e2;
    t^.newlines := nl;
    t^.w := '';
    if kind = fkWord then
      t^.w := lowerStr(tokenString(p, b, e2))
    else if kind = fkSym then
      t^.w := tokenString(p, b, e2);
    listAdd(list, t);
  end;
end;

{ Tokens }

function tk(i: longint): PFTok;
  modifies nothing;
begin
  tk := PFTok(listGet(toks, i));
end;

function isCommentTok(t: PFTok): boolean;
  modifies nothing;
begin
  isCommentTok := (t^.kind = fkBlock) or (t^.kind = fkLine);
end;

function symIs(i: longint; const s: string): boolean;
  modifies nothing;
begin
  symIs := (i >= 0) and (i < toks.count) and (tk(i)^.kind = fkSym) and (tk(i)^.w = s);
end;

function wordIs(i: longint; const s: string): boolean;
  modifies nothing;
  ensures result implies ((i >= 0) and (i < toks.count));
begin
  wordIs := (i >= 0) and (i < toks.count) and (tk(i)^.kind = fkWord) and (tk(i)^.w = s);
end;

function wordIn(i: longint; const list: string): boolean;
  modifies nothing;
  ensures result implies ((i >= 0) and (i < toks.count));
begin
  wordIn := (i >= 0) and (i < toks.count) and (tk(i)^.kind = fkWord) and
            inList(tk(i)^.w, list);
end;

function prevSym(const s: string): boolean;
  modifies nothing;
begin
  prevSym := (prevSig >= 0) and symIs(prevSig, s);
end;

function prevWord(const s: string): boolean;
  modifies nothing;
begin
  prevWord := (prevSig >= 0) and wordIs(prevSig, s);
end;

{ Where a declaration section or routine may start. }
function atDeclStart: boolean;
  modifies nothing;
begin
  atDeclStart := (prevSig < 0) or prevSym(';') or prevWord('interface') or
                 prevWord('implementation');
end;

function topIs(k: TFCtx): boolean;
begin
  topIs := (stTop > 0) and (stKind[stTop - 1] = k);
end;

{ Is the top of the stack something other than a var/const/type section or a routine? }
function blockish: boolean;
begin
  blockish := (stTop > 0) and (stKind[stTop - 1] <> cxDecl) and
              (stKind[stTop - 1] <> cxRoutine);
end;

procedure push(k: TFCtx);
begin
  if stTop >= maxDepth then
  begin
    tooDeep := true;
    exit;
  end;
  stKind[stTop] := k;
  stSaved[stTop] := cont;
  stTop := stTop + 1;
  cont := 0;
end;

procedure pop;
begin
  if stTop = 0 then
    exit;
  stTop := stTop - 1;
  cont := stSaved[stTop];
  while (ifTop > 0) and (ifDepth[ifTop - 1] > stTop) do
  begin
    decreases ifTop;
    ifTop := ifTop - 1;
  end;
end;

{ The next token that is not a comment after i (the number of tokens if none). }
function nextCode(i: longint): longint;
  requires (i >= -1) and (i < 2147483647);
  modifies nothing;
  ensures (i < toks.count) implies ((result > i) and (result <= toks.count));
var
  k: longint;
begin
  k := i + 1;
  while k < toks.count do
  begin
    invariant k > i;
    decreases toks.count - k;
    if not isCommentTok(tk(k)) then
    begin
      nextCode := k;
      exit;
    end;
    k := k + 1;
  end;
  nextCode := toks.count;
end;

function routineWord(i: longint): boolean;
  modifies nothing;
begin
  routineWord := wordIn(i, '|procedure|function|constructor|destructor|operator|');
end;

{ Does the word at i start a routine (with a body, perhaps)? }
function routineStart(i: longint): boolean;
begin
  routineStart := false;
  if (not atDeclStart) or inInterface or (paren <> 0) then
    exit;
  if not ((stTop = 0) or topIs(cxRoutine)) then
    exit;
  routineStart := routineWord(i) or
                  ((wordIs(i, 'class') or wordIs(i, 'generic')) and routineWord(nextCode(i)));
end;

function operandEnds(i: longint): boolean;
var
  t: PFTok;
begin
  t := tk(i);
  case t^.kind of
    fkNumber, fkString: operandEnds := true;
    fkWord: operandEnds := (not isKeyword(t^.w)) or (t^.w = 'inherited');
    fkSym: operandEnds := (t^.w = ')') or (t^.w = ']') or ((t^.w = '^') and t^.postfix);
  else
    operandEnds := false;
  end;
end;

{ Marks the binary + and -, the postfix ^, and the type arguments' < and >. }
procedure prepare;
var
  i, j, k, p, depth: longint;
  t, x: PFTok;
  prev, stop: boolean;
  params, constraints: boolean;
begin
  p := -1;
  for i := 0 to toks.count - 1 do
  begin
    t := tk(i);
    if isCommentTok(t) then
      continue;
    prev := (p >= 0) and operandEnds(p);
    if t^.kind = fkSym then
    begin
      if (t^.w = '+') or (t^.w = '-') then
        t^.binary := prev
      else if t^.w = '^' then
        t^.postfix := prev;
    end;
    p := i;
  end;
  { TList<Integer>: a < right after a name, closed by a > with only names,
    dots and commas between (anything else: a comparison). In the type
    parameters of a generic also constraints (T: class; U: record). }
  for i := 1 to toks.count - 1 do
  begin
    if not symIs(i, '<') then
      continue;
    if (tk(i - 1)^.kind <> fkWord) or isKeyword(tk(i - 1)^.w) then
      continue;
    params := typeListOpens(toks, i, false);
    constraints := false;
    if not params and (tk(i)^.b <> tk(i)^.gb) then
      continue;
    depth := 0;
    stop := false;
    j := i;
    while (j < toks.count) and not stop do
    begin
      x := tk(j);
      if (x^.kind = fkSym) and (x^.w = '<') then
        depth := depth + 1
      else if (x^.kind = fkSym) and ((x^.w = '>') or (x^.w = '>>')) then
      begin
        if x^.w = '>' then
          depth := depth - 1
        else
          depth := depth - 2;
        if depth <= 0 then
        begin
          if depth = 0 then
          begin
            tk(i)^.generic := true;
            tk(j)^.generic := true;
            for k := i to j - 1 do
              if symIs(k, '<') or symIs(k, '>') or symIs(k, '>>') then
                tk(k)^.generic := true;
            tk(i)^.nest := constraints;
            tk(j)^.nest := constraints;
          end;
          stop := true;
        end;
      end
      else if params and (isCommentTok(x) or symIs(j, ':') or symIs(j, ';') or
                          wordIn(j, '|class|record|constructor|')) then
        constraints := true
      else if x^.kind = fkWord then
      begin
        if isKeyword(x^.w) then
          stop := true;
      end
      else if not ((x^.kind = fkSym) and ((x^.w = ',') or (x^.w = '.') or
                   (x^.w = '(') or (x^.w = ')'))) then
        stop := true;
      j := j + 1;
    end;
  end;
end;

function isOperator(const s: string): boolean;
begin
  isOperator := inList(s, '|:=|+=|-=|*=|/=|=|<>|<=|>=|*|/|**|><|<|>|<<|>>|=>|');
end;

{ Is token i a number? }
function numberAt(i: longint): boolean;
begin
  numberAt := (i >= 0) and (i < toks.count) and (tk(i)^.kind = fkNumber);
end;

function gapWidth(t: PFTok): longint;
begin
  gapWidth := t^.b - t^.gb;
end;

{ The spaces between token i-1 and i when they are on the same line. }
function gap(i: longint): longint;
var
  a, b: PFTok;
  orig, keep: longint;

  function aIs(const s: string): boolean;
  begin
    aIs := (a^.kind = fkSym) and (a^.w = s);
  end;

  function bIs(const s: string): boolean;
  begin
    bIs := (b^.kind = fkSym) and (b^.w = s);
  end;

begin
  a := tk(i - 1);
  b := tk(i);
  orig := gapWidth(b);
  if orig > 0 then
    keep := 1
  else
    keep := 0;
  if isCommentTok(b) then
  begin
    if isCommentTok(a) or ((b^.e - b^.b > 2) and (src^[b^.b + 1] = '$')) then
      gap := keep // directives such as IFDEF and ENDIF stay where they are
    else if orig > 1 then
      gap := orig
    else
      gap := 1;
    exit;
  end;
  if isCommentTok(a) then
  begin
    gap := keep;
    exit;
  end;
  if (aIs('<') and a^.generic) or (bIs('<') and b^.generic) or
     ((bIs('>') or bIs('>>')) and b^.generic) then
  begin
    gap := 0;
    exit;
  end;
  if (aIs('>') or aIs('>>')) and a^.generic then
  begin
    if bIs('=') then
      gap := 1
    else
      gap := keep;
    exit;
  end;
  if bIs(')') or bIs(']') or aIs('(') or aIs('[') or bIs(',') or bIs(';') then
  begin
    gap := 0;
    exit;
  end;
  if aIs(',') or aIs(';') then
  begin
    gap := 1;
    exit;
  end;
  if aIs('.') or bIs('.') or aIs('..') or bIs('..') or aIs('@') then
  begin
    gap := 0;
    exit;
  end;
  if bIs('^') and b^.postfix then
  begin
    gap := 0;
    exit;
  end;
  if aIs('^') then
  begin
    if a^.postfix then
      gap := keep
    else
      gap := 0;
    exit;
  end;
  if (a^.kind = fkWord) and (a^.w = 'operator') and (b^.kind = fkSym) then
  begin
    gap := keep; { class operator :=(...) }
    exit;
  end;
  if bIs('(') and (a^.kind = fkSym) and (i >= 2) and (tk(i - 2)^.kind = fkWord) and
     (tk(i - 2)^.w = 'operator') then
  begin
    gap := keep;
    exit;
  end;
  if ((a^.kind = fkSym) and isOperator(a^.w)) or ((b^.kind = fkSym) and isOperator(b^.w)) then
  begin
    gap := 1;
    exit;
  end;
  if (a^.kind = fkSym) and ((a^.w = '+') or (a^.w = '-')) then
  begin
    if a^.binary then
      gap := 1
    else
      gap := 0;
    exit;
  end;
  if (b^.kind = fkSym) and ((b^.w = '+') or (b^.w = '-')) then
  begin
    if b^.binary then
      gap := 1
    else
      gap := keep;
    exit;
  end;
  { x:5:2 (a format) keeps its spacing; any other colon is "a: b" }
  if bIs(':') then
  begin
    if (paren > 0) and (numberAt(i - 1) or numberAt(i + 1)) then
      gap := keep
    else
      gap := 0;
    exit;
  end;
  if aIs(':') then
  begin
    if (paren > 0) and (numberAt(i) or ((i >= 2) and numberAt(i - 2))) then
      gap := keep
    else
      gap := 1;
    exit;
  end;
  if bIs('(') or bIs('[') then
  begin
    if a^.kind = fkWord then
    begin
      if inList(a^.w, spaceBeforeOpenList) then
        gap := 1
      else if isKeyword(a^.w) or (a^.w = 'requires') or (a^.w = 'ensures') or
              (a^.w = 'modifies') or (a^.w = 'invariant') or
              (a^.w = 'decreases') or (a^.w = 'implies') then
        gap := keep { (requires (x > 0); after a heading is not a call) }
      else
        gap := 0;
      exit;
    end;
    if aIs(')') or aIs(']') or (aIs('^') and a^.postfix) then
    begin
      gap := 0;
      exit;
    end;
  end;
  gap := keep;
end;

{ Output }

procedure addSpaces(n: longint);
begin
  while n > 0 do
  begin
    bufAddChar(fout, ' ');
    n := n - 1;
  end;
end;

{ The text src[b, e) of a block comment moved to another column (its lines
  after the first shift by delta), trailing white space dropped. }
procedure emitComment(b, e: longint; delta: longint);
var
  ls, le, ce, cut: longint;
  firstLine, more: boolean;
begin
  firstLine := true;
  ls := b;
  while true do
  begin
    le := ls;
    while (le < e) and (src^[le] <> #10) do
      le := le + 1;
    more := le < e;
    ce := le;
    while (ce > ls) and ((src^[ce - 1] = ' ') or (src^[ce - 1] = #9) or
                         (src^[ce - 1] = #13)) do
      ce := ce - 1;
    if firstLine then
      bufAddChars(fout, src, ls, ce - ls)
    else if ce > ls then
    begin
      if delta > 0 then
      begin
        addSpaces(delta);
        bufAddChars(fout, src, ls, ce - ls);
      end
      else
      begin
        cut := 0;
        while (cut < -delta) and (ls + cut < ce) and
              ((src^[ls + cut] = ' ') or (src^[ls + cut] = #9)) do
          cut := cut + 1;
        bufAddChars(fout, src, ls + cut, ce - ls - cut);
      end;
    end;
    firstLine := false;
    if not more then
      exit;
    bufAddChar(fout, #10);
    ls := le + 1;
  end;
end;

{ The index of the last line break in src[b, e), or -1. }
function lastBreak(b, e: longint): longint;
var
  i: longint;
begin
  lastBreak := -1;
  for i := e - 1 downto b do
    if src^[i] = #10 then
    begin
      lastBreak := i;
      exit;
    end;
end;

{ A gap copied as written, without trailing white space on its lines. }
procedure rawGap(b, e: longint);
var
  nlast, i: longint;
begin
  nlast := lastBreak(b, e);
  if nlast < 0 then
  begin
    bufAddChars(fout, src, b, e - b);
    exit;
  end;
  for i := b to e - 1 do
    if src^[i] = #10 then
      bufAddChar(fout, #10);
  bufAddChars(fout, src, nlast + 1, e - nlast - 1);
end;

{ Does the word at i end the var/const/type section on top? }
{ Is the word at i the static of a static assert(...)? }
function staticAssert(i: longint): boolean;
begin
  staticAssert := wordIs(i, 'static') and (nextCode(i) < toks.count) and
                  wordIs(nextCode(i), 'assert');
end;

function endsDecl(i: longint): boolean;
begin
  endsDecl := wordIn(i, '|begin|implementation|initialization|finalization|asm|') or
              (atDeclStart and
               wordIn(i, '|procedure|function|constructor|destructor|operator|var|' +
                      'const|type|label|uses|threadvar|resourcestring|exports|class|')) or
              (wordIs(i, 'generic') and atDeclStart and routineWord(nextCode(i))) or
              (atDeclStart and staticAssert(i));
end;

{ unsafe ... end, checked ... end, unchecked ... end, scope ... end: blocks of
  statements (not the same words used as names). }
function statementBlock(i: longint): boolean;
var
  n: longint;
  start: boolean;
begin
  statementBlock := false;
  if not wordIn(i, '|unsafe|checked|unchecked|scope|') then
    exit;
  start := (prevSig < 0) or prevSym(';') or prevSym(':') or
           ((prevSig >= 0) and wordIn(prevSig,
            '|begin|then|else|do|try|repeat|finally|except|'));
  n := nextCode(i);
  if (not start) or (n >= toks.count) or (tk(n)^.kind <> fkWord) then
    exit;
  statementBlock := (not isKeyword(tk(n)^.w)) or
                    wordIn(n, '|begin|if|while|repeat|for|case|with|try|raise|var|' +
                           'const|goto|inherited|end|');
end;

{ Does the class at i open a type's body? }
function classBody(i: longint): boolean;
  requires (i >= 0) and (i < toks.count) and (toks.count < 2147483647);
var
  n, d: longint;
begin
  classBody := false;
  if not (prevSym('=') or prevWord('packed')) then
    exit;
  n := nextCode(i);
  if wordIs(n, 'of') then
    exit;
  if symIs(n, ';') then
    exit;
  if symIs(n, '(') then
  begin
    d := 0;
    while n < toks.count do
    begin
      invariant (n >= 0) and (n <= toks.count) and (d >= -n) and (d <= n);
      decreases toks.count - n;
      if symIs(n, '(') then
        d := d + 1
      else if symIs(n, ')') then
      begin
        d := d - 1;
        if d = 0 then
          break;
      end;
      n := n + 1;
    end;
    n := nextCode(n);
    if symIs(n, ';') then
      exit;
  end;
  classBody := true;
end;

{ The layout }

procedure layout;
var
  i, nc, level, routines, oldCol, aligned, p, e, col, k, lead, nlast: longint;
  t: PFTok;
  wd: string;
  isComment, isFirst, structural, closedRoutine, headerLike, header, headerDirective: boolean;
  adjust: longint;
  bump, continued, op, isDirective: boolean;
begin
  prepare;
  for i := 0 to toks.count - 1 do
  begin
    if tooDeep then
      break;
    t := tk(i);
    isComment := isCommentTok(t);
    isFirst := (i = 0) or (t^.newlines > 0);
    wd := t^.w;
    if t^.kind <> fkWord then
      wd := '';

    { inside an asm block the text is left as written (@end is a label) }
    if topIs(cxAsm) and ((wd <> 'end') or ((i > 0) and (t^.gb = t^.b) and
                           (prevSig = i - 1) and prevSym('@'))) then
    begin
      if i > 0 then
        rawGap(t^.gb, t^.b);
      emitComment(t^.b, t^.e, 0);
      if not isComment then
        prevSig := i;
      continue;
    end;

    structural := (not isComment) and (paren = 0);
    adjust := 0;
    closedRoutine := false;
    headerLike := false;
    header := false;
    { a directive line of a routine's header (cdecl; external 'lib';) }
    headerDirective := false;
    if structural and isFirst then
    begin
      { (static; is a directive, static assert is not) }
      headerDirective := inHeader and prevSym(';') and not staticAssert(i) and
        inList(wd, '|external|cdecl|stdcall|register|pascal|safecall|overload|inline|' +
               'forward|varargs|virtual|override|abstract|reintroduce|static|export|' +
               'assembler|dynamic|message|final|nostackframe|ms_abi_default|' +
               'sysv_abi_default|compiletime|noreturn|' +
               'requires|ensures|modifies|decreases|');
      if not headerDirective then
        inHeader := false;
    end;
    if structural then
    begin
      if wd = 'end' then
      begin
        while topIs(cxDecl) or topIs(cxVariant) do
          pop;
        if stTop > 0 then
        begin
          k := ord(stKind[stTop - 1]);
          pop;
          if ((k = ord(cxBlock)) or (k = ord(cxAsm))) and topIs(cxRoutine) then
          begin
            pop;
            closedRoutine := true;
          end;
        end;
      end
      else if (wd = 'implementation') or (wd = 'initialization') or
              (wd = 'finalization') then
      begin
        stTop := 0;
        ifTop := 0;
        cont := 0;
        inInterface := false;
      end
      else if ((wd = 'forward') or (wd = 'external')) and topIs(cxRoutine) and
              prevSym(';') then
        pop
      else if wd = 'until' then
      begin
        if topIs(cxRepeat) then
          pop;
      end
      else if atDeclStart and staticAssert(i) then
      begin
        { back to the level of the declarations, or of the record }
        while topIs(cxDecl) or topIs(cxVariant) do
          pop;
      end
      else if topIs(cxDecl) and endsDecl(i) then
        pop;
      if wd = 'else' then
      begin
        elseCase := topIs(cxCase) and prevSym(';');
        if elseCase then
          adjust := -1
        else if (ifTop > 0) and (ifDepth[ifTop - 1] = stTop) then
        begin
          cont := ifCont[ifTop - 1];
          ifTop := ifTop - 1;
        end
        else if cont > 0 then
          cont := cont - 1;
      end;
      if (wd = 'finally') or (wd = 'except') then
      begin
        if topIs(cxTry) then
          adjust := -1;
      end;
      if (topIs(cxClass) or topIs(cxRecord)) and
         inList(wd, '|strict|private|protected|public|published|automated|') then
        adjust := -1;
    end;

    if structural and not header then
      header := routineStart(i);

    if isComment and topIs(cxDecl) and (paren = 0) then
    begin
      nc := nextCode(i);
      if (nc < toks.count) and endsDecl(nc) then
      begin
        adjust := -1;
        headerLike := routineWord(nc) or wordIs(nc, 'generic') or wordIs(nc, 'class');
      end;
    end;

    if isFirst then
    begin
      if i > 0 then
      begin
        bufAddChar(fout, #10);
        if t^.newlines >= 2 then
          bufAddChar(fout, #10);
      end;
      isDirective := (t^.kind = fkBlock) and (t^.e - t^.b > 2) and
                     ((src^[t^.b + 1] = '$') or
                      ((src^[t^.b + 1] = '*') and (src^[t^.b + 2] = '$')));
      nlast := lastBreak(t^.gb, t^.b);
      if isDirective then
      begin
        { a directive line keeps its indentation }
        if nlast >= 0 then
        begin
          bufAddChars(fout, src, nlast + 1, t^.b - nlast - 1);
          col := t^.b - nlast - 1;
        end
        else
          col := 0;
      end
      else
      begin
        { the body of an if, else or do on the next line }
        bump := (prevSig >= 0) and
                (prevWord('then') or prevWord('else') or prevWord('do') or
                 ((paren = 0) and (topIs(cxCase) or topIs(cxVariant)) and prevSym(':')));
        if bump then
        begin
          if isComment then
            nc := nextCode(i)
          else
            nc := i;
          if (wordIs(nc, 'begin') and (prevWord('then') or prevWord('else') or
                                        prevWord('do'))) or
             (prevWord('else') and (elseCase or wordIs(nc, 'if'))) then
            bump := false; { (else if: a chain) }
        end;
        level := adjust;
        routines := 0;
        for k := 0 to stTop - 1 do
        begin
          level := level + stSaved[k];
          if stKind[k] = cxRoutine then
            routines := routines + 1
          else if stKind[k] <> cxFlat then
            level := level + 1;
        end;
        if headerDirective then
          level := level + 1;
        if routines > 0 then
        begin
          if header or closedRoutine or headerLike then
            level := level + routines
          else
            level := level + routines - 1;
        end;
        level := level + cont;
        if bump then
        begin
          level := level + 1;
          if not isComment then
            cont := cont + 1;
        end;
        oldCol := 0;
        if nlast >= 0 then
          lead := nlast + 1
        else
          lead := t^.b;
        for k := lead to t^.b - 1 do
          if src^[k] = #9 then
            oldCol := oldCol + 8
          else
            oldCol := oldCol + 1;
        aligned := -1;
        continued := paren > 0;
        if paren > 0 then
        begin
          p := paren;
          if symIs(i, ')') or symIs(i, ']') or (t^.nest and not symIs(i, '<')) then
            p := p - 1;
          level := level + p;
          { keep what is written if it is to the right of the line that
            opened the parenthesis (arguments aligned under it) }
          if oldCol > anchorOld then
            aligned := anchorNew + (oldCol - anchorOld);
        end
        else if (prevSig >= 0) and not bump then
        begin
          op := false;
          if tk(prevSig)^.kind = fkSym then
            op := (tk(prevSig)^.w = ',') or isOperator(tk(prevSig)^.w) or
                  (tk(prevSig)^.w = '+') or (tk(prevSig)^.w = '-') or
                  (tk(prevSig)^.w = '<') or (tk(prevSig)^.w = '>')
          else if tk(prevSig)^.kind = fkWord then
            op := inList(tk(prevSig)^.w,
                         '|and|or|xor|div|mod|shl|shr|in|is|as|not|');
          if op then
            level := level + 1;
          continued := op;
          if op and (oldCol > stmtOld) then
            aligned := stmtNew + (oldCol - stmtOld);
        end;
        if level < 0 then
          level := 0;
        col := level * indentWidth;
        if aligned >= 0 then
          col := aligned;
        addSpaces(col);
        lineOld := oldCol;
        lineNew := col;
        if not continued then
        begin
          stmtOld := oldCol;
          stmtNew := lineNew;
        end;
      end;
      if t^.kind = fkBlock then
      begin
        if nlast >= 0 then
          e := t^.b - nlast - 1
        else
          e := 0;
        emitComment(t^.b, t^.e, col - e);
      end
      else
        bufAddChars(fout, src, t^.b, t^.e - t^.b);
    end
    else
    begin
      addSpaces(gap(i));
      emitComment(t^.b, t^.e, 0);
    end;

    if isComment then
      continue;

    { after the token }
    if paren = 0 then
    begin
      if atDeclStart and not blockish and
         (routineWord(i) or ((wordIs(i, 'class') or wordIs(i, 'generic')) and
                             routineWord(nextCode(i)))) then
        inHeader := true;
      if wd = 'if' then
      begin
        if ifTop < maxDepth then
        begin
          ifDepth[ifTop] := stTop;
          ifCont[ifTop] := cont;
          ifTop := ifTop + 1;
        end
        else
          tooDeep := true;
      end;
      if header then
        push(cxRoutine)
      else if wd = 'begin' then
        push(cxBlock)
      else if statementBlock(i) then
        push(cxFlat)
      else if wd = 'try' then
        push(cxTry)
      else if wd = 'repeat' then
        push(cxRepeat)
      else if wd = 'asm' then
        push(cxAsm)
      else if wd = 'case' then
      begin
        if topIs(cxRecord) or topIs(cxClass) then
          push(cxVariant)
        else
          push(cxCase);
      end
      else if (wd = 'type') and prevSym('=') and wordIs(nextCode(i), 'helper') then
        push(cxClass) { type helper for ... }
      else if wd = 'record' then
        push(cxRecord)
      else if wd = 'object' then
      begin
        if not prevWord('of') then
          push(cxClass);
      end
      else if (wd = 'interface') or (wd = 'dispinterface') then
      begin
        if prevSym('=') then
          push(cxClass)
        else
          inInterface := true;
      end
      else if wd = 'class' then
      begin
        if classBody(i) then
          push(cxClass);
      end
      else if inList(wd, '|var|const|type|label|threadvar|resourcestring|') then
      begin
        if atDeclStart and not topIs(cxDecl) and not blockish then
          push(cxDecl);
      end;
    end;
    if t^.kind = fkSym then
    begin
      if (t^.w = '(') or (t^.w = '[') or (t^.nest and (t^.w = '<')) then
      begin
        if paren = 0 then
        begin
          anchorOld := lineOld;
          anchorNew := lineNew;
        end;
        paren := paren + 1;
      end
      else if ((t^.w = ')') or (t^.w = ']') or t^.nest) and (paren > 0) then
        paren := paren - 1
      else if (t^.w = ';') and (paren = 0) then
      begin
        cont := 0;
        while (ifTop > 0) and (ifDepth[ifTop - 1] >= stTop) do
          ifTop := ifTop - 1;
      end;
    end;
    prevSig := i;
  end;
  if fout.len > 0 then
    bufAddChar(fout, #10);
end;

{ The tokens and comments of the n characters at p, one per line, with the
  white space that formatting may change left out, in sig. }
procedure signature(p: PCharArray; n: int64; var sig: TBuf);
var
  list: TPtrList;
  i, ls, le, cs, ce: longint;
  t: PFTok;
  more: boolean;
begin
  listInit(list);
  scan(p, n, list);
  for i := 0 to list.count - 1 do
  begin
    t := PFTok(listGet(list, i));
    if t^.kind = fkBlock then
    begin
      ls := t^.b;
      while ls < t^.e do
      begin
        le := ls;
        while (le < t^.e) and (p^[le] <> #10) do
          le := le + 1;
        more := le < t^.e;
        cs := ls;
        while (cs < le) and ((p^[cs] = ' ') or (p^[cs] = #9)) do
          cs := cs + 1;
        ce := le;
        while (ce > cs) and ((p^[ce - 1] = ' ') or (p^[ce - 1] = #9) or
                             (p^[ce - 1] = #13)) do
          ce := ce - 1;
        bufAddChars(sig, p, cs, ce - cs);
        bufAddChar(sig, #10);
        if not more then
          break;
        ls := le + 1;
      end;
    end
    else
    begin
      bufAddChars(sig, p, t^.b, t^.e - t^.b);
      bufAddChar(sig, #10);
    end;
  end;
  listFree(list);
end;

function sameBuf(const a, b: TBuf): boolean;
var
  i: int64;
begin
  sameBuf := false;
  if a.len <> b.len then
    exit;
  for i := 0 to a.len - 1 do
    if a.data^[i] <> b.data^[i] then
      exit;
  sameBuf := true;
end;

function formatSource(p: PCharArray; len: int64; indent: longint;
                      var outBuf: TBuf; var err: string): boolean;
var
  norm: TBuf;
  i, mark: int64;
  crlf: boolean;
  firstBreak: int64;
  sigIn, sigOut: TBuf;
  text: TBuf;
begin
  formatSource := false;
  { a byte order mark stays where it is, before the formatted text }
  mark := byteOrderMark(p, len);
  skipBytes(p, len, mark);
  { the text with its line ends as #10 }
  bufInit(norm);
  crlf := false;
  firstBreak := -1;
  for i := 0 to len - 1 do
    if p^[i] = #10 then
    begin
      firstBreak := i;
      break;
    end;
  if (firstBreak > 0) and (p^[firstBreak - 1] = #13) then
    crlf := true;
  for i := 0 to len - 1 do
  begin
    if (p^[i] = #13) and (i + 1 < len) and (p^[i + 1] = #10) then
      continue;
    bufAddChar(norm, p^[i]);
  end;
  src := norm.data;
  srcLen := norm.len;
  indentWidth := indent;
  if indentWidth < 1 then
    indentWidth := 2;
  listInit(toks);
  if norm.len > 0 then
    scan(src, srcLen, toks);
  stTop := 0;
  ifTop := 0;
  tooDeep := false;
  cont := 0;
  paren := 0;
  inHeader := false;
  inInterface := false;
  elseCase := false;
  prevSig := -1;
  lineOld := 0;
  lineNew := 0;
  stmtOld := 0;
  stmtNew := 0;
  anchorOld := 0;
  anchorNew := 0;
  bufInit(fout);
  layout;
  if tooDeep then
  begin
    err := 'cannot format this file: its statements are nested too deeply (more ' +
           'than 8192 levels); left as it is';
    exit;
  end;
  bufInit(sigIn);
  bufInit(sigOut);
  signature(src, srcLen, sigIn);
  signature(fout.data, fout.len, sigOut);
  if not sameBuf(sigIn, sigOut) then
  begin
    err := 'cannot format this file safely (an unterminated comment or string?); ' +
           'left as it is';
    exit;
  end;
  bufInit(text);
  if mark > 0 then
    bufAdd(text, #$EF#$BB#$BF);
  for i := 0 to fout.len - 1 do
  begin
    if crlf and (fout.data^[i] = #10) then
      bufAddChar(text, #13);
    bufAddChar(text, fout.data^[i]);
  end;
  outBuf := text;
  formatSource := true;
end;

{ The command }

procedure fmtUsage(f: pointer);
begin
  sysWrite(f, 'usage: p3 fmt [--check] [--stdout] [--indent=N] <file|directory|->...' + #10 +
    '  Reformats Pascal source in place (a directory: its .pas, .pp, .p,' + #10 +
    '  .lpr and .dpr files, without the hidden directories); ''-'' reads' + #10 +
    '  the standard input and writes the standard output.' + #10 +
    '  --check     change nothing, list the files that would change, and' + #10 +
    '              exit 1 if there are any' + #10 +
    '  --stdout    write the result to the standard output' + #10 +
    '  --indent=N  spaces per level (default 2)' + #10);
end;

procedure fmtError(const msg: string);
begin
  sysWrite(sysErr, 'p3: error: ' + msg + #10);
end;

{ Is text (len bytes at p) the formatted buffer b? }
function sameText(p: PCharArray; len: int64; const b: TBuf): boolean;
var
  i: int64;
begin
  sameText := false;
  if len <> b.len then
    exit;
  for i := 0 to len - 1 do
    if p^[i] <> b.data^[i] then
      exit;
  sameText := true;
end;

procedure runFormat(first: longint);
var
  check, toStdout: boolean;
  indent, i, j, status, n, code: longint;
  arg, listText, one, f: string;
  inputs, files: TPtrList; { of PName }
  data: PCharArray;
  len: int64;
  fmtOut: TBuf;
  err: string;
  changed, stdinInput: boolean;
begin
  check := false;
  toStdout := false;
  indent := 2;
  listInit(inputs);
  i := first;
  while i <= paramcount do
  begin
    arg := sysParamStr(i);
    if arg = '--check' then
      check := true
    else if arg = '--stdout' then
      toStdout := true
    else if copy(arg, 1, 9) = '--indent=' then
    begin
      n := 0;
      code := 0;
      if length(arg) = 9 then
        code := 1;
      for j := 10 to length(arg) do
        if (arg[j] >= '0') and (arg[j] <= '9') and (n < 1000) then
          n := n * 10 + ord(arg[j]) - ord('0')
        else
          code := 1;
      if (code <> 0) or (n < 1) or (n > 16) then
      begin
        fmtError('--indent needs a number from 1 to 16');
        sysFlush;
        sysExit(1);
      end;
      indent := n;
    end
    else if (arg = '-h') or (arg = '--help') then
    begin
      fmtUsage(sysOut);
      sysFlush;
      sysExit(0);
    end
    else if (length(arg) > 0) and (arg[1] = '-') and (arg <> '-') then
    begin
      fmtError('unknown option ''' + arg + ''' of ''p3 fmt''');
      fmtUsage(sysErr);
      sysFlush;
      sysExit(1);
    end
    else
      listAdd(inputs, intern(arg));
    i := i + 1;
  end;
  if inputs.count = 0 then
  begin
    fmtError('''p3 fmt'' needs a file or directory to format');
    fmtUsage(sysErr);
    sysFlush;
    sysExit(1);
  end;
  listInit(files);
  for i := 0 to inputs.count - 1 do
  begin
    arg := nameStr(PName(listGet(inputs, i)));
    if (arg <> '-') and sysIsDirectory(arg) then
    begin
      listText := sysListSources(arg);
      one := '';
      for j := 1 to length(listText) do
      begin
        if listText[j] = #10 then
        begin
          listAdd(files, intern(one));
          one := '';
        end
        else
          one := one + listText[j];
      end;
    end
    else
      listAdd(files, intern(arg));
  end;
  status := 0;
  for i := 0 to files.count - 1 do
  begin
    f := nameStr(PName(listGet(files, i)));
    stdinInput := f = '-';
    if not sysReadFile(f, data, len) then
    begin
      fmtError('cannot read ''' + f + '''');
      status := 1;
      continue;
    end;
    bufInit(fmtOut);
    if not formatSource(data, len, indent, fmtOut, err) then
    begin
      fmtError(f + ': ' + err);
      status := 1;
      continue;
    end;
    changed := not sameText(data, len, fmtOut);
    if stdinInput or toStdout then
    begin
      if check then
      begin
        if changed then
        begin
          if stdinInput then
            sysWrite(sysOut, '<stdin>' + #10)
          else
            sysWrite(sysOut, f + #10);
          status := 1;
        end;
      end
      else
        bufWrite(fmtOut, sysOut);
    end
    else if changed then
    begin
      if check then
      begin
        sysWrite(sysOut, f + #10);
        status := 1;
      end
      else if not sysWriteFile(f, fmtOut.data, fmtOut.len) then
      begin
        fmtError('cannot write ''' + f + '''');
        status := 1;
      end;
    end;
  end;
  sysFlush;
  sysExit(status);
end;

end.
