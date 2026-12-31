{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit yaml;
{ YAML 1.2 (yaml.org) with its core schema, shaped like unit json.

  TYamlReader gives the events of a text: the start and end of the stream,
  of each document and of each sequence and mapping, scalars and aliases. A
  TYamlDocument is built from them, and a TYamlValue is a handle on a value
  of a document, valid while the document is. TYamlWriter writes YAML text.

  A plain (unquoted) scalar is null, a boolean, an integer, a float or a
  string by the core schema: yes, no, on and off are strings, and 0755 is
  the integer 755 (octal is written 0o755). Quoted and block scalars are
  strings. The tags !!str, !!int, !!float, !!bool, !!null, !!seq and !!map
  say the kind; other tags are kept. An alias is the same value as its
  anchor, not a copy: changing one changes both. An alias inside its own
  anchor is refused, and so is a key twice in one mapping.

  Comments and the layout of the source are not kept. Merge keys (<<), a
  YAML 1.1 extension, are ordinary keys. The text is UTF-8. Errors raise
  EYamlError, with the line and column (in bytes). }

{$H+}
{$modeswitch advancedrecords}

interface

uses sysutils, json;

type
  EYamlError = class(Exception)
  public
    { 1-based; 0 when the error is not about a place in a text }
    Line, Column: Integer;
    { the message without the position }
    Reason: string;
  end;

  TYamlEventKind = (yeNone, yeStreamStart, yeStreamEnd, yeDocumentStart,
                    yeDocumentEnd, yeSequenceStart, yeSequenceEnd,
                    yeMappingStart, yeMappingEnd, yeScalar, yeAlias);

  TYamlStyle = (ysPlain, ysSingleQuoted, ysDoubleQuoted, ysLiteral, ysFolded);

  TYamlEvent = record
    Kind: TYamlEventKind;
    Anchor: string;  { of a value; an alias: the anchor it names }
    Tag: string;     { resolved: tag:yaml.org,2002:str, !local, ... }
    Value: string;   { a scalar's text }
    Style: TYamlStyle;
    Flow: Boolean;     { a collection written with [ ] or braces }
    Explicit: Boolean; { a document started by --- or ended by ... }
    Pos: Integer;      { the byte of the text it is at }
  end;

  TYamlReader = class
  private
    FText: string;
    FLen, FPos, FLineStart: Integer;
    FEvents: array of TYamlEvent;
    FCount, FNext: Integer;
    FDepth, FMaxDepth: Integer;
    FParsed: Boolean;
    FTagHandles, FTagPrefixes: array of string;
    FHandles: Integer;
    { of the white space last passed: did it have a line break, a tab }
    FBroke, FTabbed: Boolean;
    FCurrent: TYamlEvent;
    { the properties read for the next node }
    function Peek(Ahead: Integer = 0): Char;
    function Column: Integer;
    function Indent: Integer;
    function IsBlankAt(Ahead: Integer): Boolean;
    function AtMarker: Boolean;
    function AtEnd: Boolean;
    procedure NewLine;
    procedure Skip;
    procedure SkipFlow(MinIndent: Integer);
    function EmitAt(At: Integer; K: TYamlEventKind; Where: Integer): Integer;
    function Emit(K: TYamlEventKind): Integer;
    procedure EmitScalar(const Anchor, Tag, Value: string; Style: TYamlStyle;
                         Where: Integer);
    procedure ParseStream;
    procedure ParseDirectives(var Seen: Boolean);
    procedure ParseProperties(var Anchor, Tag: string);
    function ReadName: string;
    function ReadTag: string;
    function PlainStart(InFlow: Boolean): Boolean;
    function ReadPlain(MinIndent: Integer; InFlow: Boolean; out Multi: Boolean): string;
    function ReadQuoted(MinIndent: Integer; out Multi: Boolean): string;
    procedure ReadDoubleEscape(var S: string);
    function ReadBlockScalar(ParentIndent: Integer): string;
    procedure BlockNode(ParentIndent: Integer; Compact, SameSeq: Boolean);
    procedure BlockSequence(Col: Integer; const Anchor, Tag: string; Where: Integer);
    procedure BlockMapping(Col: Integer);
    procedure MappingValue(Col: Integer);
    procedure FlowNode(MinIndent: Integer);
    procedure FlowCollection(MinIndent: Integer; const Anchor, Tag: string);
    procedure FlowPair(MinIndent: Integer);
  public
    constructor Create(const Text: string);
    { Moves to the next event; false after yeStreamEnd. The whole text is
      parsed, and its errors raised, at the first call. }
    function Read: Boolean;
    property Event: TYamlEvent read FCurrent;
    function Kind: TYamlEventKind;
    function Value: string;
    function Anchor: string;
    function Tag: string;
    { the most nested collections allowed (256 by default) }
    property MaxDepth: Integer read FMaxDepth write FMaxDepth;
    { raises EYamlError at byte At of the text }
    procedure ErrorAt(const Reason: string; At: Integer);
    procedure Error(const Reason: string);
  end;

  TYamlKind = (ykNull, ykBoolean, ykInteger, ykFloat, ykString, ykSequence,
               ykMapping);

  TYamlDocument = class;
  TYamlWriter = class;

  TYamlNode = class
  public
    Kind: TYamlKind;
    Str: string;      { a scalar's text }
    Tag: string;      { a tag that is not the kind's own, else '' }
    Int: Int64;
    Dbl: Double;
    Bool: Boolean;
    Count: Integer;   { a sequence's or mapping's members }
    Items: array of TYamlNode;
    Keys: array of TYamlNode; { a mapping's }
    { a mapping's lookup of its string-like keys (member index + 1) }
    Slots: array of Integer;
    Open: Boolean;    { still being built }
    Uses_, Written: Integer; { for writing: shared nodes get anchors }
    function Find(const Name: string): Integer;
    { is one of a mapping's keys the string Name? }
    function HasStringKey(const Name: string): Boolean;
    procedure Append(Key, Item: TYamlNode);
    procedure Delete(Index: Integer);
    procedure Reindex;
  end;

  { the index of V[...]: a key or an index }
  TYamlKey = record
    Name: string;
    Index: Integer; { -1 for a name }
    class operator :=(const S: string): TYamlKey;
    class operator :=(I: Integer): TYamlKey;
  end;

  TYamlValue = record
  private
    FNode: TYamlNode;
    FDoc: TYamlDocument;
    function GetItem(const K: TYamlKey): TYamlValue;
    procedure Need(K: TYamlKind);
    function NewChild(K: TYamlKind): TYamlNode;
    procedure Slot(const Name: string; N: TYamlNode);
    procedure Push(N: TYamlNode);
    function StringNode(const S: string): TYamlNode;
    function IntNode(I: Int64): TYamlNode;
    function FloatNode(D: Double): TYamlNode;
    function BoolNode(B: Boolean): TYamlNode;
  public
    { a value that is not there: V['missing'], V[99] }
    function Exists: Boolean;
    function Kind: TYamlKind;
    function IsNull: Boolean;
    function IsBoolean: Boolean;
    function IsInteger: Boolean;
    function IsFloat: Boolean;
    function IsString: Boolean;
    function IsSequence: Boolean;
    function IsMapping: Boolean;
    { these raise EYamlError when the value is of another kind (or is not
      there); AsDouble also takes an integer }
    function AsString: string;
    function AsInt64: Int64;
    function AsDouble: Double;
    function AsBoolean: Boolean;
    { a scalar's text as it was written: 1.10, 0x1F, True }
    function AsText: string;
    { ... and these give Default instead }
    function AsStringDef(const Default: string): string;
    function AsInt64Def(Default: Int64): Int64;
    function AsDoubleDef(Default: Double): Double;
    function AsBooleanDef(Default: Boolean): Boolean;
    { a tag of the source that is not a core one ('!point'), else '' }
    function Tag: string;
    { the members of a sequence or mapping (0 for the others) }
    function Count: Integer;
    function Get(const Name: string): TYamlValue;
    function TryGet(const Name: string; out V: TYamlValue): Boolean;
    function Has(const Name: string): Boolean;
    { a sequence's element, or a mapping's I-th value }
    function At(I: Integer): TYamlValue;
    function KeyAt(I: Integer): TYamlValue;
    { V['name'], V[0], V['a'][0]['b'] }
    property Items[const K: TYamlKey]: TYamlValue read GetItem; default;
    { by names separated by dots, a number indexing a sequence:
      'spec.containers.0.image' (for names with a dot, use V[...]) }
    function Path(const Dotted: string): TYamlValue;
    { changes: a mapping's member (replaced if the key is there) ... }
    procedure Put(const Name: string; const S: string); overload;
    procedure Put(const Name: string; I: Int64); overload;
    procedure Put(const Name: string; D: Double); overload;
    procedure Put(const Name: string; B: Boolean); overload;
    procedure Put(const Name: string; const V: TYamlValue); overload;
    procedure PutNull(const Name: string);
    function PutMapping(const Name: string): TYamlValue;
    function PutSequence(const Name: string): TYamlValue;
    { ... a sequence's element, at its end }
    procedure Add(const S: string); overload;
    procedure Add(I: Int64); overload;
    procedure Add(D: Double); overload;
    procedure Add(B: Boolean); overload;
    procedure Add(const V: TYamlValue); overload;
    procedure AddNull;
    function AddMapping: TYamlValue;
    function AddSequence: TYamlValue;
    { removes a mapping's member (false if it is not there) }
    function Delete(const Name: string): Boolean;
    { removes a sequence's element }
    procedure Remove(I: Integer);
    { the value as YAML text }
    function ToYaml: string;
    property Document: TYamlDocument read FDoc;
  end;

  TYamlMember = record
    Key: string; { the key's text }
    Value: TYamlValue;
  end;

  TYamlDocument = class
  private
    FRoot: TYamlNode;
    FNodes: array of TYamlNode;
    FUsed: Integer;
    FAnchorNames: array of string;
    FAnchorNodes: array of TYamlNode;
    FAnchors: Integer;
    function NewNode(K: TYamlKind): TYamlNode;
    function Handle(N: TYamlNode): TYamlValue;
    function Clone(Source: TYamlNode): TYamlNode;
    procedure FreeNodes;
    function Build(R: TYamlReader): TYamlNode;
  public
    { an empty document (its root null) }
    constructor Create;
    destructor Destroy; override;
    { parses Text, one document, into this one, replacing what it had (the
      values taken from it before are no longer valid) }
    procedure Load(const Text: string);
    function Root: TYamlValue;
    { replaces the root with a copy of V }
    procedure SetRoot(const V: TYamlValue);
    { makes the root an empty mapping or sequence }
    function RootMapping: TYamlValue;
    function RootSequence: TYamlValue;
    function ToYaml: string;
  end;

  TYamlDocuments = array of TYamlDocument;

  { writes YAML text, in block style: mappings and sequences by Begin... and
    End..., a mapping's Key before each of its values }
  TYamlWriter = class
  private
    FBuf: array of Char;
    FLen: Integer;
    FIsMapping: array of Boolean;
    FCount: array of Integer;
    FPending: array of string; { an anchor or tag of the collection }
    FDepth: Integer;
    FAfterKey: Boolean;
    FProps: string;
    procedure Put(const S: string);
    procedure Pad(N: Integer);
    procedure Lead(Collection: Boolean);
    procedure Scalar(const S: string);
    procedure BeginCollection(IsMapping: Boolean);
    procedure EndCollection(const Empty: string);
  public
    procedure BeginMapping;
    procedure EndMapping;
    procedure BeginSequence;
    procedure EndSequence;
    procedure Key(const K: string);
    { a key already written as YAML (quoted, or a flow collection) }
    procedure RawKey(const K: string);
    procedure Value(const S: string); overload;
    procedure Value(I: Int64); overload;
    procedure Value(D: Double); overload;
    procedure Value(B: Boolean); overload;
    procedure Null;
    { YAML written as it is after a key or '- ' }
    procedure Raw(const S: string);
    { an anchor or tag for the next value }
    procedure Property_(const S: string);
    function Text: string;
  end;

{ Parses Text, one document: a new document (free it), or EYamlError. }
function YamlParse(const Text: string): TYamlDocument;
{ every document of Text (free each) }
function YamlParseAll(const Text: string): TYamlDocuments;
{ Is Text valid YAML (any number of documents)? }
function YamlValid(const Text: string): Boolean;
{ S written as a scalar that reads back as the string S }
function YamlQuote(const S: string): string;
function YamlFloat(D: Double): string;
function YamlKindName(K: TYamlKind): string;
{ raises EYamlError without a position }
procedure YamlError(const Reason: string);
{ the elements of a sequence, the members of a mapping, for for-in }
function YamlItems(const V: TYamlValue): iterator TYamlValue;
function YamlMembers(const V: TYamlValue): iterator TYamlMember;

implementation

const
  CoreTag = 'tag:yaml.org,2002:';

procedure YamlError(const Reason: string);
var
  E: EYamlError;
begin
  E := EYamlError.Create(Reason);
  E.Reason := Reason;
  raise E;
end;

function YamlKindName(K: TYamlKind): string;
begin
  case K of
    ykNull: Result := 'null';
    ykBoolean: Result := 'a boolean';
    ykInteger: Result := 'an integer';
    ykFloat: Result := 'a float';
    ykString: Result := 'a string';
    ykSequence: Result := 'a sequence';
    ykMapping: Result := 'a mapping';
  end;
end;

function IsFlowIndicator(C: Char): Boolean; inline;
begin
  Result := C in [',', '[', ']', '{', '}'];
end;

function Utf8Of(Code: Int64): string;
begin
  if Code < $80 then
    Result := Chr(Code)
  else if Code < $800 then
    Result := Chr($C0 or (Code shr 6)) + Chr($80 or (Code and $3F))
  else if Code < $10000 then
    Result := Chr($E0 or (Code shr 12)) + Chr($80 or ((Code shr 6) and $3F)) +
              Chr($80 or (Code and $3F))
  else
    Result := Chr($F0 or (Code shr 18)) + Chr($80 or ((Code shr 12) and $3F)) +
              Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F));
end;

function Repeated(C: Char; Count: Integer): string;
var
  I: Integer;
begin
  SetLength(Result, Count);
  for I := 1 to Count do
    Result[I] := C;
end;

{ --- TYamlReader: characters and white space --- }

constructor TYamlReader.Create(const Text: string);
begin
  FText := Text;
  FLen := Length(Text);
  FPos := 1;
  if Copy(Text, 1, 3) = #$EF#$BB#$BF then
    FPos := 4;
  FLineStart := FPos;
  FMaxDepth := 256;
end;

procedure TYamlReader.ErrorAt(const Reason: string; At: Integer);
var
  E: EYamlError;
  I, Line, Col: Integer;
begin
  Line := 1;
  Col := 1;
  for I := 1 to At - 1 do
    if (I <= FLen) and ((FText[I] = #10) or
       ((FText[I] = #13) and ((I >= FLen) or (FText[I + 1] <> #10)))) then
    begin
      Inc(Line);
      Col := 1;
    end
    else
      Inc(Col);
  E := EYamlError.Create(Reason + ' at line ' + IntToStr(Line) + ' column ' +
                         IntToStr(Col));
  E.Reason := Reason;
  E.Line := Line;
  E.Column := Col;
  raise E;
end;

procedure TYamlReader.Error(const Reason: string);
begin
  ErrorAt(Reason, FPos);
end;

{ the byte Ahead of FPos; #0 past the end, and a line break is #10 }
function TYamlReader.Peek(Ahead: Integer): Char;
begin
  if FPos + Ahead > FLen then
    exit(#0);
  Result := FText[FPos + Ahead];
  if Result = #13 then
    Result := #10;
end;

function TYamlReader.Column: Integer;
begin
  Result := FPos - FLineStart;
end;

{ the spaces the line begins with }
function TYamlReader.Indent: Integer;
var
  I: Integer;
begin
  I := FLineStart;
  while (I <= FLen) and (FText[I] = ' ') do
    Inc(I);
  Result := I - FLineStart;
end;

{ is there white space, a line break or the end there }
function TYamlReader.IsBlankAt(Ahead: Integer): Boolean;
begin
  Result := (FPos + Ahead > FLen) or (FText[FPos + Ahead] in [' ', #9, #10, #13]);
end;

function TYamlReader.AtEnd: Boolean;
begin
  Result := FPos > FLen;
end;

{ at a --- or ... that ends the document }
function TYamlReader.AtMarker: Boolean;
begin
  Result := (Column = 0) and
            (((Peek = '-') and (Peek(1) = '-') and (Peek(2) = '-')) or
             ((Peek = '.') and (Peek(1) = '.') and (Peek(2) = '.'))) and
            IsBlankAt(3);
end;

procedure TYamlReader.NewLine;
begin
  if (FText[FPos] = #13) and (FPos < FLen) and (FText[FPos + 1] = #10) then
    Inc(FPos);
  Inc(FPos);
  FLineStart := FPos;
end;

{ white space, comments and line breaks }
procedure TYamlReader.Skip;
var
  I: Integer;
begin
  { is only white space before this on the line? }
  I := FPos - 1;
  FTabbed := False;
  while (I >= FLineStart) and (FText[I] in [' ', #9]) do
  begin
    if FText[I] = #9 then
      FTabbed := True;
    Dec(I);
  end;
  FBroke := I < FLineStart;
  if not FBroke then
    FTabbed := False;
  while FPos <= FLen do
    case FText[FPos] of
      ' ': Inc(FPos);
      #9:
        begin
          FTabbed := True;
          Inc(FPos);
        end;
      '#':
        begin
          { a comment follows white space }
          if (FPos > FLineStart) and not (FText[FPos - 1] in [' ', #9]) then
            exit;
          while (FPos <= FLen) and not (FText[FPos] in [#10, #13]) do
            Inc(FPos);
        end;
      #10, #13:
        begin
          NewLine;
          FBroke := True;
          FTabbed := False;
        end;
    else
      exit;
    end;
end;

{ the same inside [ ] and braces, where a line must stay indented }
procedure TYamlReader.SkipFlow(MinIndent: Integer);
begin
  Skip;
  if AtEnd then
    exit;
  if AtMarker then
    Error('a document ends inside a flow collection');
  if FBroke and (Indent < MinIndent) then
    Error('not indented enough');
end;

{ --- events --- }

function TYamlReader.EmitAt(At: Integer; K: TYamlEventKind; Where: Integer): Integer;
var
  I: Integer;
  E: TYamlEvent;
begin
  if FCount >= Length(FEvents) then
    SetLength(FEvents, FCount * 2 + 16);
  for I := FCount downto At + 1 do
    FEvents[I] := FEvents[I - 1];
  E.Kind := K;
  E.Pos := Where;
  FEvents[At] := E;
  Inc(FCount);
  Result := At;
end;

function TYamlReader.Emit(K: TYamlEventKind): Integer;
begin
  Result := EmitAt(FCount, K, FPos);
end;

procedure TYamlReader.EmitScalar(const Anchor, Tag, Value: string;
                                 Style: TYamlStyle; Where: Integer);
var
  I: Integer;
begin
  I := EmitAt(FCount, yeScalar, Where);
  FEvents[I].Anchor := Anchor;
  FEvents[I].Tag := Tag;
  FEvents[I].Value := Value;
  FEvents[I].Style := Style;
end;

{ --- the stream --- }

procedure TYamlReader.ParseDirectives(var Seen: Boolean);
var
  Name, Handle, Prefix: string;
  I, Start: Integer;
  HadVersion: Boolean;

  procedure Spaces;
  begin
    while Peek in [' ', #9] do
      Inc(FPos);
  end;

  function Word_: string;
  var
    From: Integer;
  begin
    From := FPos;
    while not IsBlankAt(0) do
      Inc(FPos);
    Result := Copy(FText, From, FPos - From);
  end;

begin
  Seen := False;
  HadVersion := False;
  while (Column = 0) and (Peek = '%') do
  begin
    Start := FPos;
    Inc(FPos);
    Name := Word_;
    Spaces;
    if Name = 'YAML' then
    begin
      if HadVersion then
        ErrorAt('a second %YAML directive', Start);
      HadVersion := True;
      Prefix := Word_;
      if (Length(Prefix) < 3) or (Copy(Prefix, 1, 2) <> '1.') then
        ErrorAt('unsupported YAML version', Start);
      for I := 3 to Length(Prefix) do
        if not (Prefix[I] in ['0'..'9']) then
          ErrorAt('unsupported YAML version', Start);
    end
    else if Name = 'TAG' then
    begin
      Handle := Word_;
      Spaces;
      Prefix := Word_;
      if (Handle = '') or (Prefix = '') or (Handle[1] <> '!') or
         ((Length(Handle) > 1) and (Handle[Length(Handle)] <> '!')) then
        ErrorAt('invalid %TAG directive', Start);
      for I := 0 to FHandles - 1 do
        if FTagHandles[I] = Handle then
          ErrorAt('a tag handle declared twice', Start);
      SetLength(FTagHandles, FHandles + 1);
      SetLength(FTagPrefixes, FHandles + 1);
      FTagHandles[FHandles] := Handle;
      FTagPrefixes[FHandles] := Prefix;
      Inc(FHandles);
    end
    else
      { a reserved directive: its parameters are ignored }
      while not (Peek in [#0, #10, '#']) do
        Inc(FPos);
    Spaces;
    if not (Peek in [#0, #10, '#']) then
      Error('unexpected text after a directive');
    Seen := True;
    Skip;
  end;
end;

procedure TYamlReader.ParseStream;
var
  I: Integer;
  Directives, Explicit, Ended: Boolean;
begin
  if not JsonValidUtf8(FText) then
    YamlError('the text is not valid UTF-8');
  { YAML has no control characters (and Peek uses #0 for the end) }
  for I := 1 to FLen do
    if (FText[I] < ' ') and not (FText[I] in [#9, #10, #13]) then
      ErrorAt('control character', I);
  Emit(yeStreamStart);
  Ended := True; { directives may come first, and after ... }
  while True do
  begin
    Skip;
    if AtEnd then
      break;
    if (Column = 0) and (Peek = '.') and AtMarker then
    begin
      { a lone ... }
      Inc(FPos, 3);
      Skip;
      if not FBroke and not AtEnd then
        Error('unexpected text after ...');
      Ended := True;
      continue;
    end;
    FHandles := 0;
    Directives := False;
    if (Column = 0) and (Peek = '%') then
    begin
      if not Ended then
        Error('a directive needs ... before it');
      ParseDirectives(Directives);
    end;
    Explicit := AtMarker and (Peek = '-');
    if Directives and not Explicit then
      Error('expected --- after directives');
    if not Explicit and not Ended then
      Error('expected --- or the end');
    I := Emit(yeDocumentStart);
    FEvents[I].Explicit := Explicit;
    FDepth := 0;
    if Explicit then
    begin
      Inc(FPos, 3);
      BlockNode(-1, False, True);
    end
    else
      BlockNode(-1, True, True);
    Skip;
    if not AtEnd and not AtMarker then
      Error('unexpected text');
    I := Emit(yeDocumentEnd);
    Ended := False;
    if not AtEnd and (Peek = '.') then
    begin
      FEvents[I].Explicit := True;
      Inc(FPos, 3);
      Skip;
      if not FBroke and not AtEnd then
        Error('unexpected text after ...');
      Ended := True;
    end;
  end;
  Emit(yeStreamEnd);
end;

function TYamlReader.Read: Boolean;
begin
  if not FParsed then
  begin
    ParseStream;
    FParsed := True;
  end;
  if FNext >= FCount then
  begin
    FCurrent.Kind := yeNone;
    exit(False);
  end;
  FCurrent := FEvents[FNext];
  Inc(FNext);
  Result := True;
end;

function TYamlReader.Kind: TYamlEventKind;
begin
  Result := FCurrent.Kind;
end;

function TYamlReader.Value: string;
begin
  Result := FCurrent.Value;
end;

function TYamlReader.Anchor: string;
begin
  Result := FCurrent.Anchor;
end;

function TYamlReader.Tag: string;
begin
  Result := FCurrent.Tag;
end;

{ --- properties --- }

{ an anchor's or alias's name }
function TYamlReader.ReadName: string;
var
  From: Integer;
begin
  From := FPos;
  while not IsBlankAt(0) and not IsFlowIndicator(Peek) do
    Inc(FPos);
  if FPos = From then
    Error('expected a name');
  Result := Copy(FText, From, FPos - From);
end;

function TYamlReader.ReadTag: string;
var
  From, I, Start: Integer;
  Handle, Suffix: string;

  { %xx in a suffix }
  function Decoded(const S: string): string;
  var
    K, H: Integer;
  begin
    Result := '';
    K := 1;
    while K <= Length(S) do
    begin
      if S[K] = '%' then
      begin
        if (K + 2 > Length(S)) or not TryStrToInt('$' + Copy(S, K + 1, 2), H) then
          ErrorAt('invalid % escape in a tag', Start);
        Result := Result + Chr(H);
        Inc(K, 3);
      end
      else
      begin
        Result := Result + S[K];
        Inc(K);
      end;
    end;
  end;

begin
  Start := FPos;
  Inc(FPos); { ! }
  if Peek = '<' then
  begin
    Inc(FPos);
    From := FPos;
    while not IsBlankAt(0) and (Peek <> '>') do
      Inc(FPos);
    if Peek <> '>' then
      ErrorAt('unterminated tag', Start);
    Result := Copy(FText, From, FPos - From);
    Inc(FPos);
    if (Result = '') or (Result = '!') then
      ErrorAt('invalid tag', Start);
    exit;
  end;
  From := FPos;
  while not IsBlankAt(0) and not IsFlowIndicator(Peek) do
    Inc(FPos);
  Suffix := Copy(FText, From, FPos - From);
  Handle := '!';
  I := Pos('!', Suffix);
  if I > 0 then
  begin
    Handle := '!' + Copy(Suffix, 1, I);
    Suffix := Copy(Suffix, I + 1, Length(Suffix));
    if (Suffix = '') or (Pos('!', Suffix) > 0) then
      ErrorAt('invalid tag', Start);
  end
  else if Suffix = '' then
    exit('!'); { the non-specific tag }
  for I := 0 to FHandles - 1 do
    if FTagHandles[I] = Handle then
      exit(FTagPrefixes[I] + Decoded(Suffix));
  if Handle = '!' then
    Result := '!' + Decoded(Suffix)
  else if Handle = '!!' then
    Result := CoreTag + Decoded(Suffix)
  else
  begin
    ErrorAt('undeclared tag handle ' + Handle, Start);
    Result := '';
  end;
end;

{ &anchor and !tag, on one line, in either order }
procedure TYamlReader.ParseProperties(var Anchor, Tag: string);
begin
  while Peek in ['&', '!'] do
  begin
    if Peek = '&' then
    begin
      if Anchor <> '' then
        Error('a second anchor');
      Inc(FPos);
      Anchor := ReadName;
    end
    else
    begin
      if Tag <> '' then
        Error('a second tag');
      Tag := ReadTag;
    end;
    if not IsBlankAt(0) and not IsFlowIndicator(Peek) then
      Error('expected a space');
    while Peek in [' ', #9] do
      Inc(FPos);
  end;
end;

{ --- scalars --- }

function TYamlReader.PlainStart(InFlow: Boolean): Boolean;
var
  C: Char;
begin
  C := Peek;
  if C in ['-', '?', ':'] then
    exit(not IsBlankAt(1) and not (InFlow and IsFlowIndicator(Peek(1))));
  Result := not (C in [#0, #10, ' ', #9, ',', '[', ']', '{', '}', '#', '&', '*',
                       '!', '|', '>', '''', '"', '%', '@', '`']);
end;

{ a plain scalar, whose later lines are indented MinIndent or more }
function TYamlReader.ReadPlain(MinIndent: Integer; InFlow: Boolean;
                               out Multi: Boolean): string;
var
  From, Last, Breaks, SavePos, SaveLine: Integer;
  C: Char;

  { the end of this line's part: Last is after its last character }
  procedure Line;
  begin
    Last := FPos;
    while True do
    begin
      C := Peek;
      if C in [#0, #10] then
        break;
      if C in [' ', #9] then
      begin
        Inc(FPos);
        continue;
      end;
      if (C = '#') and (FPos > FLineStart) and (FText[FPos - 1] in [' ', #9]) then
        break;
      if (C = ':') and (IsBlankAt(1) or (InFlow and IsFlowIndicator(Peek(1)))) then
        break;
      if InFlow and IsFlowIndicator(C) then
        break;
      if (C < ' ') or (C = #127) then
        Error('control character');
      Inc(FPos);
      Last := FPos;
    end;
  end;

begin
  Multi := False;
  Result := '';
  From := FPos;
  Line;
  Result := Copy(FText, From, Last - From);
  while Peek = #10 do
  begin
    SavePos := FPos;
    SaveLine := FLineStart;
    Breaks := 0;
    while Peek = #10 do
    begin
      NewLine;
      Inc(Breaks);
      while Peek in [' ', #9] do
        Inc(FPos);
    end;
    C := Peek;
    if (C = #0) or (C = '#') or (Indent < MinIndent) or
       ((Column = 0) and AtMarker) or
       ((C = ':') and (IsBlankAt(1) or (InFlow and IsFlowIndicator(Peek(1))))) or
       (InFlow and IsFlowIndicator(C)) then
    begin
      FPos := SavePos;
      FLineStart := SaveLine;
      break;
    end;
    From := FPos;
    Line;
    if Breaks = 1 then
      Result := Result + ' ' + Copy(FText, From, Last - From)
    else
      Result := Result + Repeated(#10, Breaks - 1) + Copy(FText, From, Last - From);
    Multi := True;
  end;
  { (leave the white space after it: a comment needs it) }
end;

procedure TYamlReader.ReadDoubleEscape(var S: string);
var
  C: Char;
  I, N, Start: Integer;
  Code: Int64;
begin
  Start := FPos;
  Inc(FPos);
  C := Peek;
  Inc(FPos);
  N := 0;
  case C of
    '0': S := S + #0;
    'a': S := S + #7;
    'b': S := S + #8;
    't', #9: S := S + #9;
    'n': S := S + #10;
    'v': S := S + #11;
    'f': S := S + #12;
    'r': S := S + #13;
    'e': S := S + #27;
    ' ': S := S + ' ';
    '"': S := S + '"';
    '/': S := S + '/';
    '\': S := S + '\';
    'N': S := S + Utf8Of($85);
    '_': S := S + Utf8Of($A0);
    'L': S := S + Utf8Of($2028);
    'P': S := S + Utf8Of($2029);
    'x': N := 2;
    'u': N := 4;
    'U': N := 8;
  else
    ErrorAt('invalid escape', Start);
  end;
  if N = 0 then
    exit;
  Code := 0;
  for I := 1 to N do
  begin
    case Peek of
      '0'..'9': Code := Code * 16 + Ord(Peek) - Ord('0');
      'a'..'f': Code := Code * 16 + Ord(Peek) - Ord('a') + 10;
      'A'..'F': Code := Code * 16 + Ord(Peek) - Ord('A') + 10;
    else
      ErrorAt('expected hexadecimal digits', Start);
    end;
    Inc(FPos);
  end;
  if (Code > $10FFFF) or ((Code >= $D800) and (Code <= $DFFF)) then
    ErrorAt('not a Unicode scalar value', Start);
  S := S + Utf8Of(Code);
end;

{ a "double" or 'single' quoted scalar }
function TYamlReader.ReadQuoted(MinIndent: Integer; out Multi: Boolean): string;
var
  Q, C: Char;
  Open, Keep, Breaks: Integer;
  Escaped: Boolean;
begin
  Q := Peek;
  Open := FPos;
  Inc(FPos);
  Multi := False;
  Result := '';
  Keep := 0; { white space before this length is not trimmed }
  while True do
  begin
    if AtEnd then
      ErrorAt('unterminated string', Open);
    C := Peek;
    Escaped := (Q = '"') and (C = '\') and (Peek(1) = #10);
    if (C = #10) or Escaped then
    begin
      { folding: the white space around the break goes }
      if Escaped then
      begin
        Inc(FPos);
        Keep := Length(Result);
      end
      else
        while (Length(Result) > Keep) and (Result[Length(Result)] in [' ', #9]) do
          SetLength(Result, Length(Result) - 1);
      Breaks := 0;
      while Peek = #10 do
      begin
        NewLine;
        Inc(Breaks);
        if AtMarker then
          ErrorAt('unterminated string', Open);
        while Peek in [' ', #9] do
          Inc(FPos);
      end;
      Multi := True;
      if not AtEnd and (Indent < MinIndent) then
        Error('not indented enough');
      if Breaks > 1 then
        Result := Result + Repeated(#10, Breaks - 1)
      else if not Escaped then
        Result := Result + ' ';
      Keep := Length(Result);
    end
    else if C = Q then
    begin
      Inc(FPos);
      if (Q = '''') and (Peek = '''') then
      begin
        Result := Result + '''';
        Inc(FPos);
        continue;
      end;
      exit;
    end
    else if (Q = '"') and (C = '\') then
    begin
      ReadDoubleEscape(Result);
      Keep := Length(Result);
    end
    else
    begin
      if (C < ' ') and (C <> #9) then
        Error('control character');
      Result := Result + C;
      Inc(FPos);
    end;
  end;
end;

{ a | or > scalar of a node whose parent is at ParentIndent }
function TYamlReader.ReadBlockScalar(ParentIndent: Integer): string;
var
  Folded, More, PrevMore, Any: Boolean;
  Chomp: Char;
  Given, Block, Spaces, Empties, MaxEmpty, From, I, Len: Integer;
  Buf: array of Char;

  procedure Append(const S: string);
  var
    K: Integer;
  begin
    if Len + Length(S) > Length(Buf) then
      SetLength(Buf, (Len + Length(S)) * 2 + 64);
    for K := 1 to Length(S) do
      Buf[Len + K - 1] := S[K];
    Inc(Len, Length(S));
  end;

begin
  Folded := Peek = '>';
  Inc(FPos);
  Chomp := ' ';
  Given := 0;
  for I := 1 to 2 do
    if (Peek in ['+', '-']) and (Chomp = ' ') then
    begin
      Chomp := Peek;
      Inc(FPos);
    end
    else if (Peek in ['1'..'9']) and (Given = 0) then
    begin
      Given := Ord(Peek) - Ord('0');
      Inc(FPos);
    end;
  if not IsBlankAt(0) then
    Error('invalid block scalar header');
  while Peek in [' ', #9] do
    Inc(FPos);
  if Peek = '#' then
    while not (Peek in [#0, #10]) do
      Inc(FPos);
  if not (Peek in [#0, #10]) then
    Error('unexpected text after a block scalar header');
  if Peek = #10 then
    NewLine;

  { the indentation of its lines }
  if Given > 0 then
  begin
    if ParentIndent < 0 then
      Block := Given
    else
      Block := ParentIndent + Given;
  end
  else
  begin
    Block := -1;
    MaxEmpty := 0;
    I := FPos;
    while I <= FLen do
    begin
      Spaces := 0;
      while (I <= FLen) and (FText[I] = ' ') do
      begin
        Inc(I);
        Inc(Spaces);
      end;
      if (I <= FLen) and (FText[I] in [#10, #13]) then
      begin
        if Spaces > MaxEmpty then
          MaxEmpty := Spaces;
        if (FText[I] = #13) and (I < FLen) and (FText[I + 1] = #10) then
          Inc(I);
        Inc(I);
        continue;
      end;
      if I <= FLen then
      begin
        Block := Spaces;
        if (Spaces > ParentIndent) and (MaxEmpty > Spaces) then
          Error('an empty line is indented more than the first line');
      end
      else if Spaces > MaxEmpty then
        MaxEmpty := Spaces;
      break;
    end;
    if Block <= ParentIndent then
    begin
      Block := ParentIndent + 1;
      if MaxEmpty > Block then
        Block := MaxEmpty;
    end;
    if Block < 0 then
      Block := 0;
  end;

  Len := 0;
  Empties := 0;
  Any := False;
  PrevMore := False;
  while not AtEnd do
  begin
    From := FPos;
    Spaces := 0;
    while (Spaces < Block) and (Peek = ' ') do
    begin
      Inc(FPos);
      Inc(Spaces);
    end;
    if Peek = #10 then
    begin
      Inc(Empties);
      NewLine;
      continue;
    end;
    if AtEnd then
    begin
      { spaces at the end of the text: an empty line }
      if Spaces > 0 then
        Inc(Empties);
      break;
    end;
    if (Spaces < Block) or ((Block = 0) and AtMarker) then
    begin
      if Peek = #9 then
      begin
        I := FPos;
        while (I <= FLen) and (FText[I] in [' ', #9]) do
          Inc(I);
        if (I > FLen) or (FText[I] in [#10, #13]) or
           ((Spaces > ParentIndent) and (FText[I] <> '#')) then
          Error('a tab in the indentation');
      end;
      FPos := From;
      break;
    end;
    More := Peek in [' ', #9];
    if Any then
    begin
      { the break of the line before, and the empty lines }
      if Folded and not More and not PrevMore then
      begin
        if Empties = 0 then
          Append(' ')
        else
          Append(Repeated(#10, Empties));
      end
      else
        Append(Repeated(#10, Empties + 1));
    end
    else
      Append(Repeated(#10, Empties));
    Any := True;
    PrevMore := More;
    Empties := 0;
    From := FPos;
    while not (Peek in [#0, #10]) do
    begin
      if (Peek < ' ') and (Peek <> #9) then
        Error('control character');
      Inc(FPos);
    end;
    Append(Copy(FText, From, FPos - From));
    if Peek = #10 then
      NewLine
    else
    begin
      { no break at the end of the text }
      if Chomp <> '-' then
        Append(#10);
      Chomp := '.';
    end;
  end;
  case Chomp of
    ' ': if Any then Append(#10);
    '+':
      begin
        if Any then
          Append(#10);
        Append(Repeated(#10, Empties));
      end;
  end;
  SetLength(Result, Len);
  for I := 1 to Len do
    Result[I] := Buf[I - 1];
  { the next thing is at the start of a line }
  FBroke := True;
end;

{ --- block nodes --- }

{ The node after ---, '- ', '? ', ': ' or 'key:' (at the root: at the start),
  whose parent is indented ParentIndent. Compact: a block collection may
  start on the same line. SameSeq: a sequence may be indented like the
  parent (a mapping's value). }
procedure TYamlReader.BlockNode(ParentIndent: Integer; Compact, SameSeq: Boolean);
var
  Anchor, Tag, KeyAnchor, KeyTag, S: string;
  NewLined, Tabbed, Multi, JsonLike, IsKey: Boolean;
  Col, Where, First, PropLine, PropCol, I, SavePos, SaveLine: Integer;
  C: Char;
  Style: TYamlStyle;

  procedure Empty;
  begin
    EmitScalar(Anchor, Tag, '', ysPlain, Where);
  end;

  { is the next thing outside this node }
  function Outside: Boolean;
  begin
    Result := AtEnd or AtMarker or
              (NewLined and ((Indent < ParentIndent) or
               ((Indent = ParentIndent) and
                not (SameSeq and (Peek = '-') and IsBlankAt(1)))));
  end;

begin
  Inc(FDepth);
  if FDepth > FMaxDepth then
    Error('too deeply nested');
  Anchor := '';
  Tag := '';
  Where := FPos;
  SavePos := FPos;
  SaveLine := FLineStart;
  { at the start of a text the line counts as new }
  Skip;
  NewLined := FBroke;
  Tabbed := FTabbed;
  if Outside then
  begin
    Empty;
    Dec(FDepth);
    exit;
  end;
  PropLine := 0;
  PropCol := 0;
  KeyAnchor := '';
  KeyTag := '';
  { properties on lines of their own are the node's; those on its first
    line may be a first key's }
  while Peek in ['&', '!'] do
  begin
    PropLine := FLineStart;
    PropCol := Column;
    ParseProperties(KeyAnchor, KeyTag);
    if Peek in [#0, #10, '#'] then
    begin
      if ((Anchor <> '') and (KeyAnchor <> '')) or ((Tag <> '') and (KeyTag <> '')) then
        Error('a second anchor or tag');
      if KeyAnchor <> '' then
        Anchor := KeyAnchor;
      if KeyTag <> '' then
        Tag := KeyTag;
      KeyAnchor := '';
      KeyTag := '';
      PropLine := 0;
      Skip;
      NewLined := True;
      Tabbed := FTabbed;
      if Outside then
      begin
        Empty;
        Dec(FDepth);
        exit;
      end;
    end;
  end;

  C := Peek;
  Col := Column;
  if PropLine <> 0 then
    Col := PropCol;
  { a block collection starts a line, or follows '- ', '? ' or ': '; no tab
    may come before it }
  IsKey := (NewLined or Compact) and not Tabbed;

  if (C = '-') and IsBlankAt(1) then
  begin
    if not IsKey or (PropLine <> 0) then
      Error('a sequence cannot start here');
    BlockSequence(Column, Anchor, Tag, FPos);
  end
  else if IsBlankAt(1) and ((C = '?') or ((C = ':') and (PropLine = 0))) then
  begin
    if not IsKey or (PropLine <> 0) then
      Error('a mapping cannot start here');
    First := Emit(yeMappingStart);
    FEvents[First].Anchor := Anchor;
    FEvents[First].Tag := Tag;
    BlockMapping(Column);
  end
  else if (C = '|') or (C = '>') then
  begin
    if C = '|' then Style := ysLiteral else Style := ysFolded;
    if KeyAnchor <> '' then
      Anchor := KeyAnchor;
    if KeyTag <> '' then
      Tag := KeyTag;
    S := ReadBlockScalar(ParentIndent);
    EmitScalar(Anchor, Tag, S, Style, Where);
  end
  else
  begin
    { a scalar, a flow collection or an alias: perhaps a mapping's first key }
    First := FCount;
    Multi := False;
    JsonLike := False;
    I := FLineStart;
    if C = '*' then
    begin
      if (KeyAnchor <> '') or (KeyTag <> '') then
        Error('an alias cannot have an anchor or a tag');
      Inc(FPos);
      S := ReadName;
      I := Emit(yeAlias);
      FEvents[I].Anchor := S;
      I := FLineStart;
    end
    else if (C = '[') or (C = '{') then
    begin
      JsonLike := True;
      FlowCollection(ParentIndent + 1, KeyAnchor, KeyTag);
      Multi := FLineStart <> I;
    end
    else if (C = '"') or (C = '''') then
    begin
      JsonLike := True;
      if C = '"' then Style := ysDoubleQuoted else Style := ysSingleQuoted;
      S := ReadQuoted(ParentIndent + 1, Multi);
      EmitScalar(KeyAnchor, KeyTag, S, Style, Where);
    end
    else if PlainStart(False) then
    begin
      S := ReadPlain(ParentIndent + 1, False, Multi);
      EmitScalar(KeyAnchor, KeyTag, S, ysPlain, Where);
    end
    else if (C = #0) or (C = #10) or (C = '#') or (C = ':') then
      EmitScalar(KeyAnchor, KeyTag, '', ysPlain, Where)
    else
      Error('unexpected character');
    SavePos := FPos;
    while Peek in [' ', #9] do
      Inc(FPos);
    if (Peek = ':') and (IsBlankAt(1) or JsonLike) then
    begin
      if not IsKey then
        Error('a mapping cannot start here');
      if Multi then
        Error('a key must be on one line');
      I := EmitAt(First, yeMappingStart, FEvents[First].Pos);
      FEvents[I].Anchor := Anchor;
      FEvents[I].Tag := Tag;
      Inc(FPos);
      MappingValue(Col);
      BlockMapping(-Col - 1);
    end
    else
    begin
      FPos := SavePos;
      { not a key: the properties are all this node's }
      if ((Anchor <> '') and (KeyAnchor <> '')) or ((Tag <> '') and (KeyTag <> '')) then
        Error('a second anchor or tag');
      if (C = '*') and ((Anchor <> '') or (Tag <> '')) then
        Error('an alias cannot have an anchor or a tag');
      if Anchor <> '' then
        FEvents[First].Anchor := Anchor;
      if Tag <> '' then
        FEvents[First].Tag := Tag;
    end;
  end;
  Dec(FDepth);
end;

procedure TYamlReader.BlockSequence(Col: Integer; const Anchor, Tag: string;
                                    Where: Integer);
var
  I: Integer;
begin
  I := EmitAt(FCount, yeSequenceStart, Where);
  FEvents[I].Anchor := Anchor;
  FEvents[I].Tag := Tag;
  while True do
  begin
    Inc(FPos); { - }
    BlockNode(Col, True, False);
    Skip;
    if AtEnd or AtMarker then
      break;
    if not FBroke then
      Error('unexpected text');
    if Indent < Col then
      break;
    if (Column = Col) and (Peek = '-') and IsBlankAt(1) and not FTabbed then
      continue;
    if Column = Col then
      break; { (the mapping this sequence is a value of goes on) }
    Error('wrong indentation');
  end;
  Emit(yeSequenceEnd);
end;

{ the ':' has been read }
procedure TYamlReader.MappingValue(Col: Integer);
begin
  BlockNode(Col, False, True);
end;

{ The entries of a mapping at column Col, to its end. The mapping's start has
  been emitted; when Col is negative, so has its first entry, at -Col - 1. }
procedure TYamlReader.BlockMapping(Col: Integer);
var
  Anchor, Tag, S: string;
  First, Multi, JsonLike: Boolean;
  Where, I: Integer;
  C: Char;
  Style: TYamlStyle;
begin
  First := Col >= 0;
  if Col < 0 then
    Col := -Col - 1;
  while True do
  begin
    if not First then
    begin
      Skip;
      if AtEnd or AtMarker then
        break;
      if not FBroke then
        Error('unexpected text');
      if Indent < Col then
        break;
      if (Column <> Col) or FTabbed then
        Error('wrong indentation');
    end;
    First := False;
    if (Peek = '?') and IsBlankAt(1) then
    begin
      Inc(FPos);
      BlockNode(Col, True, True);
      Skip;
      if not AtEnd and (Column = Col) and (Peek = ':') and IsBlankAt(1) then
      begin
        Inc(FPos);
        BlockNode(Col, True, True);
      end
      else
      begin
        EmitScalar('', '', '', ysPlain, FPos);
      end;
      continue;
    end;
    { an implicit key: on one line }
    Anchor := '';
    Tag := '';
    Where := FPos;
    ParseProperties(Anchor, Tag);
    C := Peek;
    Multi := False;
    JsonLike := False;
    I := FLineStart;
    if (C = ':') and IsBlankAt(1) then
      EmitScalar(Anchor, Tag, '', ysPlain, Where)
    else if C = '*' then
    begin
      if (Anchor <> '') or (Tag <> '') then
        Error('an alias cannot have an anchor or a tag');
      Inc(FPos);
      S := ReadName;
      I := Emit(yeAlias);
      FEvents[I].Anchor := S;
    end
    else if (C = '[') or (C = '{') then
    begin
      JsonLike := True;
      FlowCollection(Col + 1, Anchor, Tag);
      Multi := FLineStart <> I;
    end
    else if (C = '"') or (C = '''') then
    begin
      JsonLike := True;
      if C = '"' then Style := ysDoubleQuoted else Style := ysSingleQuoted;
      S := ReadQuoted(Col + 1, Multi);
      EmitScalar(Anchor, Tag, S, Style, Where);
    end
    else if PlainStart(False) then
    begin
      S := ReadPlain(Col + 1, False, Multi);
      EmitScalar(Anchor, Tag, S, ysPlain, Where);
    end
    else
      Error('expected a key');
    while Peek in [' ', #9] do
      Inc(FPos);
    if (Peek <> ':') or not (IsBlankAt(1) or JsonLike) then
      Error('expected '':''');
    if Multi then
      Error('a key must be on one line');
    Inc(FPos);
    MappingValue(Col);
  end;
  Emit(yeMappingEnd);
end;

{ --- flow nodes --- }

{ a node inside [ ] or braces, or nothing }
procedure TYamlReader.FlowNode(MinIndent: Integer);
var
  Anchor, Tag, S: string;
  Multi: Boolean;
  Where, I: Integer;
  C: Char;
  Style: TYamlStyle;
begin
  Anchor := '';
  Tag := '';
  Where := FPos;
  while Peek in ['&', '!'] do
  begin
    ParseProperties(Anchor, Tag);
    SkipFlow(MinIndent);
  end;
  C := Peek;
  if C = '*' then
  begin
    if (Anchor <> '') or (Tag <> '') then
      Error('an alias cannot have an anchor or a tag');
    Inc(FPos);
    S := ReadName;
    I := Emit(yeAlias);
    FEvents[I].Anchor := S;
  end
  else if (C = '[') or (C = '{') then
    FlowCollection(MinIndent, Anchor, Tag)
  else if (C = '"') or (C = '''') then
  begin
    if C = '"' then Style := ysDoubleQuoted else Style := ysSingleQuoted;
    S := ReadQuoted(MinIndent, Multi);
    EmitScalar(Anchor, Tag, S, Style, Where);
  end
  else if PlainStart(True) then
  begin
    S := ReadPlain(MinIndent, True, Multi);
    EmitScalar(Anchor, Tag, S, ysPlain, Where);
  end
  else if (Anchor <> '') or (Tag <> '') or (C = ':') then
    EmitScalar(Anchor, Tag, '', ysPlain, Where)
  else
    Error('unexpected character in a flow collection');
end;

{ key: value in a flow mapping (or a sequence's single pair) }
procedure TYamlReader.FlowPair(MinIndent: Integer);
var
  JsonLike: Boolean;
begin
  if (Peek = '?') and (IsBlankAt(1) or IsFlowIndicator(Peek(1))) then
  begin
    Inc(FPos);
    SkipFlow(MinIndent);
    if (Peek = ',') or (Peek = '}') or (Peek = ']') then
    begin
      EmitScalar('', '', '', ysPlain, FPos);
      EmitScalar('', '', '', ysPlain, FPos);
      exit;
    end;
  end;
  JsonLike := Peek in ['"', '''', '[', '{'];
  if (Peek = ':') and (IsBlankAt(1) or IsFlowIndicator(Peek(1))) then
    EmitScalar('', '', '', ysPlain, FPos)
  else
  begin
    FlowNode(MinIndent);
    SkipFlow(MinIndent);
  end;
  if (Peek = ':') and (JsonLike or IsBlankAt(1) or IsFlowIndicator(Peek(1))) then
  begin
    Inc(FPos);
    SkipFlow(MinIndent);
    if (Peek = ',') or (Peek = '}') or (Peek = ']') then
      EmitScalar('', '', '', ysPlain, FPos)
    else
      FlowNode(MinIndent);
  end
  else
    EmitScalar('', '', '', ysPlain, FPos);
end;

procedure TYamlReader.FlowCollection(MinIndent: Integer; const Anchor, Tag: string);
var
  IsMap, JsonLike, IsPair: Boolean;
  I, First, Line: Integer;
  Close: Char;
begin
  Inc(FDepth);
  if FDepth > FMaxDepth then
    Error('too deeply nested');
  IsMap := Peek = '{';
  if IsMap then
  begin
    Close := '}';
    I := Emit(yeMappingStart);
  end
  else
  begin
    Close := ']';
    I := Emit(yeSequenceStart);
  end;
  FEvents[I].Anchor := Anchor;
  FEvents[I].Tag := Tag;
  FEvents[I].Flow := True;
  Inc(FPos);
  SkipFlow(MinIndent);
  while Peek <> Close do
  begin
    if AtEnd then
      Error('unterminated flow collection');
    if IsMap then
      FlowPair(MinIndent)
    else
    begin
      { an element, or a single pair: [a: 1] }
      First := FCount;
      Line := FLineStart;
      JsonLike := Peek in ['"', '''', '[', '{'];
      IsPair := ((Peek = '?') and (IsBlankAt(1) or IsFlowIndicator(Peek(1)))) or
                ((Peek = ':') and (IsBlankAt(1) or IsFlowIndicator(Peek(1))));
      if IsPair then
      begin
        I := Emit(yeMappingStart);
        FEvents[I].Flow := True;
        FlowPair(MinIndent);
        Emit(yeMappingEnd);
      end
      else
      begin
        FlowNode(MinIndent);
        while Peek in [' ', #9] do
          Inc(FPos);
        if (Peek = ':') and (JsonLike or IsBlankAt(1) or IsFlowIndicator(Peek(1))) then
        begin
          if FLineStart <> Line then
            Error('a key must be on one line');
          I := EmitAt(First, yeMappingStart, FEvents[First].Pos);
          FEvents[I].Flow := True;
          Inc(FPos);
          SkipFlow(MinIndent);
          if (Peek = ',') or (Peek = ']') then
            EmitScalar('', '', '', ysPlain, FPos)
          else
            FlowNode(MinIndent);
          Emit(yeMappingEnd);
        end;
      end;
    end;
    SkipFlow(MinIndent);
    if Peek = ',' then
    begin
      Inc(FPos);
      SkipFlow(MinIndent);
      if Peek = ',' then
        Error('unexpected '',''');
    end
    else if Peek <> Close then
      Error('expected '','' or ''' + Close + '''');
  end;
  Inc(FPos);
  if IsMap then
    Emit(yeMappingEnd)
  else
    Emit(yeSequenceEnd);
  Dec(FDepth);
end;

{ --- TYamlNode --- }

function HashOf(const S: string): Integer;
var
  I: Integer;
  H: QWord;
begin
  H := 2166136261;
  for I := 1 to Length(S) do
    H := ((H xor Ord(S[I])) * 16777619) and $FFFFFFFF;
  Result := Integer(H and $7FFFFFFF);
end;

{ a key V['name'] finds: a scalar with that text }
function IsNamed(N: TYamlNode): Boolean; inline;
begin
  Result := not (N.Kind in [ykSequence, ykMapping]);
end;

procedure TYamlNode.Reindex;
var
  I, Size, P: Integer;
begin
  Size := 32;
  while Size < Count * 4 do
    Size := Size * 2;
  SetLength(Slots, 0);
  SetLength(Slots, Size);
  for I := 0 to Count - 1 do
    if IsNamed(Keys[I]) then
    begin
      P := HashOf(Keys[I].Str) and (Size - 1);
      while Slots[P] <> 0 do
        P := (P + 1) and (Size - 1);
      Slots[P] := I + 1;
    end;
end;

function TYamlNode.Find(const Name: string): Integer;
var
  I, P: Integer;
begin
  if Length(Slots) > 0 then
  begin
    P := HashOf(Name) and (Length(Slots) - 1);
    while Slots[P] <> 0 do
    begin
      if Keys[Slots[P] - 1].Str = Name then
        exit(Slots[P] - 1);
      P := (P + 1) and (Length(Slots) - 1);
    end;
    exit(-1);
  end;
  for I := 0 to Count - 1 do
    if IsNamed(Keys[I]) and (Keys[I].Str = Name) then
      exit(I);
  Result := -1;
end;

function TYamlNode.HasStringKey(const Name: string): Boolean;
var
  I, P: Integer;
begin
  { as Find, but past a key of another kind with the same text }
  if Length(Slots) > 0 then
  begin
    P := HashOf(Name) and (Length(Slots) - 1);
    while Slots[P] <> 0 do
    begin
      if (Keys[Slots[P] - 1].Kind = ykString) and (Keys[Slots[P] - 1].Str = Name) then
        exit(True);
      P := (P + 1) and (Length(Slots) - 1);
    end;
    exit(False);
  end;
  for I := 0 to Count - 1 do
    if (Keys[I].Kind = ykString) and (Keys[I].Str = Name) then
      exit(True);
  Result := False;
end;

{ (no member is nil: what walks a tree relies on it) }
procedure TYamlNode.Append(Key, Item: TYamlNode);
  requires (Item <> nil) and ((Kind = ykMapping) implies (Key <> nil));
var
  P: Integer;
begin
  if Count >= Length(Items) then
  begin
    SetLength(Items, Count * 2 + 4);
    if Kind = ykMapping then
      SetLength(Keys, Count * 2 + 4);
  end;
  Items[Count] := Item;
  if Kind = ykMapping then
    Keys[Count] := Key;
  Inc(Count);
  if (Kind <> ykMapping) or (Count <= 8) then
    exit;
  if Count * 2 > Length(Slots) then
    Reindex
  else if IsNamed(Key) then
  begin
    P := HashOf(Key.Str) and (Length(Slots) - 1);
    while Slots[P] <> 0 do
      P := (P + 1) and (Length(Slots) - 1);
    Slots[P] := Count;
  end;
end;

procedure TYamlNode.Delete(Index: Integer);
var
  I: Integer;
begin
  for I := Index to Count - 2 do
  begin
    Items[I] := Items[I + 1];
    if Kind = ykMapping then
      Keys[I] := Keys[I + 1];
  end;
  Dec(Count);
  Items[Count] := nil;
  if Length(Slots) > 0 then
    Reindex;
end;

{ --- the core schema --- }

function AllOf(const S: string; From: Integer; Base: Integer): Boolean;
var
  I, D: Integer;
begin
  if From > Length(S) then
    exit(False);
  for I := From to Length(S) do
  begin
    case S[I] of
      '0'..'9': D := Ord(S[I]) - Ord('0');
      'a'..'f': D := Ord(S[I]) - Ord('a') + 10;
      'A'..'F': D := Ord(S[I]) - Ord('A') + 10;
    else
      D := 99;
    end;
    if D >= Base then
      exit(False);
  end;
  Result := True;
end;

{ [-+]?(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?, as a JSON number in
  Clean }
function FloatForm(const S: string; out Clean: string): Boolean;
var
  I, N, Digits: Integer;
  Frac: string;

  function Run: string;
  var
    From: Integer;
  begin
    From := I;
    while (I <= N) and (S[I] in ['0'..'9']) do
      Inc(I);
    Result := Copy(S, From, I - From);
  end;

var
  Whole: string;
begin
  Result := False;
  Clean := '';
  N := Length(S);
  I := 1;
  if (I <= N) and (S[I] in ['-', '+']) then
  begin
    if S[I] = '-' then
      Clean := '-';
    Inc(I);
  end;
  Whole := Run;
  Frac := '';
  Digits := Length(Whole);
  if (I <= N) and (S[I] = '.') then
  begin
    Inc(I);
    Frac := Run;
    Inc(Digits, Length(Frac));
  end;
  if Digits = 0 then
    exit;
  while (Length(Whole) > 1) and (Whole[1] = '0') do
    Whole := Copy(Whole, 2, Length(Whole));
  if Whole = '' then
    Whole := '0';
  Clean := Clean + Whole;
  if Frac <> '' then
    Clean := Clean + '.' + Frac;
  if (I <= N) and (S[I] in ['e', 'E']) then
  begin
    Inc(I);
    Clean := Clean + 'e';
    if (I <= N) and (S[I] in ['-', '+']) then
    begin
      Clean := Clean + S[I];
      Inc(I);
    end;
    Frac := Run;
    if Frac = '' then
      exit;
    Clean := Clean + Frac;
  end;
  Result := I > N;
end;

{ Sets N's kind and value from a plain scalar's text; false for an integer or
  float out of range. }
function Resolve(N: TYamlNode; const S: string): Boolean;
var
  I, Base, From: Integer;
  Acc: QWord;
  Neg: Boolean;
  Clean: string;
  R: TJsonReader;
  D: Integer;
begin
  Result := True;
  N.Kind := ykString;
  if (S = '') or (S = '~') or (S = 'null') or (S = 'Null') or (S = 'NULL') then
    N.Kind := ykNull
  else if (S = 'true') or (S = 'True') or (S = 'TRUE') then
  begin
    N.Kind := ykBoolean;
    N.Bool := True;
  end
  else if (S = 'false') or (S = 'False') or (S = 'FALSE') then
  begin
    N.Kind := ykBoolean;
    N.Bool := False;
  end
  else if S[1] in ['0'..'9', '-', '+', '.'] then
  begin
    Neg := S[1] = '-';
    From := 1;
    if S[1] in ['-', '+'] then
      From := 2;
    Base := 0;
    if (Length(S) > 2) and (S[1] = '0') and (S[2] = 'x') and AllOf(S, 3, 16) then
    begin
      Base := 16;
      From := 3;
    end
    else if (Length(S) > 2) and (S[1] = '0') and (S[2] = 'o') and AllOf(S, 3, 8) then
    begin
      Base := 8;
      From := 3;
    end
    else if AllOf(S, From, 10) then
      Base := 10;
    if Base > 0 then
    begin
      Acc := 0;
      for I := From to Length(S) do
      begin
        case S[I] of
          '0'..'9': D := Ord(S[I]) - Ord('0');
          'a'..'f': D := Ord(S[I]) - Ord('a') + 10;
        else
          D := Ord(S[I]) - Ord('A') + 10;
        end;
        if Acc > (QWord($8000000000000000) - QWord(D)) div QWord(Base) then
          exit(False);
        Acc := Acc * QWord(Base) + QWord(D);
      end;
      if not Neg and (Acc > QWord(High(Int64))) then
        exit(False);
      N.Kind := ykInteger;
      if not Neg then
        N.Int := Int64(Acc)
      else if Acc = QWord($8000000000000000) then
        N.Int := Low(Int64)
      else
        N.Int := -Int64(Acc);
    end
    else if (Copy(S, From, 5) = '.inf') or (Copy(S, From, 5) = '.Inf') or
            (Copy(S, From, 5) = '.INF') then
    begin
      N.Kind := ykFloat;
      N.Dbl := BitsToDouble(QWord($7FF0000000000000));
      if Neg then
        N.Dbl := -N.Dbl;
    end
    else if (S = '.nan') or (S = '.NaN') or (S = '.NAN') then
    begin
      N.Kind := ykFloat;
      N.Dbl := BitsToDouble(QWord($7FF8000000000000));
    end
    else if FloatForm(S, Clean) then
    begin
      R := TJsonReader.Create(Clean);
      try
        try
          R.Read;
          N.Dbl := R.AsDouble;
          N.Kind := ykFloat;
        except
          on EJsonError do
            Result := False;
        end;
      finally
        R.Free;
      end;
    end;
  end;
end;

{ --- TYamlDocument --- }

constructor TYamlDocument.Create;
begin
  FRoot := NewNode(ykNull);
end;

destructor TYamlDocument.Destroy;
begin
  FreeNodes;
  inherited Destroy;
end;

procedure TYamlDocument.FreeNodes;
var
  I: Integer;
begin
  for I := 0 to FUsed - 1 do
  begin
    FNodes[I].Free;
    FNodes[I] := nil;
  end;
  FUsed := 0;
  FAnchors := 0;
end;

function TYamlDocument.NewNode(K: TYamlKind): TYamlNode;
begin
  Result := TYamlNode.Create;
  Result.Kind := K;
  if FUsed >= Length(FNodes) then
    SetLength(FNodes, FUsed * 2 + 16);
  FNodes[FUsed] := Result;
  Inc(FUsed);
end;

function TYamlDocument.Handle(N: TYamlNode): TYamlValue;
begin
  Result.FNode := N;
  Result.FDoc := Self;
end;

{ a deep copy of a node of any document (shared parts become separate) }
function TYamlDocument.Clone(Source: TYamlNode): TYamlNode;
var
  I, N: Integer;
  Key, Item: TYamlNode;
begin
  if FUsed > 10000000 then
    YamlError('too many values (aliases of aliases?)');
  Result := NewNode(Source.Kind);
  Result.Str := Source.Str;
  Result.Tag := Source.Tag;
  Result.Int := Source.Int;
  Result.Dbl := Source.Dbl;
  Result.Bool := Source.Bool;
  N := Source.Count; { (Source may be what Result goes into) }
  for I := 0 to N - 1 do
  begin
    Key := nil;
    if Source.Kind = ykMapping then
      Key := Clone(Source.Keys[I]);
    Item := Clone(Source.Items[I]);
    Result.Append(Key, Item);
  end;
end;

{ the node whose first event the reader is at }
function TYamlDocument.Build(R: TYamlReader): TYamlNode;
var
  E: TYamlEvent;
  N, Key, Item: TYamlNode;
  I, At: Integer;
  Short: string;
  { the keys so far that are not strings, by kind and value }
  Seen: TYamlNode;

  procedure Named;
  begin
    if E.Anchor = '' then
      exit;
    if FAnchors >= Length(FAnchorNames) then
    begin
      SetLength(FAnchorNames, FAnchors * 2 + 8);
      SetLength(FAnchorNodes, FAnchors * 2 + 8);
    end;
    FAnchorNames[FAnchors] := E.Anchor;
    FAnchorNodes[FAnchors] := N;
    Inc(FAnchors);
  end;

  { two keys of one kind and value are the same key (not for strings) }
  function Identity(K: TYamlNode): string;
  begin
    case K.Kind of
      ykNull: Result := 'n';
      ykBoolean: if K.Bool then Result := 'bt' else Result := 'bf';
      ykInteger: Result := 'i' + IntToStr(K.Int);
    else
      Result := 'f' + JsonFloat(K.Dbl);
    end;
  end;

begin
  E := R.Event;
  case E.Kind of
    yeAlias:
      begin
        I := FAnchors - 1;
        while (I >= 0) and (FAnchorNames[I] <> E.Anchor) do
          Dec(I);
        if I < 0 then
          R.ErrorAt('unknown anchor ' + E.Anchor, E.Pos);
        N := FAnchorNodes[I];
        if N.Open then
          R.ErrorAt('an alias inside its own anchor ' + E.Anchor, E.Pos);
      end;
    yeScalar:
      begin
        N := NewNode(ykString);
        N.Str := E.Value;
        Short := '';
        if Copy(E.Tag, 1, Length(CoreTag)) = CoreTag then
          Short := Copy(E.Tag, Length(CoreTag) + 1, Length(E.Tag));
        if (E.Tag = '') and (E.Style = ysPlain) then
        begin
          if not Resolve(N, E.Value) then
            R.ErrorAt('number out of range', E.Pos);
        end
        else if (Short = 'int') or (Short = 'float') or (Short = 'bool') or
                (Short = 'null') then
        begin
          if not Resolve(N, E.Value) then
            R.ErrorAt('number out of range', E.Pos);
          if (Short = 'float') and (N.Kind = ykInteger) then
          begin
            N.Kind := ykFloat;
            N.Dbl := N.Int;
          end;
          if ((Short = 'int') and (N.Kind <> ykInteger)) or
             ((Short = 'float') and (N.Kind <> ykFloat)) or
             ((Short = 'bool') and (N.Kind <> ykBoolean)) or
             ((Short = 'null') and (N.Kind <> ykNull)) then
            R.ErrorAt('not a valid !!' + Short, E.Pos);
        end
        else if (E.Tag <> '!') and (Short <> 'str') then
          N.Tag := E.Tag;
        Named;
      end;
    yeSequenceStart, yeMappingStart:
      begin
        if E.Kind = yeMappingStart then
          N := NewNode(ykMapping)
        else
          N := NewNode(ykSequence);
        if (E.Tag <> '') and (E.Tag <> '!') and
           not ((E.Kind = yeMappingStart) and (E.Tag = CoreTag + 'map')) and
           not ((E.Kind = yeSequenceStart) and (E.Tag = CoreTag + 'seq')) then
          N.Tag := E.Tag;
        N.Open := True;
        Named;
        Seen := nil;
        while R.Read and not (R.Kind in [yeSequenceEnd, yeMappingEnd]) do
        begin
          if N.Kind = ykSequence then
          begin
            Item := Build(R);
            N.Append(nil, Item);
            continue;
          end;
          At := R.Event.Pos;
          Key := Build(R);
          { 1 and 0x1 are one key; 1 and '1' are two }
          if Key.Kind = ykString then
          begin
            { (the mapping's own lookup: nothing to build) }
            if N.HasStringKey(Key.Str) then
              R.ErrorAt('duplicate key ' + Key.Str, At);
          end
          else if IsNamed(Key) then
          begin
            if Seen = nil then
              Seen := NewNode(ykMapping);
            Item := NewNode(ykString);
            Item.Str := Identity(Key);
            if Seen.Find(Item.Str) >= 0 then
              R.ErrorAt('duplicate key ' + Key.Str, At);
            Seen.Append(Item, Item);
          end;
          R.Read;
          Item := Build(R);
          N.Append(Key, Item);
        end;
        N.Open := False;
      end;
  else
    R.ErrorAt('unexpected event', E.Pos);
    N := nil;
  end;
  Result := N;
end;

procedure TYamlDocument.Load(const Text: string);
var
  R: TYamlReader;
begin
  FreeNodes;
  FRoot := NewNode(ykNull);
  R := TYamlReader.Create(Text);
  try
    R.Read; { the stream }
    R.Read;
    if R.Kind <> yeDocumentStart then
      exit; { an empty text is null }
    R.Read;
    FRoot := Build(R);
    R.Read; { the document's end }
    R.Read;
    if R.Kind = yeDocumentStart then
      R.ErrorAt('more than one document: use YamlParseAll', R.Event.Pos);
  finally
    R.Free;
  end;
end;

function TYamlDocument.Root: TYamlValue;
begin
  Result := Handle(FRoot);
end;

procedure TYamlDocument.SetRoot(const V: TYamlValue);
begin
  if V.FNode = nil then
    YamlError('the value is not there');
  FRoot := Clone(V.FNode);
end;

function TYamlDocument.RootMapping: TYamlValue;
begin
  FRoot := NewNode(ykMapping);
  Result := Handle(FRoot);
end;

function TYamlDocument.RootSequence: TYamlValue;
begin
  FRoot := NewNode(ykSequence);
  Result := Handle(FRoot);
end;

function TYamlDocument.ToYaml: string;
begin
  Result := Root.ToYaml;
end;

function YamlParse(const Text: string): TYamlDocument;
var
  D: TYamlDocument;
begin
  D := TYamlDocument.Create;
  try
    D.Load(Text);
  except
    D.Free;
    raise;
  end;
  Result := D;
end;

function YamlParseAll(const Text: string): TYamlDocuments;
var
  R: TYamlReader;
  D: TYamlDocument;
  N, I: Integer;
begin
  SetLength(Result, 0);
  N := 0;
  R := TYamlReader.Create(Text);
  try
    try
      while R.Read do
        if R.Kind = yeDocumentStart then
        begin
          D := TYamlDocument.Create;
          SetLength(Result, N + 1);
          Result[N] := D;
          Inc(N);
          R.Read;
          D.FRoot := D.Build(R);
        end;
    except
      for I := 0 to N - 1 do
        Result[I].Free;
      SetLength(Result, 0);
      raise;
    end;
  finally
    R.Free;
  end;
end;

function YamlValid(const Text: string): Boolean;
var
  Docs: TYamlDocuments;
  I: Integer;
begin
  try
    Docs := YamlParseAll(Text);
    for I := 0 to High(Docs) do
      Docs[I].Free;
    Result := True;
  except
    on EYamlError do
      Result := False;
  end;
end;

{ --- TYamlKey, TYamlValue --- }

class operator TYamlKey.:=(const S: string): TYamlKey;
begin
  Result.Name := S;
  Result.Index := -1;
end;

class operator TYamlKey.:=(I: Integer): TYamlKey;
begin
  Result.Name := '';
  Result.Index := I;
end;

function TYamlValue.Exists: Boolean;
begin
  Result := FNode <> nil;
end;

function TYamlValue.Kind: TYamlKind;
begin
  if FNode = nil then
    YamlError('the value is not there');
  Result := FNode.Kind;
end;

function TYamlValue.IsNull: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = ykNull);
end;

function TYamlValue.IsBoolean: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = ykBoolean);
end;

function TYamlValue.IsInteger: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = ykInteger);
end;

function TYamlValue.IsFloat: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = ykFloat);
end;

function TYamlValue.IsString: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = ykString);
end;

function TYamlValue.IsSequence: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = ykSequence);
end;

function TYamlValue.IsMapping: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = ykMapping);
end;

procedure TYamlValue.Need(K: TYamlKind);
begin
  if FNode = nil then
    YamlError('expected ' + YamlKindName(K) + ', but the value is not there');
  if FNode.Kind <> K then
    YamlError('expected ' + YamlKindName(K) + ', found ' + YamlKindName(FNode.Kind));
end;

function TYamlValue.AsString: string;
begin
  Need(ykString);
  Result := FNode.Str;
end;

function TYamlValue.AsInt64: Int64;
begin
  Need(ykInteger);
  Result := FNode.Int;
end;

function TYamlValue.AsDouble: Double;
begin
  if IsInteger then
    exit(FNode.Int);
  Need(ykFloat);
  Result := FNode.Dbl;
end;

function TYamlValue.AsBoolean: Boolean;
begin
  Need(ykBoolean);
  Result := FNode.Bool;
end;

function TYamlValue.AsText: string;
begin
  if FNode = nil then
    YamlError('the value is not there');
  if FNode.Kind in [ykSequence, ykMapping] then
    YamlError('expected a scalar, found ' + YamlKindName(FNode.Kind));
  Result := FNode.Str;
end;

function TYamlValue.AsStringDef(const Default: string): string;
begin
  if IsString then Result := FNode.Str else Result := Default;
end;

function TYamlValue.AsInt64Def(Default: Int64): Int64;
begin
  if IsInteger then Result := FNode.Int else Result := Default;
end;

function TYamlValue.AsDoubleDef(Default: Double): Double;
begin
  if IsFloat or IsInteger then Result := AsDouble else Result := Default;
end;

function TYamlValue.AsBooleanDef(Default: Boolean): Boolean;
begin
  if IsBoolean then Result := FNode.Bool else Result := Default;
end;

function TYamlValue.Tag: string;
begin
  if FNode = nil then Result := '' else Result := FNode.Tag;
end;

function TYamlValue.Count: Integer;
begin
  if FNode = nil then Result := 0 else Result := FNode.Count;
end;

function TYamlValue.Get(const Name: string): TYamlValue;
var
  At: Integer;
begin
  Result.FNode := nil;
  Result.FDoc := FDoc;
  if not IsMapping then
    exit;
  At := FNode.Find(Name);
  if At >= 0 then
    Result.FNode := FNode.Items[At];
end;

function TYamlValue.TryGet(const Name: string; out V: TYamlValue): Boolean;
begin
  V := Get(Name);
  Result := V.Exists;
end;

function TYamlValue.Has(const Name: string): Boolean;
begin
  Result := Get(Name).Exists;
end;

function TYamlValue.At(I: Integer): TYamlValue;
begin
  Result.FNode := nil;
  Result.FDoc := FDoc;
  if (FNode <> nil) and (I >= 0) and (I < FNode.Count) then
    Result.FNode := FNode.Items[I];
end;

function TYamlValue.KeyAt(I: Integer): TYamlValue;
begin
  Need(ykMapping);
  if (I < 0) or (I >= FNode.Count) then
    YamlError('no member ' + IntToStr(I));
  Result.FDoc := FDoc;
  Result.FNode := FNode.Keys[I];
end;

function TYamlValue.GetItem(const K: TYamlKey): TYamlValue;
begin
  if K.Index < 0 then
    Result := Get(K.Name)
  else
    Result := At(K.Index);
end;

function TYamlValue.Path(const Dotted: string): TYamlValue;
var
  From, I, Index: Integer;
  Part: string;
begin
  Result := Self;
  if Dotted = '' then
    exit;
  From := 1;
  for I := 1 to Length(Dotted) + 1 do
    if (I > Length(Dotted)) or (Dotted[I] = '.') then
    begin
      Part := Copy(Dotted, From, I - From);
      From := I + 1;
      if Result.IsSequence then
      begin
        if not TryStrToInt(Part, Index) then
          Index := -1;
        Result := Result.At(Index);
      end
      else
        Result := Result.Get(Part);
    end;
end;

function TYamlValue.NewChild(K: TYamlKind): TYamlNode;
begin
  if FDoc = nil then
    YamlError('the value is not there');
  Result := FDoc.NewNode(K);
end;

function TYamlValue.StringNode(const S: string): TYamlNode;
begin
  Result := NewChild(ykString);
  Result.Str := S;
end;

function TYamlValue.IntNode(I: Int64): TYamlNode;
begin
  Result := NewChild(ykInteger);
  Result.Int := I;
  Result.Str := IntToStr(I);
end;

function TYamlValue.FloatNode(D: Double): TYamlNode;
begin
  Result := NewChild(ykFloat);
  Result.Dbl := D;
  Result.Str := YamlFloat(D);
end;

function TYamlValue.BoolNode(B: Boolean): TYamlNode;
begin
  Result := NewChild(ykBoolean);
  Result.Bool := B;
  if B then Result.Str := 'true' else Result.Str := 'false';
end;

procedure TYamlValue.Slot(const Name: string; N: TYamlNode);
var
  At: Integer;
begin
  Need(ykMapping);
  At := FNode.Find(Name);
  if At >= 0 then
    FNode.Items[At] := N
  else
    FNode.Append(StringNode(Name), N);
end;

procedure TYamlValue.Push(N: TYamlNode);
begin
  Need(ykSequence);
  FNode.Append(nil, N);
end;

procedure TYamlValue.Put(const Name: string; const S: string);
begin
  Slot(Name, StringNode(S));
end;

procedure TYamlValue.Put(const Name: string; I: Int64);
begin
  Slot(Name, IntNode(I));
end;

procedure TYamlValue.Put(const Name: string; D: Double);
begin
  Slot(Name, FloatNode(D));
end;

procedure TYamlValue.Put(const Name: string; B: Boolean);
begin
  Slot(Name, BoolNode(B));
end;

procedure TYamlValue.Put(const Name: string; const V: TYamlValue);
begin
  Need(ykMapping);
  if V.FNode = nil then
    YamlError('the value to put is not there');
  Slot(Name, FDoc.Clone(V.FNode));
end;

procedure TYamlValue.PutNull(const Name: string);
begin
  Slot(Name, NewChild(ykNull));
end;

function TYamlValue.PutMapping(const Name: string): TYamlValue;
var
  N: TYamlNode;
begin
  N := NewChild(ykMapping);
  Slot(Name, N);
  Result := FDoc.Handle(N);
end;

function TYamlValue.PutSequence(const Name: string): TYamlValue;
var
  N: TYamlNode;
begin
  N := NewChild(ykSequence);
  Slot(Name, N);
  Result := FDoc.Handle(N);
end;

procedure TYamlValue.Add(const S: string);
begin
  Push(StringNode(S));
end;

procedure TYamlValue.Add(I: Int64);
begin
  Push(IntNode(I));
end;

procedure TYamlValue.Add(D: Double);
begin
  Push(FloatNode(D));
end;

procedure TYamlValue.Add(B: Boolean);
begin
  Push(BoolNode(B));
end;

procedure TYamlValue.Add(const V: TYamlValue);
begin
  Need(ykSequence);
  if V.FNode = nil then
    YamlError('the value to add is not there');
  Push(FDoc.Clone(V.FNode));
end;

procedure TYamlValue.AddNull;
begin
  Push(NewChild(ykNull));
end;

function TYamlValue.AddMapping: TYamlValue;
var
  N: TYamlNode;
begin
  N := NewChild(ykMapping);
  Push(N);
  Result := FDoc.Handle(N);
end;

function TYamlValue.AddSequence: TYamlValue;
var
  N: TYamlNode;
begin
  N := NewChild(ykSequence);
  Push(N);
  Result := FDoc.Handle(N);
end;

function TYamlValue.Delete(const Name: string): Boolean;
var
  At: Integer;
begin
  Need(ykMapping);
  At := FNode.Find(Name);
  Result := At >= 0;
  if Result then
    FNode.Delete(At);
end;

procedure TYamlValue.Remove(I: Integer);
begin
  Need(ykSequence);
  if (I < 0) or (I >= FNode.Count) then
    YamlError('no element ' + IntToStr(I));
  FNode.Delete(I);
end;

{ --- writing --- }

function YamlFloat(D: Double): string;
begin
  if D <> D then
    exit('.nan');
  if (D <> 0) and (D + D = D) then
  begin
    if D > 0 then
      exit('.inf');
    exit('-.inf');
  end;
  Result := JsonFloat(D);
  { (it must not read back as an integer) }
  if (Pos('.', Result) = 0) and (Pos('e', Result) = 0) then
    Result := Result + '.0';
end;

{ The characters beyond ASCII that are not written as they are: the C1
  controls and the line separators, which YAML 1.1 takes for line breaks,
  and the byte order mark. The escape for the one at S[I], or '', and the
  bytes it takes. }
function Unprintable(const S: string; I: Integer; out Len: Integer): string;
begin
  Result := '';
  Len := 1;
  if (S[I] = #$C2) and (I < Length(S)) and (S[I + 1] in [#$80..#$9F]) then
  begin
    Len := 2;
    if S[I + 1] = #$85 then
      Result := '\N'
    else
      Result := '\x' + IntToHex(Ord(S[I + 1]), 2);
  end
  else if (I + 2 <= Length(S)) and (S[I] = #$E2) and (S[I + 1] = #$80) and
          (S[I + 2] in [#$A8, #$A9]) then
  begin
    Len := 3;
    if S[I + 2] = #$A8 then Result := '\L' else Result := '\P';
  end
  else if (I + 2 <= Length(S)) and (S[I] = #$EF) and (S[I + 1] = #$BB) and
          (S[I + 2] = #$BF) then
  begin
    Len := 3;
    Result := '﻿';
  end;
end;

function DoubleQuoted(const S: string): string;
var
  I, Start, Len: Integer;
  E: string;
begin
  Result := '"';
  Start := 1;
  I := 1;
  while I <= Length(S) do
  begin
    Len := 1;
    case S[I] of
      '"': E := '\"';
      '\': E := '\\';
      #0: E := '\0';
      #8: E := '\b';
      #9: E := '\t';
      #10: E := '\n';
      #13: E := '\r';
      #1..#7, #11, #12, #14..#31, #127: E := '\x' + IntToHex(Ord(S[I]), 2);
    else
      E := Unprintable(S, I, Len);
    end;
    if E <> '' then
    begin
      Result := Result + Copy(S, Start, I - Start) + E;
      Start := I + Len;
    end;
    Inc(I, Len);
  end;
  Result := Result + Copy(S, Start, Length(S) - Start + 1) + '"';
end;

{ Can S be written without quotes, and read back as the same string, by a
  YAML 1.1 parser too? }
function PlainSafe(const S: string): Boolean;
var
  I, Len: Integer;
  L: string;
  N: TYamlNode;
begin
  if S = '' then
    exit(False);
  { letters, digits or _ start it; nothing that is an indicator }
  if not (S[1] in ['A'..'Z', 'a'..'z', '_', '/', '(', '$', '^', '=', ';', '\',
                   #128..#255]) then
    exit(False);
  { YAML 1.1's value key }
  if S = '=' then
    exit(False);
  if S[Length(S)] in [' ', ':'] then
    exit(False);
  for I := 1 to Length(S) do
  begin
    if (S[I] < ' ') or (S[I] = #127) or IsFlowIndicator(S[I]) then
      exit(False);
    if (S[I] = ':') and (I < Length(S)) and (S[I + 1] = ' ') then
      exit(False);
    if (S[I] = '#') and (I > 1) and (S[I - 1] = ' ') then
      exit(False);
    if Unprintable(S, I, Len) <> '' then
      exit(False);
  end;
  L := LowerCase(S);
  if (L = 'yes') or (L = 'no') or (L = 'on') or (L = 'off') or (L = 'y') or
     (L = 'n') or (L = 'null') or (L = 'true') or (L = 'false') then
    exit(False);
  N := TYamlNode.Create;
  try
    Result := Resolve(N, S) and (N.Kind = ykString);
  finally
    N.Free;
  end;
end;

function YamlQuote(const S: string): string;
begin
  if PlainSafe(S) then
    Result := S
  else
    Result := DoubleQuoted(S);
end;

{ Can S be a | block? (lines without leading white space or control
  characters) }
function BlockSafe(const S: string): Boolean;
var
  I, Len: Integer;
begin
  if (Pos(#10, S) = 0) or (S[1] in [' ', #9, #10]) then
    exit(False);
  for I := 1 to Length(S) do
  begin
    if ((S[I] < ' ') and (S[I] <> #10) and (S[I] <> #9)) or (S[I] = #127) then
      exit(False);
    if (S[I] = #10) and (I < Length(S)) and (S[I + 1] in [' ', #9]) then
      exit(False);
    if Unprintable(S, I, Len) <> '' then
      exit(False);
  end;
  Result := True;
end;

procedure TYamlWriter.Put(const S: string);
var
  I: Integer;
begin
  if FLen + Length(S) > Length(FBuf) then
    SetLength(FBuf, (FLen + Length(S)) * 2 + 64);
  for I := 1 to Length(S) do
    FBuf[FLen + I - 1] := S[I];
  Inc(FLen, Length(S));
end;

procedure TYamlWriter.Pad(N: Integer);
begin
  Put(Repeated(' ', N));
end;

{ what comes before a value: its place in the collection around it, which
  may not be written yet }
procedure TYamlWriter.Lead(Collection: Boolean);
var
  D: Integer;
begin
  if FDepth = 0 then
    exit;
  D := FDepth - 1;
  if FIsMapping[D] then
  begin
    if not FAfterKey then
      YamlError('a mapping''s value needs a key');
    FAfterKey := False;
    if not Collection then
      Put(' ');
    exit;
  end;
  { a sequence's item: on a new line, or after the '- ' it is the first of }
  if (FCount[D] = 0) and (FPending[D] <> '') then
    Put(FPending[D]);
  if (FLen > 0) and (FBuf[FLen - 1] = #10) then
    Pad(D * 2);
  Put('- ');
  Inc(FCount[D]);
end;

procedure TYamlWriter.Scalar(const S: string);
var
  Props: string;
begin
  Props := FProps;
  FProps := '';
  Lead(False);
  if Props <> '' then
    Put(Props + ' ');
  Put(S + #10);
end;

procedure TYamlWriter.BeginCollection(IsMapping: Boolean);
var
  Props: string;
  InMapping: Boolean;
begin
  Props := FProps;
  FProps := '';
  InMapping := (FDepth > 0) and FIsMapping[FDepth - 1];
  Lead(True);
  if FDepth >= Length(FIsMapping) then
  begin
    SetLength(FIsMapping, FDepth * 2 + 8);
    SetLength(FCount, FDepth * 2 + 8);
    SetLength(FPending, FDepth * 2 + 8);
  end;
  FIsMapping[FDepth] := IsMapping;
  FCount[FDepth] := 0;
  FPending[FDepth] := '';
  if InMapping then
  begin
    { after 'key:': the members go on their own lines, unless it is empty }
    if Props <> '' then
      Put(' ' + Props);
    FPending[FDepth] := #10;
  end
  else if Props <> '' then
  begin
    Put(Props);
    FPending[FDepth] := #10;
  end;
  Inc(FDepth);
end;

procedure TYamlWriter.EndCollection(const Empty: string);
var
  D: Integer;
begin
  if FDepth = 0 then
    YamlError('no collection to end');
  Dec(FDepth);
  D := FDepth;
  if FCount[D] > 0 then
    exit;
  if (FPending[D] <> '') and (FLen > 0) and (FBuf[FLen - 1] <> ' ') then
    Put(' ');
  Put(Empty + #10);
end;

procedure TYamlWriter.BeginMapping;
begin
  BeginCollection(True);
end;

procedure TYamlWriter.EndMapping;
begin
  EndCollection('{}');
end;

procedure TYamlWriter.BeginSequence;
begin
  BeginCollection(False);
end;

procedure TYamlWriter.EndSequence;
begin
  EndCollection('[]');
end;

procedure TYamlWriter.RawKey(const K: string);
var
  D: Integer;
  Props: string;
begin
  if (FDepth = 0) or not FIsMapping[FDepth - 1] or FAfterKey then
    YamlError('a key is not expected here');
  D := FDepth - 1;
  Props := FProps;
  FProps := '';
  { the line the mapping started: end it before the first key (a mapping in a
    sequence's item may start on the '- ' line) }
  if (FCount[D] = 0) and (FPending[D] <> '') then
    Put(FPending[D]);
  if (FLen > 0) and (FBuf[FLen - 1] = #10) then
    Pad(D * 2);
  if Props <> '' then
    Put(Props + ' ');
  Put(K);
  { (an alias would take the ':' for part of its name) }
  if (K <> '') and (K[1] = '*') then
    Put(' ');
  Put(':');
  Inc(FCount[D]);
  FAfterKey := True;
end;

procedure TYamlWriter.Key(const K: string);
begin
  RawKey(YamlQuote(K));
end;

procedure TYamlWriter.Value(const S: string);
var
  Block, Chomp, Props: string;
  I, From, Indent, Last: Integer;
begin
  if not BlockSafe(S) then
  begin
    Scalar(YamlQuote(S));
    exit;
  end;
  Props := FProps;
  FProps := '';
  Lead(False);
  if Props <> '' then
    Put(Props + ' ');
  { how the final line breaks are kept }
  Last := Length(S);
  while (Last > 0) and (S[Last] = #10) do
    Dec(Last);
  if Last = Length(S) then
    Chomp := '-'
  else if Last = Length(S) - 1 then
    Chomp := ''
  else
    Chomp := '+';
  Put('|' + Chomp + #10);
  Indent := FDepth * 2;
  if Indent = 0 then
    Indent := 2;
  Block := Copy(S, 1, Length(S));
  if Chomp <> '-' then
    SetLength(Block, Length(Block) - 1);
  From := 1;
  for I := 1 to Length(Block) + 1 do
    if (I > Length(Block)) or (Block[I] = #10) then
    begin
      if I > From then
      begin
        Pad(Indent);
        Put(Copy(Block, From, I - From));
      end;
      Put(#10);
      From := I + 1;
    end;
end;

procedure TYamlWriter.Value(I: Int64);
begin
  Scalar(IntToStr(I));
end;

procedure TYamlWriter.Value(D: Double);
begin
  Scalar(YamlFloat(D));
end;

procedure TYamlWriter.Value(B: Boolean);
begin
  if B then Scalar('true') else Scalar('false');
end;

procedure TYamlWriter.Null;
begin
  Scalar('null');
end;

procedure TYamlWriter.Raw(const S: string);
begin
  Scalar(S);
end;

procedure TYamlWriter.Property_(const S: string);
begin
  if FProps <> '' then
    FProps := FProps + ' ';
  FProps := FProps + S;
end;

function TYamlWriter.Text: string;
var
  I: Integer;
begin
  SetLength(Result, FLen);
  for I := 1 to FLen do
    Result[I] := FBuf[I - 1];
end;

{ how often each node is reached: those reached twice get anchors }
procedure CountUses(N: TYamlNode);
  requires N <> nil;
var
  I: Integer;
begin
  Inc(N.Uses_);
  if N.Uses_ > 1 then
    exit;
  for I := 0 to N.Count - 1 do
  begin
    if N.Kind = ykMapping then
      CountUses(N.Keys[I]);
    CountUses(N.Items[I]);
  end;
end;

procedure ClearUses(N: TYamlNode);
  requires N <> nil;
var
  I: Integer;
begin
  if (N.Uses_ = 0) and (N.Written = 0) then
    exit;
  N.Uses_ := 0;
  N.Written := 0;
  for I := 0 to N.Count - 1 do
  begin
    if N.Kind = ykMapping then
      ClearUses(N.Keys[I]);
    ClearUses(N.Items[I]);
  end;
end;

{ %XX for what a tag cannot hold as it is }
function TagEscaped(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    if S[I] in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.', '~', '*', '''',
                '(', ')', '#', ';', '/', '?', ':', '@', '&', '=', '+', '$'] then
      Result := Result + S[I]
    else
      Result := Result + '%' + IntToHex(Ord(S[I]), 2);
end;

function TagText(const Tag: string): string;
begin
  if Copy(Tag, 1, Length(CoreTag)) = CoreTag then
    Result := '!!' + TagEscaped(Copy(Tag, Length(CoreTag) + 1, Length(Tag)))
  else if (Tag <> '') and (Tag[1] = '!') then
    Result := '!' + TagEscaped(Copy(Tag, 2, Length(Tag)))
  else if (Pos('>', Tag) = 0) and (Pos(' ', Tag) = 0) then
    Result := '!<' + Tag + '>'
  else
    Result := '!<' + TagEscaped(Tag) + '>';
end;

{ is N.Str, written plain, N's value again: 1.10, 0x1F, ~ }
function KeepsText(N: TYamlNode): Boolean;
var
  R: TYamlNode;
begin
  if (N.Str = '') or (N.Kind = ykString) then
    exit(False);
  R := TYamlNode.Create;
  try
    Result := Resolve(R, N.Str) and (R.Kind = N.Kind) and
              (YamlFloat(R.Dbl) = YamlFloat(N.Dbl)) and (R.Int = N.Int) and
              (R.Bool = N.Bool);
  finally
    R.Free;
  end;
end;

{ a scalar as one line }
function ScalarText(N: TYamlNode): string;
begin
  if KeepsText(N) then
    exit(N.Str);
  case N.Kind of
    ykNull: Result := 'null';
    ykBoolean: if N.Bool then Result := 'true' else Result := 'false';
    ykInteger: Result := IntToStr(N.Int);
    ykFloat: Result := YamlFloat(N.Dbl);
  else
    { (a tagged scalar's text is read by its tag, so quoting is safe) }
    Result := YamlQuote(N.Str);
  end;
end;

{ N on one line, in flow style (for keys) }
function FlowText(N: TYamlNode; var Anchors: Integer): string;
var
  I: Integer;
begin
  if N.Written > 0 then
    exit('*a' + IntToStr(N.Written));
  Result := '';
  if N.Uses_ > 1 then
  begin
    Inc(Anchors);
    N.Written := Anchors;
    Result := '&a' + IntToStr(Anchors) + ' ';
  end;
  if N.Tag <> '' then
    Result := Result + TagText(N.Tag) + ' ';
  case N.Kind of
    ykSequence:
      begin
        Result := Result + '[';
        for I := 0 to N.Count - 1 do
        begin
          if I > 0 then
            Result := Result + ', ';
          Result := Result + FlowText(N.Items[I], Anchors);
        end;
        Result := Result + ']';
      end;
    ykMapping:
      begin
        Result := Result + '{';
        for I := 0 to N.Count - 1 do
        begin
          if I > 0 then
            Result := Result + ', ';
          Result := Result + FlowText(N.Keys[I], Anchors) + ' : ';
          Result := Result + FlowText(N.Items[I], Anchors);
        end;
        Result := Result + '}';
      end;
  else
    Result := Result + ScalarText(N);
  end;
end;

procedure WriteNode(W: TYamlWriter; N: TYamlNode; var Anchors: Integer);
var
  I: Integer;
  K: string;
begin
  if N.Written > 0 then
  begin
    W.Raw('*a' + IntToStr(N.Written));
    exit;
  end;
  if N.Uses_ > 1 then
  begin
    Inc(Anchors);
    N.Written := Anchors;
    W.Property_('&a' + IntToStr(Anchors));
  end;
  if N.Tag <> '' then
    W.Property_(TagText(N.Tag));
  case N.Kind of
    ykSequence:
      begin
        W.BeginSequence;
        for I := 0 to N.Count - 1 do
          WriteNode(W, N.Items[I], Anchors);
        W.EndSequence;
      end;
    ykMapping:
      begin
        W.BeginMapping;
        for I := 0 to N.Count - 1 do
        begin
          K := FlowText(N.Keys[I], Anchors);
          W.RawKey(K);
          WriteNode(W, N.Items[I], Anchors);
        end;
        W.EndMapping;
      end;
    ykString: W.Value(N.Str);
  else
    W.Raw(ScalarText(N));
  end;
end;

function TYamlValue.ToYaml: string;
var
  W: TYamlWriter;
  Anchors: Integer;
begin
  if FNode = nil then
    YamlError('the value is not there');
  W := TYamlWriter.Create;
  Anchors := 0;
  try
    CountUses(FNode);
    WriteNode(W, FNode, Anchors);
    Result := W.Text;
  finally
    ClearUses(FNode);
    W.Free;
  end;
end;

function YamlItems(const V: TYamlValue): iterator TYamlValue;
var
  I: Integer;
begin
  for I := 0 to V.Count - 1 do
    yield V.At(I);
end;

function YamlMembers(const V: TYamlValue): iterator TYamlMember;
var
  I: Integer;
  M: TYamlMember;
begin
  if not V.IsMapping then
    exit;
  for I := 0 to V.Count - 1 do
  begin
    if V.KeyAt(I).Kind in [ykSequence, ykMapping] then
      M.Key := ''
    else
      M.Key := V.KeyAt(I).AsText;
    M.Value := V.At(I);
    yield M;
  end;
end;

end.
