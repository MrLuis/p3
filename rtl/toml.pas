{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit toml;
{ TOML 1.0 (toml.io), shaped like unit json.

  TTomlReader is a pull reader: Read moves to the next token (a table
  header, a key, a value, the start or end of an array or inline table) and
  checks the syntax on the way. TTomlDocument is built on it and also checks
  what only the whole document shows: that no key or table is defined twice.
  A TTomlValue is a handle on a value of a document, valid while the
  document is. TTomlWriter writes TOML text.

  Comments and the layout of the source are not kept: ToToml writes the
  document anew. Errors raise ETomlError, with the line and column (in
  bytes). Line ends in multiline strings are read as LF. }

{$H+}
{$modeswitch advancedrecords}

interface

uses sysutils, json;

type
  ETomlError = class(Exception)
  public
    { 1-based; 0 when the error is not about a place in a text }
    Line, Column: Integer;
    { the message without the position }
    Reason: string;
  end;

  TTomlKind = (tvString, tvInteger, tvFloat, tvBoolean, tvOffsetDateTime,
               tvLocalDateTime, tvLocalDate, tvLocalTime, tvArray, tvTable);

  { A date, a time or both; the value's kind says which fields count. }
  TTomlDateTime = record
    Year, Month, Day: Integer;
    Hour, Minute, Second, Nanosecond: Integer;
    OffsetMinutes: Integer; { east of UTC }
  end;

  TTomlToken = (ttNone, ttTable, ttArrayTable, ttKey, ttString, ttInteger,
                ttFloat, ttBoolean, ttDateTime, ttBeginArray, ttEndArray,
                ttBeginInlineTable, ttEndInlineTable, ttEnd);

  TTomlStringArray = array of string;

  TTomlReader = class
  private
    FText: string;
    FPos, FLen: Integer; { FPos: the next byte, 1-based }
    FToken: TTomlToken;
    FTokenPos: Integer;
    FString: string;
    FInt: Int64;
    FFloat: Double;
    FBool: Boolean;
    FDateTime: TTomlDateTime;
    FDateKind: TTomlKind;
    FKey: TTomlStringArray;
    FStack: array of Boolean; { per open container: is it an inline table }
    FSeen: array of Boolean;  { ... has it had an item }
    FDepth, FMaxDepth: Integer;
    FState: Integer;
    function Peek(Ahead: Integer = 0): Char;
    procedure SkipSpaces;
    procedure SkipComment;
    function SkipNewline: Boolean;
    procedure SkipBlank;
    procedure EndOfLine;
    function ReadKeyPart: string;
    procedure ReadKeyPath;
    procedure ReadValue;
    function ReadBasic(Multi: Boolean): string;
    function ReadLiteral(Multi: Boolean): string;
    procedure ReadEscape(var S: string; Multi: Boolean);
    procedure ReadScalar;
    function Digits(Count: Integer): Integer;
    procedure ReadTime;
    procedure ReadDateTime;
    procedure ReadNumber(const W: string);
    procedure Open(IsTable: Boolean);
    procedure CloseContainer(T: TTomlToken);
  public
    constructor Create(const Text: string);
    { Moves to the next token; false at the end of the text (Token ttEnd). }
    function Read: Boolean;
    property Token: TTomlToken read FToken;
    { the parts of the current ttKey, ttTable or ttArrayTable: a."b".c }
    property Key: TTomlStringArray read FKey;
    function AsString: string;
    function AsInt64: Int64;
    function AsDouble: Double;
    function AsBoolean: Boolean;
    function AsDateTime: TTomlDateTime;
    { which kind a ttDateTime is }
    property DateTimeKind: TTomlKind read FDateKind;
    { the most nested arrays and inline tables allowed (128 by default) }
    property MaxDepth: Integer read FMaxDepth write FMaxDepth;
    { raises ETomlError at the current token }
    procedure Error(const Reason: string);
    procedure ErrorAt(const Reason: string; At: Integer);
  end;

  TTomlDocument = class;
  TTomlWriter = class;

  { how a table came to be, which decides what may still be added to it }
  TTomlOrigin = (toImplicit, toHeader, toDotted, toInline);

  TTomlNode = class
  public
    Kind: TTomlKind;
    Origin: TTomlOrigin;
    ArrayOfTables: Boolean; { an array made by [[...]] }
    Str: string;
    Int: Int64;
    Dbl: Double;
    Bool: Boolean;
    DateTime: TTomlDateTime;
    Count: Integer; { an array's or table's members }
    Items: array of TTomlNode;
    Names: array of string; { a table's keys }
    { a table's lookup (open addressing, member index + 1, 0 empty) }
    Slots: array of Integer;
    function Find(const Name: string): Integer;
    procedure Append(const Name: string; Node: TTomlNode);
    procedure Delete(Index: Integer);
    procedure Reindex;
  end;

  { the index of V[...]: a key or an array index }
  TTomlKey = record
    Name: string;
    Index: Integer; { -1 for a name }
    class operator :=(const S: string): TTomlKey;
    class operator :=(I: Integer): TTomlKey;
  end;

  TTomlValue = record
  private
    FNode: TTomlNode;
    FDoc: TTomlDocument;
    function GetItem(const K: TTomlKey): TTomlValue;
    procedure Need(K: TTomlKind);
    procedure Slot(const Name: string; N: TTomlNode);
    function NewChild(K: TTomlKind): TTomlNode;
  public
    { a value that is not there: V['missing'], V[99] }
    function Exists: Boolean;
    function Kind: TTomlKind;
    function IsString: Boolean;
    function IsInteger: Boolean;
    function IsFloat: Boolean;
    function IsBoolean: Boolean;
    function IsDateTime: Boolean; { any of the four date and time kinds }
    function IsArray: Boolean;
    function IsTable: Boolean;
    { these raise ETomlError when the value is of another kind (or is not
      there); AsDouble also takes an integer }
    function AsString: string;
    function AsInt64: Int64;
    function AsDouble: Double;
    function AsBoolean: Boolean;
    function AsDateTime: TTomlDateTime;
    { ... and these give Default instead }
    function AsStringDef(const Default: string): string;
    function AsInt64Def(Default: Int64): Int64;
    function AsDoubleDef(Default: Double): Double;
    function AsBooleanDef(Default: Boolean): Boolean;
    { the members of an array or table (0 for the others) }
    function Count: Integer;
    function Get(const Name: string): TTomlValue;
    function TryGet(const Name: string; out V: TTomlValue): Boolean;
    function Has(const Name: string): Boolean;
    { an array's element, or a table's I-th value }
    function At(I: Integer): TTomlValue;
    function KeyAt(I: Integer): string;
    { V['name'], V[0], V['a'][0]['b'] }
    property Items[const K: TTomlKey]: TTomlValue read GetItem; default;
    { by a dotted key, in which a number indexes an array:
      'servers.alpha.ip', 'products.0.name', 'site."google.com"' }
    function Path(const Dotted: string): TTomlValue;
    { changes: a table's member (replaced if the key is there) ... }
    procedure Put(const Name: string; const S: string); overload;
    procedure Put(const Name: string; I: Int64); overload;
    procedure Put(const Name: string; D: Double); overload;
    procedure Put(const Name: string; B: Boolean); overload;
    procedure Put(const Name: string; const V: TTomlValue); overload;
    procedure PutDateTime(const Name: string; K: TTomlKind; const D: TTomlDateTime);
    function PutTable(const Name: string): TTomlValue;
    function PutArray(const Name: string): TTomlValue;
    { ... an array's element, at its end }
    procedure Add(const S: string); overload;
    procedure Add(I: Int64); overload;
    procedure Add(D: Double); overload;
    procedure Add(B: Boolean); overload;
    procedure Add(const V: TTomlValue); overload;
    function AddTable: TTomlValue;
    function AddArray: TTomlValue;
    { removes a table's member (false if it is not there) }
    function Delete(const Name: string): Boolean;
    { removes an array's element }
    procedure Remove(I: Integer);
    { a table as a TOML document, another value as it is written after '=' }
    function ToToml: string;
    procedure WriteTo(W: TTomlWriter);
    property Document: TTomlDocument read FDoc;
  end;

  TTomlMember = record
    Key: string;
    Value: TTomlValue;
  end;

  TTomlDocument = class
  private
    FRoot: TTomlNode;
    { every node ever made: a handle stays safe after its value is removed }
    FNodes: array of TTomlNode;
    FUsed: Integer;
    function NewNode(K: TTomlKind): TTomlNode;
    function Clone(Source: TTomlNode): TTomlNode;
    function Handle(N: TTomlNode): TTomlValue;
    procedure FreeNodes;
  public
    { an empty document (its root an empty table) }
    constructor Create;
    destructor Destroy; override;
    { parses Text into this document, replacing what it had (the values taken
      from it before are no longer valid) }
    procedure Load(const Text: string);
    function Root: TTomlValue;
    function ToToml: string;
  end;

  { writes TOML text: key = value lines, [headers], and values inside arrays
    and inline tables }
  TTomlWriter = class
  private
    FBuf: array of Char; { grows by doubling }
    FLen: Integer;
    FOpen: array of Boolean; { per open container: is it an inline table }
    FCount: array of Integer;
    FDepth: Integer;
    FAfterKey: Boolean;
    procedure BeforeValue;
    procedure AfterValue;
    procedure Put(const S: string);
    procedure Push(IsTable: Boolean);
    procedure Header(const Path: array of string; const Left, Right: string);
  public
    procedure Table(const Path: array of string);      { [a.b] }
    procedure ArrayTable(const Path: array of string); { [[a.b]] }
    procedure Key(const K: string);
    procedure Value(const S: string); overload;
    procedure Value(I: Int64); overload;
    procedure Value(D: Double); overload;
    procedure Value(B: Boolean); overload;
    procedure DateTimeValue(K: TTomlKind; const D: TTomlDateTime);
    procedure BeginArray;
    procedure EndArray;
    procedure BeginInlineTable;
    procedure EndInlineTable;
    function Text: string;
  end;

{ Parses Text: a new document (free it), or ETomlError. }
function TomlParse(const Text: string): TTomlDocument;
{ Is Text a valid TOML document? }
function TomlValid(const Text: string): Boolean;
{ S as a basic string, with its quotes }
function TomlQuote(const S: string): string;
{ S as a key: bare if it can be, else quoted }
function TomlQuoteKey(const S: string): string;
{ as TOML writes a value of kind K }
function TomlDateTimeStr(K: TTomlKind; const D: TTomlDateTime): string;
function TomlKindName(K: TTomlKind): string;
{ raises ETomlError without a position }
procedure TomlError(const Reason: string);
{ the elements of an array, the members of a table, for for-in }
function TomlItems(const V: TTomlValue): iterator TTomlValue;
function TomlMembers(const V: TTomlValue): iterator TTomlMember;

implementation

const
  { reader states }
  rsLine = 0;       { at the top: a header, a key or the end }
  rsAfterKey = 1;   { a value }
  rsInContainer = 2;
  rsAfterTop = 3;   { a top-level value or header was read: the line ends }
  rsDone = 4;

procedure TomlError(const Reason: string);
var
  E: ETomlError;
begin
  E := ETomlError.Create(Reason);
  E.Reason := Reason;
  raise E;
end;

function TomlKindName(K: TTomlKind): string;
begin
  case K of
    tvString: Result := 'a string';
    tvInteger: Result := 'an integer';
    tvFloat: Result := 'a float';
    tvBoolean: Result := 'a boolean';
    tvOffsetDateTime: Result := 'a date-time with an offset';
    tvLocalDateTime: Result := 'a local date-time';
    tvLocalDate: Result := 'a date';
    tvLocalTime: Result := 'a time';
    tvArray: Result := 'an array';
    tvTable: Result := 'a table';
  end;
end;

function IsBareChar(C: Char): Boolean; inline;
begin
  Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_', '-'];
end;

{ the UTF-8 bytes of a Unicode scalar value }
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
begin
  Result := '';
  while Length(Result) < Count do
    Result := Result + C;
end;

{ --- TTomlReader --- }

constructor TTomlReader.Create(const Text: string);
begin
  FText := Text;
  FLen := Length(Text);
  FPos := 1;
  FTokenPos := 1;
  FMaxDepth := 128;
  FState := rsLine;
  if not JsonValidUtf8(Text) then
    TomlError('the document is not valid UTF-8');
  if Copy(Text, 1, 3) = #$EF#$BB#$BF then
    FPos := 4;
end;

procedure TTomlReader.ErrorAt(const Reason: string; At: Integer);
var
  E: ETomlError;
  I, Line, Column: Integer;
begin
  Line := 1;
  Column := 1;
  for I := 1 to At - 1 do
    if (I <= FLen) and (FText[I] = #10) then
    begin
      Inc(Line);
      Column := 1;
    end
    else
      Inc(Column);
  E := ETomlError.Create(Reason + ' at line ' + IntToStr(Line) + ' column ' +
                         IntToStr(Column));
  E.Reason := Reason;
  E.Line := Line;
  E.Column := Column;
  raise E;
end;

procedure TTomlReader.Error(const Reason: string);
begin
  ErrorAt(Reason, FTokenPos);
end;

function TTomlReader.Peek(Ahead: Integer): Char;
begin
  if FPos + Ahead <= FLen then
    Result := FText[FPos + Ahead]
  else
    Result := #0;
end;

procedure TTomlReader.SkipSpaces;
begin
  while (FPos <= FLen) and (FText[FPos] in [' ', #9]) do
    Inc(FPos);
end;

type
  TBytes16 = vector[16] of Byte;

{ From S[P], over 16 bytes at a time that have neither A, B nor a control
  character (a tab is not one here): where the first of those is, or where
  fewer than 16 bytes are left, for the caller to go on one by one. }
function PlainRun(const S: string; P: Integer; A, B: Byte): Integer;
var
  V: TBytes16;
  M: QWord;
begin
  while P + 15 <= Length(S) do
  begin
    V := VectorLoad(TBytes16, S, P);
    M := VectorMask((V = A) or (V = B) or ((V < 32) and (V <> 9)) or (V = 127));
    if M <> 0 then
      exit(P + CountTrailingZeros(M));
    Inc(P, 16);
  end;
  Result := P;
end;

procedure TTomlReader.SkipComment;
begin
  if Peek <> '#' then
    exit;
  FPos := PlainRun(FText, FPos, 127, 127);
  while (FPos <= FLen) and (FText[FPos] <> #10) do
  begin
    if (FText[FPos] = #13) and (Peek(1) = #10) then
      exit;
    if ((FText[FPos] < ' ') and (FText[FPos] <> #9)) or (FText[FPos] = #127) then
      ErrorAt('control character in a comment', FPos);
    Inc(FPos);
  end;
end;

function TTomlReader.SkipNewline: Boolean;
begin
  Result := True;
  if Peek = #10 then
    Inc(FPos)
  else if (Peek = #13) and (Peek(1) = #10) then
    Inc(FPos, 2)
  else
    Result := False;
end;

{ spaces, comments and line ends }
procedure TTomlReader.SkipBlank;
begin
  repeat
    SkipSpaces;
    SkipComment;
  until not SkipNewline;
end;

procedure TTomlReader.EndOfLine;
begin
  SkipSpaces;
  SkipComment;
  if (FPos <= FLen) and not SkipNewline then
    ErrorAt('expected the end of the line', FPos);
end;

function TTomlReader.ReadKeyPart: string;
var
  Start: Integer;
begin
  if Peek = '"' then
  begin
    if (Peek(1) = '"') and (Peek(2) = '"') then
      ErrorAt('a multiline string cannot be a key', FPos);
    exit(ReadBasic(False));
  end;
  if Peek = '''' then
  begin
    if (Peek(1) = '''') and (Peek(2) = '''') then
      ErrorAt('a multiline string cannot be a key', FPos);
    exit(ReadLiteral(False));
  end;
  Start := FPos;
  while IsBareChar(Peek) do
    Inc(FPos);
  if FPos = Start then
    ErrorAt('expected a key', FPos);
  Result := Copy(FText, Start, FPos - Start);
end;

procedure TTomlReader.ReadKeyPath;
var
  N: Integer;
begin
  N := 0;
  SetLength(FKey, 0);
  repeat
    SkipSpaces;
    SetLength(FKey, N + 1);
    FKey[N] := ReadKeyPart;
    Inc(N);
    SkipSpaces;
    if Peek <> '.' then
      break;
    Inc(FPos);
  until False;
end;

procedure TTomlReader.ReadEscape(var S: string; Multi: Boolean);
var
  C: Char;
  I, N, P: Integer;
  Code: Int64;
begin
  P := FPos;
  Inc(FPos); { the backslash }
  C := Peek;
  { in a multiline string, a backslash at a line's end takes the white space
    that follows, line ends too }
  if Multi and (C in [' ', #9, #10, #13]) then
  begin
    SkipSpaces;
    if not SkipNewline then
      ErrorAt('invalid escape', P);
    repeat
      SkipSpaces;
    until not SkipNewline;
    exit;
  end;
  Inc(FPos);
  case C of
    'b': S := S + #8;
    't': S := S + #9;
    'n': S := S + #10;
    'f': S := S + #12;
    'r': S := S + #13;
    '"': S := S + '"';
    '\': S := S + '\';
    'u', 'U':
      begin
        if C = 'u' then N := 4 else N := 8;
        Code := 0;
        for I := 1 to N do
        begin
          case Peek of
            '0'..'9': Code := Code * 16 + Ord(Peek) - Ord('0');
            'a'..'f': Code := Code * 16 + Ord(Peek) - Ord('a') + 10;
            'A'..'F': Code := Code * 16 + Ord(Peek) - Ord('A') + 10;
          else
            ErrorAt('expected ' + IntToStr(N) + ' hexadecimal digits', P);
          end;
          Inc(FPos);
        end;
        if (Code > $10FFFF) or ((Code >= $D800) and (Code <= $DFFF)) then
          ErrorAt('not a Unicode scalar value', P);
        S := S + Utf8Of(Code);
      end;
  else
    ErrorAt('invalid escape', P);
  end;
end;

{ a "basic" string, or """multiline""" }
function TTomlReader.ReadBasic(Multi: Boolean): string;
var
  Start, Open, Quotes: Integer;
  C: Char;
begin
  Result := '';
  Open := FPos;
  if Multi then
  begin
    Inc(FPos, 3);
    SkipNewline;
  end
  else
    Inc(FPos);
  Start := FPos;
  while True do
  begin
    FPos := PlainRun(FText, FPos, Ord('"'), Ord('\'));
    if FPos > FLen then
      ErrorAt('unterminated string', Open);
    C := FText[FPos];
    if C = '"' then
    begin
      Result := Result + Copy(FText, Start, FPos - Start);
      if not Multi then
      begin
        Inc(FPos);
        exit;
      end;
      Quotes := 0;
      while (Peek = '"') and (Quotes < 5) do
      begin
        Inc(FPos);
        Inc(Quotes);
      end;
      if Quotes >= 3 then
      begin
        Result := Result + Repeated('"', Quotes - 3);
        exit;
      end;
      Result := Result + Repeated('"', Quotes);
      Start := FPos;
    end
    else if C = '\' then
    begin
      Result := Result + Copy(FText, Start, FPos - Start);
      ReadEscape(Result, Multi);
      Start := FPos;
    end
    else if Multi and ((C = #10) or ((C = #13) and (Peek(1) = #10))) then
    begin
      Result := Result + Copy(FText, Start, FPos - Start) + #10;
      SkipNewline;
      Start := FPos;
    end
    else
    begin
      if ((C < ' ') and (C <> #9)) or (C = #127) then
        ErrorAt('control character in a string', FPos);
      Inc(FPos);
    end;
  end;
end;

{ a 'literal' string, or '''multiline''' }
function TTomlReader.ReadLiteral(Multi: Boolean): string;
var
  Start, Open, Quotes: Integer;
  C: Char;
begin
  Result := '';
  Open := FPos;
  if Multi then
  begin
    Inc(FPos, 3);
    SkipNewline;
  end
  else
    Inc(FPos);
  Start := FPos;
  while True do
  begin
    FPos := PlainRun(FText, FPos, Ord(''''), Ord(''''));
    if FPos > FLen then
      ErrorAt('unterminated string', Open);
    C := FText[FPos];
    if C = '''' then
    begin
      Result := Result + Copy(FText, Start, FPos - Start);
      if not Multi then
      begin
        Inc(FPos);
        exit;
      end;
      Quotes := 0;
      while (Peek = '''') and (Quotes < 5) do
      begin
        Inc(FPos);
        Inc(Quotes);
      end;
      if Quotes >= 3 then
      begin
        Result := Result + Repeated('''', Quotes - 3);
        exit;
      end;
      Result := Result + Repeated('''', Quotes);
      Start := FPos;
    end
    else if Multi and ((C = #10) or ((C = #13) and (Peek(1) = #10))) then
    begin
      Result := Result + Copy(FText, Start, FPos - Start) + #10;
      SkipNewline;
      Start := FPos;
    end
    else
    begin
      if ((C < ' ') and (C <> #9)) or (C = #127) then
        ErrorAt('control character in a string', FPos);
      Inc(FPos);
    end;
  end;
end;

function TTomlReader.Digits(Count: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Count do
  begin
    if not (Peek in ['0'..'9']) then
      Error('invalid date or time');
    Result := Result * 10 + Ord(Peek) - Ord('0');
    Inc(FPos);
  end;
end;

procedure TTomlReader.ReadTime;
var
  Scale: Integer;
begin
  FDateTime.Hour := Digits(2);
  if Peek <> ':' then
    Error('invalid time');
  Inc(FPos);
  FDateTime.Minute := Digits(2);
  if Peek <> ':' then
    Error('invalid time');
  Inc(FPos);
  FDateTime.Second := Digits(2);
  if (FDateTime.Hour > 23) or (FDateTime.Minute > 59) or (FDateTime.Second > 60) then
    Error('time out of range');
  if Peek = '.' then
  begin
    Inc(FPos);
    if not (Peek in ['0'..'9']) then
      Error('invalid time');
    Scale := 100000000;
    while Peek in ['0'..'9'] do
    begin
      { (digits beyond nanoseconds are dropped) }
      Inc(FDateTime.Nanosecond, (Ord(Peek) - Ord('0')) * Scale);
      Scale := Scale div 10;
      Inc(FPos);
    end;
  end;
end;

procedure TTomlReader.ReadDateTime;
var
  Days, Sign, H, M: Integer;
begin
  FToken := ttDateTime;
  if Peek(2) = ':' then
  begin
    FDateKind := tvLocalTime;
    ReadTime;
    exit;
  end;
  FDateKind := tvLocalDate;
  FDateTime.Year := Digits(4);
  if Peek <> '-' then
    Error('invalid date');
  Inc(FPos);
  FDateTime.Month := Digits(2);
  if Peek <> '-' then
    Error('invalid date');
  Inc(FPos);
  FDateTime.Day := Digits(2);
  case FDateTime.Month of
    1, 3, 5, 7, 8, 10, 12: Days := 31;
    4, 6, 9, 11: Days := 30;
    2:
      if (FDateTime.Year mod 4 = 0) and
         ((FDateTime.Year mod 100 <> 0) or (FDateTime.Year mod 400 = 0)) then
        Days := 29
      else
        Days := 28;
  else
    Days := 0;
  end;
  if (FDateTime.Day < 1) or (FDateTime.Day > Days) then
    Error('date out of range');
  { a time follows after 'T' or one space }
  if not ((Peek in ['T', 't']) or ((Peek = ' ') and (Peek(1) in ['0'..'9']))) then
    exit;
  Inc(FPos);
  FDateKind := tvLocalDateTime;
  ReadTime;
  if Peek in ['Z', 'z'] then
  begin
    Inc(FPos);
    FDateKind := tvOffsetDateTime;
  end
  else if Peek in ['+', '-'] then
  begin
    if Peek = '-' then Sign := -1 else Sign := 1;
    Inc(FPos);
    H := Digits(2);
    if Peek <> ':' then
      Error('invalid offset');
    Inc(FPos);
    M := Digits(2);
    if (H > 23) or (M > 59) then
      Error('offset out of range');
    FDateTime.OffsetMinutes := Sign * (H * 60 + M);
    FDateKind := tvOffsetDateTime;
  end;
end;

procedure TTomlReader.ReadNumber(const W: string);
var
  I, N, Base: Integer;
  Negative, IsFloat: Boolean;
  Clean: string;
  Acc: QWord;
  R: TJsonReader;

  { digits of the base from I, with single underscores between them, added
    to Clean; at least one }
  procedure DigitRun(Radix: Integer);
  var
    Any: Boolean;
    D: Integer;
  begin
    Any := False;
    while I <= N do
    begin
      case W[I] of
        '0'..'9': D := Ord(W[I]) - Ord('0');
        'a'..'f': D := Ord(W[I]) - Ord('a') + 10;
        'A'..'F': D := Ord(W[I]) - Ord('A') + 10;
        '_':
          begin
            if not Any or (I = N) or (W[I + 1] = '_') then
              Error('misplaced underscore in a number');
            Inc(I);
            continue;
          end;
      else
        break;
      end;
      if D >= Radix then
        break;
      Clean := Clean + W[I];
      Any := True;
      Inc(I);
    end;
    if not Any or (W[I - 1] = '_') then
      Error('invalid value ''' + W + '''');
  end;

begin
  N := Length(W);
  I := 1;
  Negative := False;
  Clean := '';
  if W[1] in ['+', '-'] then
  begin
    Negative := W[1] = '-';
    I := 2;
  end;
  if (Copy(W, I, N) = 'inf') or (Copy(W, I, N) = 'nan') then
  begin
    FToken := ttFloat;
    if W[I] = 'i' then
      FFloat := BitsToDouble(QWord($7FF0000000000000))
    else
      FFloat := BitsToDouble(QWord($7FF8000000000000));
    if Negative then
      FFloat := -FFloat;
    exit;
  end;
  if (I = 1) and (N >= 2) and (W[1] = '0') and (W[2] in ['x', 'o', 'b']) then
  begin
    case W[2] of
      'x': Base := 16;
      'o': Base := 8;
    else
      Base := 2;
    end;
    I := 3;
    DigitRun(Base);
    if I <= N then
      Error('invalid value ''' + W + '''');
    Acc := 0;
    for I := 1 to Length(Clean) do
    begin
      if Acc > QWord(High(Int64)) div QWord(Base) then
        Error('integer out of range');
      case Clean[I] of
        '0'..'9': Acc := Acc * QWord(Base) + QWord(Ord(Clean[I]) - Ord('0'));
        'a'..'f': Acc := Acc * QWord(Base) + QWord(Ord(Clean[I]) - Ord('a') + 10);
        'A'..'F': Acc := Acc * QWord(Base) + QWord(Ord(Clean[I]) - Ord('A') + 10);
      end;
      if Acc > QWord(High(Int64)) then
        Error('integer out of range');
    end;
    FToken := ttInteger;
    FInt := Int64(Acc);
    exit;
  end;
  DigitRun(10);
  if (Length(Clean) > 1) and (Clean[1] = '0') then
    Error('a number cannot start with 0');
  IsFloat := False;
  if (I <= N) and (W[I] = '.') then
  begin
    IsFloat := True;
    Clean := Clean + '.';
    Inc(I);
    DigitRun(10);
  end;
  if (I <= N) and (W[I] in ['e', 'E']) then
  begin
    IsFloat := True;
    Clean := Clean + 'e';
    Inc(I);
    if (I <= N) and (W[I] in ['+', '-']) then
    begin
      Clean := Clean + W[I];
      Inc(I);
    end;
    DigitRun(10);
  end;
  if I <= N then
    Error('invalid value ''' + W + '''');
  if Negative then
    Clean := '-' + Clean;
  { (a TOML number without its underscores and '+' is a JSON number) }
  R := TJsonReader.Create(Clean);
  try
    try
      R.Read;
      if IsFloat then
      begin
        FToken := ttFloat;
        FFloat := R.AsDouble;
      end
      else
      begin
        FToken := ttInteger;
        FInt := R.AsInt64;
      end;
    except
      on EJsonError do
        Error('number out of range');
    end;
  finally
    R.Free;
  end;
end;

{ true, false, a number, a date or a time }
procedure TTomlReader.ReadScalar;
var
  Start: Integer;
  W: string;
begin
  if (Peek in ['0'..'9']) and (Peek(1) in ['0'..'9']) and
     ((Peek(2) = ':') or
      ((Peek(2) in ['0'..'9']) and (Peek(3) in ['0'..'9']) and (Peek(4) = '-'))) then
  begin
    FillChar(FDateTime, SizeOf(FDateTime), 0);
    ReadDateTime;
    exit;
  end;
  Start := FPos;
  while IsBareChar(Peek) or (Peek in ['+', '.']) do
    Inc(FPos);
  W := Copy(FText, Start, FPos - Start);
  if W = '' then
    ErrorAt('expected a value', FPos);
  if (W = 'true') or (W = 'false') then
  begin
    FToken := ttBoolean;
    FBool := W = 'true';
  end
  else if (W[1] in ['0'..'9', '+', '-']) or (W = 'inf') or (W = 'nan') then
    ReadNumber(W)
  else
    Error('invalid value ''' + W + '''');
end;

procedure TTomlReader.Open(IsTable: Boolean);
begin
  if FDepth >= FMaxDepth then
    Error('too deeply nested');
  if FDepth >= Length(FStack) then
  begin
    SetLength(FStack, FDepth * 2 + 8);
    SetLength(FSeen, FDepth * 2 + 8);
  end;
  FStack[FDepth] := IsTable;
  FSeen[FDepth] := False;
  Inc(FDepth);
  FState := rsInContainer;
end;

procedure TTomlReader.CloseContainer(T: TTomlToken);
begin
  Inc(FPos);
  FToken := T;
  Dec(FDepth);
  if FDepth = 0 then
    FState := rsAfterTop
  else
    FState := rsInContainer;
end;

procedure TTomlReader.ReadValue;
begin
  FTokenPos := FPos;
  if FDepth = 0 then
    FState := rsAfterTop
  else
    FState := rsInContainer;
  case Peek of
    '"':
      begin
        FToken := ttString;
        FString := ReadBasic((Peek(1) = '"') and (Peek(2) = '"'));
      end;
    '''':
      begin
        FToken := ttString;
        FString := ReadLiteral((Peek(1) = '''') and (Peek(2) = ''''));
      end;
    '[':
      begin
        Inc(FPos);
        FToken := ttBeginArray;
        Open(False);
      end;
    '{':
      begin
        Inc(FPos);
        FToken := ttBeginInlineTable;
        Open(True);
      end;
  else
    ReadScalar;
  end;
end;

function TTomlReader.Read: Boolean;
var
  IsArray: Boolean;
begin
  Result := True;
  if FState = rsAfterTop then
  begin
    EndOfLine;
    FState := rsLine;
  end;
  case FState of
    rsLine:
      begin
        SkipBlank;
        FTokenPos := FPos;
        if FPos > FLen then
        begin
          FToken := ttEnd;
          FState := rsDone;
          exit(False);
        end;
        if Peek = '[' then
        begin
          Inc(FPos);
          IsArray := Peek = '[';
          if IsArray then
            Inc(FPos);
          ReadKeyPath;
          if (Peek <> ']') or (IsArray and (Peek(1) <> ']')) then
            ErrorAt('expected the end of the table header', FPos);
          if IsArray then
          begin
            Inc(FPos, 2);
            FToken := ttArrayTable;
          end
          else
          begin
            Inc(FPos);
            FToken := ttTable;
          end;
          FState := rsAfterTop;
        end
        else
        begin
          ReadKeyPath;
          if Peek <> '=' then
            ErrorAt('expected ''=''', FPos);
          Inc(FPos);
          FToken := ttKey;
          FState := rsAfterKey;
        end;
      end;
    rsAfterKey:
      begin
        SkipSpaces;
        ReadValue;
      end;
    rsInContainer:
      if FStack[FDepth - 1] then
      begin
        { an inline table: all on one line, no trailing comma }
        SkipSpaces;
        FTokenPos := FPos;
        if Peek = '}' then
          CloseContainer(ttEndInlineTable)
        else
        begin
          if FSeen[FDepth - 1] then
          begin
            if Peek <> ',' then
              ErrorAt('expected '','' or ''}''', FPos);
            Inc(FPos);
          end;
          FSeen[FDepth - 1] := True;
          ReadKeyPath;
          if Peek <> '=' then
            ErrorAt('expected ''=''', FPos);
          Inc(FPos);
          FToken := ttKey;
          FState := rsAfterKey;
        end;
      end
      else
      begin
        SkipBlank;
        FTokenPos := FPos;
        if FSeen[FDepth - 1] and (Peek <> ']') then
        begin
          if Peek <> ',' then
            ErrorAt('expected '','' or '']''', FPos);
          Inc(FPos);
          SkipBlank;
        end;
        if Peek = ']' then
          CloseContainer(ttEndArray)
        else
        begin
          FSeen[FDepth - 1] := True;
          ReadValue;
        end;
      end;
  else
    FToken := ttEnd;
    Result := False;
  end;
end;

function TTomlReader.AsString: string;
begin
  if FToken <> ttString then
    Error('expected a string');
  Result := FString;
end;

function TTomlReader.AsInt64: Int64;
begin
  if FToken <> ttInteger then
    Error('expected an integer');
  Result := FInt;
end;

function TTomlReader.AsDouble: Double;
begin
  if FToken = ttInteger then
    exit(FInt);
  if FToken <> ttFloat then
    Error('expected a number');
  Result := FFloat;
end;

function TTomlReader.AsBoolean: Boolean;
begin
  if FToken <> ttBoolean then
    Error('expected a boolean');
  Result := FBool;
end;

function TTomlReader.AsDateTime: TTomlDateTime;
begin
  if FToken <> ttDateTime then
    Error('expected a date or time');
  Result := FDateTime;
end;

{ --- TTomlNode --- }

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

procedure TTomlNode.Reindex;
var
  I, Size, P: Integer;
begin
  Size := 16;
  while Size < Count * 4 do
    Size := Size * 2;
  SetLength(Slots, 0);
  SetLength(Slots, Size);
  for I := 0 to Count - 1 do
  begin
    P := HashOf(Names[I]) and (Size - 1);
    while Slots[P] <> 0 do
      P := (P + 1) and (Size - 1);
    Slots[P] := I + 1;
  end;
end;

function TTomlNode.Find(const Name: string): Integer;
var
  I, P: Integer;
begin
  if Length(Slots) > 0 then
  begin
    P := HashOf(Name) and (Length(Slots) - 1);
    while Slots[P] <> 0 do
    begin
      if Names[Slots[P] - 1] = Name then
        exit(Slots[P] - 1);
      P := (P + 1) and (Length(Slots) - 1);
    end;
    exit(-1);
  end;
  for I := 0 to Count - 1 do
    if Names[I] = Name then
      exit(I);
  Result := -1;
end;

procedure TTomlNode.Append(const Name: string; Node: TTomlNode);
var
  P: Integer;
begin
  if Count >= Length(Items) then
  begin
    SetLength(Items, Count * 2 + 4);
    if Kind = tvTable then
      SetLength(Names, Count * 2 + 4);
  end;
  Items[Count] := Node;
  if Kind = tvTable then
    Names[Count] := Name;
  Inc(Count);
  if (Kind <> tvTable) or (Count <= 8) then
    exit;
  if Count * 2 > Length(Slots) then
    Reindex
  else
  begin
    P := HashOf(Name) and (Length(Slots) - 1);
    while Slots[P] <> 0 do
      P := (P + 1) and (Length(Slots) - 1);
    Slots[P] := Count;
  end;
end;

procedure TTomlNode.Delete(Index: Integer);
var
  I: Integer;
begin
  for I := Index to Count - 2 do
  begin
    Items[I] := Items[I + 1];
    if Kind = tvTable then
      Names[I] := Names[I + 1];
  end;
  Dec(Count);
  Items[Count] := nil;
  if Length(Slots) > 0 then
    Reindex;
end;

{ --- TTomlDocument --- }

constructor TTomlDocument.Create;
begin
  FRoot := NewNode(tvTable);
end;

destructor TTomlDocument.Destroy;
begin
  FreeNodes;
  inherited Destroy;
end;

procedure TTomlDocument.FreeNodes;
var
  I: Integer;
begin
  for I := 0 to FUsed - 1 do
  begin
    FNodes[I].Free;
    FNodes[I] := nil;
  end;
  FUsed := 0;
end;

function TTomlDocument.NewNode(K: TTomlKind): TTomlNode;
begin
  Result := TTomlNode.Create;
  Result.Kind := K;
  if FUsed >= Length(FNodes) then
    SetLength(FNodes, FUsed * 2 + 16);
  FNodes[FUsed] := Result;
  Inc(FUsed);
end;

{ a deep copy of a node of any document }
function TTomlDocument.Clone(Source: TTomlNode): TTomlNode;
var
  I, N: Integer;
  Name: string;
  Child: TTomlNode;
begin
  Result := NewNode(Source.Kind);
  Result.Origin := toHeader;
  Result.ArrayOfTables := Source.ArrayOfTables;
  Result.Str := Source.Str;
  Result.Int := Source.Int;
  Result.Dbl := Source.Dbl;
  Result.Bool := Source.Bool;
  Result.DateTime := Source.DateTime;
  N := Source.Count; { (Source may be what Result goes into) }
  for I := 0 to N - 1 do
  begin
    Name := '';
    if Source.Kind = tvTable then
      Name := Source.Names[I];
    Child := Clone(Source.Items[I]);
    Result.Append(Name, Child);
  end;
end;

function TTomlDocument.Handle(N: TTomlNode): TTomlValue;
begin
  Result.FNode := N;
  Result.FDoc := Self;
end;

function TTomlDocument.Root: TTomlValue;
begin
  Result := Handle(FRoot);
end;

function TTomlDocument.ToToml: string;
begin
  Result := Root.ToToml;
end;

procedure TTomlDocument.Load(const Text: string);
var
  R: TTomlReader;
  Section: TTomlNode; { the table the key lines go into }

  function JoinKey(const K: TTomlStringArray; Last: Integer): string;
  var
    I: Integer;
  begin
    Result := '';
    for I := 0 to Last do
    begin
      if I > 0 then
        Result := Result + '.';
      Result := Result + TomlQuoteKey(K[I]);
    end;
  end;

  { the table a header's path leads to, before its last part }
  function HeaderParent(const K: TTomlStringArray): TTomlNode;
  var
    I, At: Integer;
    N, Child: TTomlNode;
  begin
    N := FRoot;
    for I := 0 to Length(K) - 2 do
    begin
      At := N.Find(K[I]);
      if At < 0 then
      begin
        Child := NewNode(tvTable);
        N.Append(K[I], Child);
        N := Child;
      end
      else
      begin
        Child := N.Items[At];
        if (Child.Kind = tvArray) and Child.ArrayOfTables then
          Child := Child.Items[Child.Count - 1];
        if (Child.Kind <> tvTable) or (Child.Origin = toInline) then
          R.Error('''' + JoinKey(K, I) + ''' is not a table that can be added to');
        N := Child;
      end;
    end;
    Result := N;
  end;

  procedure Header(IsArray: Boolean);
  var
    K: TTomlStringArray;
    Parent, N, List: TTomlNode;
    Last: string;
    At: Integer;
  begin
    K := R.Key;
    Parent := HeaderParent(K);
    Last := K[Length(K) - 1];
    At := Parent.Find(Last);
    if IsArray then
    begin
      if At < 0 then
      begin
        List := NewNode(tvArray);
        List.ArrayOfTables := True;
        Parent.Append(Last, List);
      end
      else
      begin
        List := Parent.Items[At];
        if (List.Kind <> tvArray) or not List.ArrayOfTables then
          R.Error('''' + JoinKey(K, Length(K) - 1) + ''' is already defined');
      end;
      N := NewNode(tvTable);
      N.Origin := toHeader;
      List.Append('', N);
    end
    else if At < 0 then
    begin
      N := NewNode(tvTable);
      N.Origin := toHeader;
      Parent.Append(Last, N);
    end
    else
    begin
      N := Parent.Items[At];
      if (N.Kind <> tvTable) or (N.Origin <> toImplicit) then
        R.Error('''' + JoinKey(K, Length(K) - 1) + ''' is already defined');
      N.Origin := toHeader;
    end;
    Section := N;
  end;

  procedure ReadInto(Table: TTomlNode); forward;

  { the value that the reader is at }
  function ValueNode: TTomlNode;
  var
    N: TTomlNode;
  begin
    case R.Token of
      ttString:
        begin
          N := NewNode(tvString);
          N.Str := R.AsString;
        end;
      ttInteger:
        begin
          N := NewNode(tvInteger);
          N.Int := R.AsInt64;
        end;
      ttFloat:
        begin
          N := NewNode(tvFloat);
          N.Dbl := R.AsDouble;
        end;
      ttBoolean:
        begin
          N := NewNode(tvBoolean);
          N.Bool := R.AsBoolean;
        end;
      ttDateTime:
        begin
          N := NewNode(R.DateTimeKind);
          N.DateTime := R.AsDateTime;
        end;
      ttBeginArray:
        begin
          N := NewNode(tvArray);
          while R.Read and (R.Token <> ttEndArray) do
            N.Append('', ValueNode);
        end;
      ttBeginInlineTable:
        begin
          N := NewNode(tvTable);
          while R.Read and (R.Token = ttKey) do
            ReadInto(N);
          { closed: nothing more can be added }
          N.Origin := toInline;
        end;
    else
      R.Error('expected a value');
      N := nil;
    end;
    Result := N;
  end;

  { the key the reader is at, and its value, into Table }
  procedure ReadInto(Table: TTomlNode);
  var
    K: TTomlStringArray;
    I, At: Integer;
    N, Child: TTomlNode;
    Last: string;
  begin
    K := R.Key;
    N := Table;
    for I := 0 to Length(K) - 2 do
    begin
      At := N.Find(K[I]);
      if At < 0 then
      begin
        Child := NewNode(tvTable);
        Child.Origin := toDotted;
        N.Append(K[I], Child);
      end
      else
      begin
        Child := N.Items[At];
        if (Child.Kind <> tvTable) or (Child.Origin in [toHeader, toInline]) then
          R.Error('''' + JoinKey(K, I) + ''' is not a table that can be added to');
        Child.Origin := toDotted;
      end;
      N := Child;
    end;
    Last := K[Length(K) - 1];
    if N.Find(Last) >= 0 then
      R.Error('''' + JoinKey(K, Length(K) - 1) + ''' is already defined');
    R.Read;
    N.Append(Last, ValueNode);
  end;

begin
  FreeNodes;
  FRoot := NewNode(tvTable);
  R := TTomlReader.Create(Text);
  try
    Section := FRoot;
    while R.Read do
      case R.Token of
        ttTable: Header(False);
        ttArrayTable: Header(True);
        ttKey: ReadInto(Section);
      else
        R.Error('expected a key or a table');
      end;
  finally
    R.Free;
  end;
end;

function TomlParse(const Text: string): TTomlDocument;
var
  D: TTomlDocument;
begin
  D := TTomlDocument.Create;
  try
    D.Load(Text);
  except
    D.Free;
    raise;
  end;
  Result := D;
end;

function TomlValid(const Text: string): Boolean;
begin
  try
    TomlParse(Text).Free;
    Result := True;
  except
    on ETomlError do
      Result := False;
  end;
end;

{ --- TTomlKey, TTomlValue --- }

class operator TTomlKey.:=(const S: string): TTomlKey;
begin
  Result.Name := S;
  Result.Index := -1;
end;

class operator TTomlKey.:=(I: Integer): TTomlKey;
begin
  Result.Name := '';
  Result.Index := I;
end;

function TTomlValue.Exists: Boolean;
begin
  Result := FNode <> nil;
end;

function TTomlValue.Kind: TTomlKind;
begin
  if FNode = nil then
    TomlError('the value is not there');
  Result := FNode.Kind;
end;

function TTomlValue.IsString: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = tvString);
end;

function TTomlValue.IsInteger: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = tvInteger);
end;

function TTomlValue.IsFloat: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = tvFloat);
end;

function TTomlValue.IsBoolean: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = tvBoolean);
end;

function TTomlValue.IsDateTime: Boolean;
begin
  Result := (FNode <> nil) and
            (FNode.Kind in [tvOffsetDateTime, tvLocalDateTime, tvLocalDate, tvLocalTime]);
end;

function TTomlValue.IsArray: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = tvArray);
end;

function TTomlValue.IsTable: Boolean;
begin
  Result := (FNode <> nil) and (FNode.Kind = tvTable);
end;

procedure TTomlValue.Need(K: TTomlKind);
begin
  if FNode = nil then
    TomlError('expected ' + TomlKindName(K) + ', but the value is not there');
  if FNode.Kind <> K then
    TomlError('expected ' + TomlKindName(K) + ', found ' + TomlKindName(FNode.Kind));
end;

function TTomlValue.AsString: string;
begin
  Need(tvString);
  Result := FNode.Str;
end;

function TTomlValue.AsInt64: Int64;
begin
  Need(tvInteger);
  Result := FNode.Int;
end;

function TTomlValue.AsDouble: Double;
begin
  if IsInteger then
    exit(FNode.Int);
  Need(tvFloat);
  Result := FNode.Dbl;
end;

function TTomlValue.AsBoolean: Boolean;
begin
  Need(tvBoolean);
  Result := FNode.Bool;
end;

function TTomlValue.AsDateTime: TTomlDateTime;
begin
  if not IsDateTime then
    Need(tvOffsetDateTime);
  Result := FNode.DateTime;
end;

function TTomlValue.AsStringDef(const Default: string): string;
begin
  if IsString then Result := FNode.Str else Result := Default;
end;

function TTomlValue.AsInt64Def(Default: Int64): Int64;
begin
  if IsInteger then Result := FNode.Int else Result := Default;
end;

function TTomlValue.AsDoubleDef(Default: Double): Double;
begin
  if IsFloat or IsInteger then Result := AsDouble else Result := Default;
end;

function TTomlValue.AsBooleanDef(Default: Boolean): Boolean;
begin
  if IsBoolean then Result := FNode.Bool else Result := Default;
end;

function TTomlValue.Count: Integer;
begin
  if FNode = nil then Result := 0 else Result := FNode.Count;
end;

function TTomlValue.Get(const Name: string): TTomlValue;
var
  At: Integer;
begin
  Result.FNode := nil;
  Result.FDoc := FDoc;
  if not IsTable then
    exit;
  At := FNode.Find(Name);
  if At >= 0 then
    Result.FNode := FNode.Items[At];
end;

function TTomlValue.TryGet(const Name: string; out V: TTomlValue): Boolean;
begin
  V := Get(Name);
  Result := V.Exists;
end;

function TTomlValue.Has(const Name: string): Boolean;
begin
  Result := Get(Name).Exists;
end;

function TTomlValue.At(I: Integer): TTomlValue;
begin
  Result.FNode := nil;
  Result.FDoc := FDoc;
  if (FNode <> nil) and (I >= 0) and (I < FNode.Count) then
    Result.FNode := FNode.Items[I];
end;

function TTomlValue.KeyAt(I: Integer): string;
begin
  Need(tvTable);
  if (I < 0) or (I >= FNode.Count) then
    TomlError('no member ' + IntToStr(I));
  Result := FNode.Names[I];
end;

function TTomlValue.GetItem(const K: TTomlKey): TTomlValue;
begin
  if K.Index < 0 then
    Result := Get(K.Name)
  else
    Result := At(K.Index);
end;

function TTomlValue.Path(const Dotted: string): TTomlValue;
var
  R: TTomlReader;
  K: TTomlStringArray;
  I, Index: Integer;
begin
  Result := Self;
  if Dotted = '' then
    exit;
  R := TTomlReader.Create(Dotted + '=0');
  try
    R.Read;
    K := R.Key;
  finally
    R.Free;
  end;
  for I := 0 to Length(K) - 1 do
    if Result.IsArray then
    begin
      if not TryStrToInt(K[I], Index) then
        Index := -1;
      Result := Result.At(Index);
    end
    else
      Result := Result.Get(K[I]);
end;

{ puts N in the table under Name, replacing what is there }
procedure TTomlValue.Slot(const Name: string; N: TTomlNode);
var
  At: Integer;
begin
  Need(tvTable);
  At := FNode.Find(Name);
  if At >= 0 then
    FNode.Items[At] := N
  else
    FNode.Append(Name, N);
end;

function TTomlValue.NewChild(K: TTomlKind): TTomlNode;
begin
  if FDoc = nil then
    TomlError('the value is not there');
  Result := FDoc.NewNode(K);
  Result.Origin := toHeader;
end;

procedure TTomlValue.Put(const Name: string; const S: string);
var
  N: TTomlNode;
begin
  N := NewChild(tvString);
  N.Str := S;
  Slot(Name, N);
end;

procedure TTomlValue.Put(const Name: string; I: Int64);
var
  N: TTomlNode;
begin
  N := NewChild(tvInteger);
  N.Int := I;
  Slot(Name, N);
end;

procedure TTomlValue.Put(const Name: string; D: Double);
var
  N: TTomlNode;
begin
  N := NewChild(tvFloat);
  N.Dbl := D;
  Slot(Name, N);
end;

procedure TTomlValue.Put(const Name: string; B: Boolean);
var
  N: TTomlNode;
begin
  N := NewChild(tvBoolean);
  N.Bool := B;
  Slot(Name, N);
end;

procedure TTomlValue.Put(const Name: string; const V: TTomlValue);
begin
  Need(tvTable);
  if V.FNode = nil then
    TomlError('the value to put is not there');
  Slot(Name, FDoc.Clone(V.FNode));
end;

procedure TTomlValue.PutDateTime(const Name: string; K: TTomlKind;
                                 const D: TTomlDateTime);
var
  N: TTomlNode;
begin
  if not (K in [tvOffsetDateTime, tvLocalDateTime, tvLocalDate, tvLocalTime]) then
    TomlError('not a date or time kind');
  N := NewChild(K);
  N.DateTime := D;
  Slot(Name, N);
end;

function TTomlValue.PutTable(const Name: string): TTomlValue;
var
  N: TTomlNode;
begin
  N := NewChild(tvTable);
  Slot(Name, N);
  Result := FDoc.Handle(N);
end;

function TTomlValue.PutArray(const Name: string): TTomlValue;
var
  N: TTomlNode;
begin
  N := NewChild(tvArray);
  Slot(Name, N);
  Result := FDoc.Handle(N);
end;

procedure TTomlValue.Add(const S: string);
var
  N: TTomlNode;
begin
  Need(tvArray);
  N := NewChild(tvString);
  N.Str := S;
  FNode.Append('', N);
end;

procedure TTomlValue.Add(I: Int64);
var
  N: TTomlNode;
begin
  Need(tvArray);
  N := NewChild(tvInteger);
  N.Int := I;
  FNode.Append('', N);
end;

procedure TTomlValue.Add(D: Double);
var
  N: TTomlNode;
begin
  Need(tvArray);
  N := NewChild(tvFloat);
  N.Dbl := D;
  FNode.Append('', N);
end;

procedure TTomlValue.Add(B: Boolean);
var
  N: TTomlNode;
begin
  Need(tvArray);
  N := NewChild(tvBoolean);
  N.Bool := B;
  FNode.Append('', N);
end;

procedure TTomlValue.Add(const V: TTomlValue);
begin
  Need(tvArray);
  if V.FNode = nil then
    TomlError('the value to add is not there');
  FNode.Append('', FDoc.Clone(V.FNode));
end;

function TTomlValue.AddTable: TTomlValue;
var
  N: TTomlNode;
begin
  Need(tvArray);
  N := NewChild(tvTable);
  FNode.Append('', N);
  Result := FDoc.Handle(N);
end;

function TTomlValue.AddArray: TTomlValue;
var
  N: TTomlNode;
begin
  Need(tvArray);
  N := NewChild(tvArray);
  FNode.Append('', N);
  Result := FDoc.Handle(N);
end;

function TTomlValue.Delete(const Name: string): Boolean;
var
  At: Integer;
begin
  Need(tvTable);
  At := FNode.Find(Name);
  Result := At >= 0;
  if Result then
    FNode.Delete(At);
end;

procedure TTomlValue.Remove(I: Integer);
begin
  Need(tvArray);
  if (I < 0) or (I >= FNode.Count) then
    TomlError('no element ' + IntToStr(I));
  FNode.Delete(I);
end;

{ an array that can be written as [[...]] sections }
function IsTableList(N: TTomlNode): Boolean;
var
  I: Integer;
begin
  if (N.Kind <> tvArray) or (N.Count = 0) then
    exit(False);
  for I := 0 to N.Count - 1 do
    if N.Items[I].Kind <> tvTable then
      exit(False);
  Result := True;
end;

{ N as the value after '=' (a table inline) }
procedure WriteNode(W: TTomlWriter; N: TTomlNode);
var
  I: Integer;
begin
  case N.Kind of
    tvString: W.Value(N.Str);
    tvInteger: W.Value(N.Int);
    tvFloat: W.Value(N.Dbl);
    tvBoolean: W.Value(N.Bool);
    tvArray:
      begin
        W.BeginArray;
        for I := 0 to N.Count - 1 do
          WriteNode(W, N.Items[I]);
        W.EndArray;
      end;
    tvTable:
      begin
        W.BeginInlineTable;
        for I := 0 to N.Count - 1 do
        begin
          W.Key(N.Names[I]);
          WriteNode(W, N.Items[I]);
        end;
        W.EndInlineTable;
      end;
  else
    W.DateTimeValue(N.Kind, N.DateTime);
  end;
end;

{ a table's lines, then its sub-tables' sections }
procedure WriteTable(W: TTomlWriter; N: TTomlNode; var Path: TTomlStringArray;
                     Depth: Integer);
var
  I, J, K: Integer;
  C, E: TTomlNode;
  Plain: Boolean;
begin
  for I := 0 to N.Count - 1 do
  begin
    C := N.Items[I];
    if (C.Kind = tvTable) or IsTableList(C) then
      continue;
    W.Key(N.Names[I]);
    WriteNode(W, C);
  end;
  for I := 0 to N.Count - 1 do
  begin
    C := N.Items[I];
    if (C.Kind <> tvTable) and not IsTableList(C) then
      continue;
    SetLength(Path, Depth + 1);
    Path[Depth] := N.Names[I];
    if C.Kind = tvTable then
    begin
      { a table that only holds tables needs no header of its own }
      Plain := C.Count = 0;
      for K := 0 to C.Count - 1 do
        if (C.Items[K].Kind <> tvTable) and not IsTableList(C.Items[K]) then
          Plain := True;
      if Plain then
        W.Table(Path);
      WriteTable(W, C, Path, Depth + 1);
    end
    else
      for J := 0 to C.Count - 1 do
      begin
        E := C.Items[J];
        SetLength(Path, Depth + 1);
        W.ArrayTable(Path);
        WriteTable(W, E, Path, Depth + 1);
      end;
    SetLength(Path, Depth);
  end;
end;

procedure TTomlValue.WriteTo(W: TTomlWriter);
begin
  if FNode = nil then
    TomlError('the value is not there');
  WriteNode(W, FNode);
end;

function TTomlValue.ToToml: string;
var
  W: TTomlWriter;
  Path: TTomlStringArray;
begin
  if FNode = nil then
    TomlError('the value is not there');
  W := TTomlWriter.Create;
  try
    if FNode.Kind = tvTable then
    begin
      SetLength(Path, 0);
      WriteTable(W, FNode, Path, 0);
    end
    else
      WriteNode(W, FNode);
    Result := W.Text;
  finally
    W.Free;
  end;
end;

function TomlItems(const V: TTomlValue): iterator TTomlValue;
var
  I: Integer;
begin
  for I := 0 to V.Count - 1 do
    yield V.At(I);
end;

function TomlMembers(const V: TTomlValue): iterator TTomlMember;
var
  I: Integer;
  M: TTomlMember;
begin
  if not V.IsTable then
    exit;
  for I := 0 to V.Count - 1 do
  begin
    M.Key := V.KeyAt(I);
    M.Value := V.At(I);
    yield M;
  end;
end;

{ --- writing --- }

function TomlQuote(const S: string): string;
var
  I, Start: Integer;
  E: string;
begin
  Result := '"';
  Start := 1;
  for I := 1 to Length(S) do
  begin
    case S[I] of
      '"': E := '\"';
      '\': E := '\\';
      #8: E := '\b';
      #9: E := '\t';
      #10: E := '\n';
      #12: E := '\f';
      #13: E := '\r';
      #0..#7, #11, #14..#31, #127: E := '\u00' + IntToHex(Ord(S[I]), 2);
    else
      continue;
    end;
    Result := Result + Copy(S, Start, I - Start) + E;
    Start := I + 1;
  end;
  Result := Result + Copy(S, Start, Length(S) - Start + 1) + '"';
end;

function TomlQuoteKey(const S: string): string;
var
  I: Integer;
begin
  if S = '' then
    exit('""');
  for I := 1 to Length(S) do
    if not IsBareChar(S[I]) then
      exit(TomlQuote(S));
  Result := S;
end;

function Padded(V, Width: Integer): string;
begin
  Result := IntToStr(V);
  while Length(Result) < Width do
    Result := '0' + Result;
end;

function TomlDateTimeStr(K: TTomlKind; const D: TTomlDateTime): string;
var
  F: string;
  Off: Integer;
begin
  Result := '';
  if K <> tvLocalTime then
    Result := Padded(D.Year, 4) + '-' + Padded(D.Month, 2) + '-' + Padded(D.Day, 2);
  if K = tvLocalDate then
    exit;
  if Result <> '' then
    Result := Result + 'T';
  Result := Result + Padded(D.Hour, 2) + ':' + Padded(D.Minute, 2) + ':' +
            Padded(D.Second, 2);
  if D.Nanosecond <> 0 then
  begin
    F := Padded(D.Nanosecond, 9);
    while F[Length(F)] = '0' do
      SetLength(F, Length(F) - 1);
    Result := Result + '.' + F;
  end;
  if K <> tvOffsetDateTime then
    exit;
  Off := D.OffsetMinutes;
  if Off = 0 then
    exit(Result + 'Z');
  if Off < 0 then
  begin
    Result := Result + '-';
    Off := -Off;
  end
  else
    Result := Result + '+';
  Result := Result + Padded(Off div 60, 2) + ':' + Padded(Off mod 60, 2);
end;

procedure TTomlWriter.Put(const S: string);
var
  I: Integer;
begin
  if FLen + Length(S) > Length(FBuf) then
    SetLength(FBuf, (FLen + Length(S)) * 2 + 64);
  for I := 1 to Length(S) do
    FBuf[FLen + I - 1] := S[I];
  Inc(FLen, Length(S));
end;

{ the comma between the elements of an array }
procedure TTomlWriter.BeforeValue;
begin
  if FAfterKey then
    FAfterKey := False
  else if (FDepth > 0) and not FOpen[FDepth - 1] then
  begin
    if FCount[FDepth - 1] > 0 then
      Put(', ');
    Inc(FCount[FDepth - 1]);
  end;
end;

{ the end of a key = value line }
procedure TTomlWriter.AfterValue;
begin
  if FDepth = 0 then
    Put(#10);
end;

procedure TTomlWriter.Push(IsTable: Boolean);
begin
  if FDepth >= Length(FOpen) then
  begin
    SetLength(FOpen, FDepth * 2 + 8);
    SetLength(FCount, FDepth * 2 + 8);
  end;
  FOpen[FDepth] := IsTable;
  FCount[FDepth] := 0;
  Inc(FDepth);
end;

procedure TTomlWriter.Header(const Path: array of string; const Left, Right: string);
var
  I: Integer;
begin
  if FLen > 0 then
    Put(#10);
  Put(Left);
  for I := 0 to High(Path) do
  begin
    if I > 0 then
      Put('.');
    Put(TomlQuoteKey(Path[I]));
  end;
  Put(Right + #10);
end;

procedure TTomlWriter.Table(const Path: array of string);
begin
  Header(Path, '[', ']');
end;

procedure TTomlWriter.ArrayTable(const Path: array of string);
begin
  Header(Path, '[[', ']]');
end;

procedure TTomlWriter.Key(const K: string);
begin
  if (FDepth > 0) and FOpen[FDepth - 1] then
  begin
    if FCount[FDepth - 1] > 0 then
      Put(', ')
    else
      Put(' ');
    Inc(FCount[FDepth - 1]);
  end;
  Put(TomlQuoteKey(K) + ' = ');
  FAfterKey := True;
end;

procedure TTomlWriter.Value(const S: string);
begin
  BeforeValue;
  Put(TomlQuote(S));
  AfterValue;
end;

procedure TTomlWriter.Value(I: Int64);
begin
  BeforeValue;
  Put(IntToStr(I));
  AfterValue;
end;

procedure TTomlWriter.Value(D: Double);
var
  S: string;
begin
  BeforeValue;
  if D <> D then
    S := 'nan'
  else if (D <> 0) and (D + D = D) then
  begin
    if D > 0 then S := 'inf' else S := '-inf';
  end
  else
  begin
    S := JsonFloat(D);
    { (it must not read back as an integer) }
    if (Pos('.', S) = 0) and (Pos('e', S) = 0) then
      S := S + '.0';
  end;
  Put(S);
  AfterValue;
end;

procedure TTomlWriter.Value(B: Boolean);
begin
  BeforeValue;
  if B then Put('true') else Put('false');
  AfterValue;
end;

procedure TTomlWriter.DateTimeValue(K: TTomlKind; const D: TTomlDateTime);
begin
  BeforeValue;
  Put(TomlDateTimeStr(K, D));
  AfterValue;
end;

procedure TTomlWriter.BeginArray;
begin
  BeforeValue;
  Put('[');
  Push(False);
end;

procedure TTomlWriter.EndArray;
begin
  Dec(FDepth);
  Put(']');
  AfterValue;
end;

procedure TTomlWriter.BeginInlineTable;
begin
  BeforeValue;
  Put('{');
  Push(True);
end;

procedure TTomlWriter.EndInlineTable;
begin
  Dec(FDepth);
  if FCount[FDepth] > 0 then
    Put(' ');
  Put('}');
  AfterValue;
end;

function TTomlWriter.Text: string;
var
  I: Integer;
begin
  SetLength(Result, FLen);
  for I := 1 to FLen do
    Result[I] := FBuf[I - 1];
end;

end.
