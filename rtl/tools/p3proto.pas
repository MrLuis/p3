{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* p3proto - Pascal from .proto files (Protocol Buffers, proto3), for the unit
  protobuf. It comes with the unit library, as source: build it once,

    p3 --mode=objfpc -O1 lib/pascal/tools/p3proto.pas -o p3proto

  and run it when a .proto file changes. What it writes is meant to be kept
  with the program's source.

    p3proto [-I DIR]... [--out=DIR] FILE.proto...

  -I: where files and their imports are looked for (the current directory if
  there is none). For  shop/order.proto  it writes the unit  shop_order_pb  in
  DIR/shop_order_pb.pas. The files that it imports have their own units, and
  are translated when they are named too; those of google/protobuf that are in
  the unit library (timestamp, duration, empty, any, wrappers, struct,
  field_mask) and google/rpc/status.proto need nothing.

  What is written, for  package shop:

    message Order.Line      class TOrder_Line, a TProtoMessage
    int32 line_count = 1;   LineCount: Integer
    Line first = 2;         First: TOrder_Line owned (nil: not there)
    optional int32 x = 3;   property X, HasX and ClearX (setting X, it is there)
    repeated string s = 4;  S: array of string
    map<string, int32> m    M: array of TOrder_MEntry owned (Key and Value; if a
                            key is there twice the last one counts, which is
                            the one FindM finds)
    oneof kind { A a = 5; } property A (setting it clears the others), KindCase:
                            Order_Kind_A (5) or Order_Kind_None (0), ClearKind
    enum Color { RED = 0; } TColor = Integer and the constant RED; one inside
                            the message Order: TOrder_Color and Order_RED

  Names that Pascal could not take (its words, the members of TProtoMessage,
  two that differ in their case only) end in _. Comments are kept. A field
  called parent, owner, prev, back, container or outer that is a message gives
  the compiler's warning for a pointer back to the owner (--Wno-owned-backref):
  it owns the message put there, which cannot be one that this one is in.

  The same file always gives the same bytes. An error is written as
  FILE:LINE:COL: error: ..., and nothing is written then (exit code 1). *)
program p3proto;

{$H+}

uses sysutils, classes;

const
  MaxField = 536870911;
  MaxNesting = 32;

  { the files that need not be on the disk (their units are in the library) }
  KnownCount = 8;
  KnownNames: array[1..KnownCount] of string = (
    'google/protobuf/any.proto', 'google/protobuf/duration.proto',
    'google/protobuf/empty.proto', 'google/protobuf/field_mask.proto',
    'google/protobuf/struct.proto', 'google/protobuf/timestamp.proto',
    'google/protobuf/wrappers.proto', 'google/rpc/status.proto');
  KnownAny: AnsiString = Embed('../proto/google/protobuf/any.proto');
  KnownDuration: AnsiString = Embed('../proto/google/protobuf/duration.proto');
  KnownEmpty: AnsiString = Embed('../proto/google/protobuf/empty.proto');
  KnownFieldMask: AnsiString = Embed('../proto/google/protobuf/field_mask.proto');
  KnownStruct: AnsiString = Embed('../proto/google/protobuf/struct.proto');
  KnownTimestamp: AnsiString = Embed('../proto/google/protobuf/timestamp.proto');
  KnownWrappers: AnsiString = Embed('../proto/google/protobuf/wrappers.proto');
  KnownStatus: AnsiString = Embed('../proto/google/rpc/status.proto');

type
  { the message is the whole line that is printed }
  ETranslate = class(Exception)
    Text: string;                { (Message holds 255 characters: paths are longer) }
    constructor Create(const Why: string);
  end;

  TTokenKind = (tkEnd, tkIdent, tkInt, tkFloat, tkString, tkSymbol);
  TToken = record
    Kind: TTokenKind;
    Text: string;               { a string's: its value }
    Int: QWord;
    Line, Col: Integer;
    Lead: string;               { the comment before it, a line each }
    Trail: string;              { the comment after the token before, on its line }
  end;

  { the types that are not messages or enumerations }
  TScalar = (scNone, scDouble, scFloat, scInt32, scInt64, scUInt32, scUInt64,
             scSInt32, scSInt64, scFixed32, scFixed64, scSFixed32, scSFixed64,
             scBool, scString, scBytes);

  TSymbolKind = (syPackage, syMessage, syEnum, syField, syOneof, syValue,
                 syService, syMethod);

  TSourceFile = class;
  TMessage = class;
  TEnum = class;

  { whatever has a name }
  TSymbol = class
  public
    Kind: TSymbolKind;
    Name, Full: string;         { Full: with the package, without a first dot }
    Source: TSourceFile;        { nil for a package }
    Line, Col: Integer;
    Comment: string;
    Deprecated: Boolean;
    PasName: string;
    Next: TSymbol;              { in its bucket }
  end;

  { a type as it was written, and what it turned out to be }
  TTypeRef = record
    Text: string;
    Line, Col: Integer;
    Scalar: TScalar;
    Message: TMessage;
    Enum: TEnum;
  end;

  TOneof = class(TSymbol)
  public
    ConstPrefix: string;        { of its case constants }
  end;

  TField = class(TSymbol)
  public
    Number: Integer;
    TypeRef: TTypeRef;
    IsRepeated, IsOptional, IsMap: Boolean;
    PackedSaid, PackedValue: Boolean;
    Oneof: TOneof;
  end;

  TFields = array of TField;

  TRange = record
    First, Last: Int64;
  end;

  TMessage = class(TSymbol)
  public
    Fields: TFields;            { as they come in the file }
    Oneofs: array of TOneof;
    IsEntry: Boolean;           { of a map }
    ReservedRanges: array of TRange;
    ReservedNames: array of string;
  end;

  TValue = class(TSymbol)
  public
    Number: Integer;
  end;

  TEnum = class(TSymbol)
  public
    Values: array of TValue;
    AllowAlias: Boolean;
    ReservedRanges: array of TRange;
    ReservedNames: array of string;
  end;

  TMethod = class(TSymbol)
  public
    { its name in the class for servers (and Handle + it there), and in the
      one for clients; the types of its streams at both ends }
    ServerName, ClientName, ServerStream, ClientStream: string;
    Input, Output: TTypeRef;
    ClientStreams, ServerStreams: Boolean;
  end;

  TService = class(TSymbol)
  public
    ServerClass, ClientClass, NameConst: string;
    Methods: array of TMethod;
  end;

  TImport = record
    Source: TSourceFile;        { nil: descriptor.proto, which is not read }
    IsPublic: Boolean;
  end;

  TSourceFile = class
  public
    Name: string;               { as it is imported }
    Path: string;               { as it is in errors }
    Text: string;
    Package: string;
    UnitName: string;
    Imports: array of TImport;
    Messages: array of TMessage;  { nested ones too, after the one they are in }
    Enums: array of TEnum;
    Services: array of TService;
    Reading: Boolean;           { it is being read: an import of it is a cycle }
    Named: Boolean;             { its Pascal names were made }
  end;

var
  Roots: array of string;
  OutDir: string = '';
  WithServices: Boolean = true;
  Files: array of TSourceFile;
  Buckets: array[0..4095] of TSymbol;

{ ---- small things ---- }

function InSet(const S, List: string): Boolean;
begin
  Result := Pos(' ' + S + ' ', List) > 0;
end;

function IsLetter(C: Char): Boolean;
begin
  Result := (C in ['a'..'z', 'A'..'Z', '_']);
end;

function IsDigit(C: Char): Boolean;
begin
  Result := C in ['0'..'9'];
end;

constructor ETranslate.Create(const Why: string);
begin
  inherited Create(Why);
  Text := Why;
end;

procedure Stop(F: TSourceFile; Line, Col: Integer; const Why: string);
begin
  raise ETranslate.Create(F.Path + ':' + IntToStr(Line) + ':' + IntToStr(Col) +
                          ': error: ' + Why);
end;

{ ---- the names of all files ---- }

function BucketOf(const Full: string): Integer;
var
  i: Integer;
  h: Cardinal;
begin
  h := 5381;
  for i := 1 to Length(Full) do
    h := (h * 33 + Cardinal(Ord(Full[i]))) and $FFFFFF;
  Result := Integer(h and 4095);
end;

function Lookup(const Full: string): TSymbol;
begin
  Result := Buckets[BucketOf(Full)];
  while (Result <> nil) and (Result.Full <> Full) do
    Result := Result.Next;
end;

procedure AddSymbol(S: TSymbol);
var
  b: Integer;
begin
  b := BucketOf(S.Full);
  S.Next := Buckets[b];
  Buckets[b] := S;
end;

function Join(const Scope, Name: string): string;
begin
  if Scope = '' then
    Result := Name
  else
    Result := Scope + '.' + Name;
end;

{ S is declared, with the name Name, in Scope }
procedure Declare(S: TSymbol; F: TSourceFile; const Scope, Name: string);
var
  old: TSymbol;
  where: string;
begin
  S.Name := Name;
  S.Full := Join(Scope, Name);
  S.Source := F;
  old := Lookup(S.Full);
  if old <> nil then
  begin
    where := '';
    if (old.Source <> nil) and (old.Source <> F) then
      where := ' in ' + old.Source.Path
    else if old.Source <> nil then
      where := ' in line ' + IntToStr(old.Line);
    if old.Kind = syPackage then
      where := ' as a package';
    Stop(F, S.Line, S.Col, '"' + S.Full + '" is already defined' + where);
  end;
  AddSymbol(S);
end;

{ ---- reading tokens ---- }

type
  TLexer = class
  private
    FFile: TSourceFile;
    FText: string;
    FPos: Integer;              { the next character, from 1 }
    FLine, FLineStart: Integer;
    function Peek(N: Integer = 0): Char;
    function Col: Integer;
    procedure Bad(const Why: string);
    procedure Take;             { one character, counting lines }
    function LineComment: string;
    function BlockComment: string;
    procedure Blanks;
    procedure ReadNumber;
    procedure ReadString;
  public
    Tok: TToken;
    constructor Create(F: TSourceFile);
    procedure Next;
    procedure Fail(const Why: string);     { at the token }
    function Found: string;                { the token, for an error }
    procedure Expect(const What: string);
    function IsSym(const S: string): Boolean;
    function IsWord(const S: string): Boolean;
    procedure Symbol(const S: string);     { it has to be S: past it }
    function Accept(const S: string): Boolean;
    function Ident(const What: string): string;
    function AcceptWord(const S: string): Boolean;
    { the string at the token: strings one after the other are one }
    function Quoted: string;
    function FollowedBy(C: Char): Boolean; { the next character that is not blank }
  end;

constructor TLexer.Create(F: TSourceFile);
begin
  FFile := F;
  FText := F.Text;
  FPos := 1;
  FLine := 1;
  FLineStart := 1;
  { a byte order mark }
  if Copy(FText, 1, 3) = #$EF#$BB#$BF then
  begin
    FPos := 4;
    FLineStart := 4;
  end;
  Next;
end;

function TLexer.Peek(N: Integer): Char;
begin
  if FPos + N <= Length(FText) then
    Result := FText[FPos + N]
  else
    Result := #0;
end;

function TLexer.Col: Integer;
begin
  Result := FPos - FLineStart + 1;
end;

procedure TLexer.Bad(const Why: string);
begin
  Stop(FFile, FLine, Col, Why);
end;

procedure TLexer.Take;
begin
  if FText[FPos] = #10 then
  begin
    FLine := FLine + 1;
    FLineStart := FPos + 1;
  end;
  FPos := FPos + 1;
end;

function TrimEnd(const S: string): string;
var
  n: Integer;
begin
  n := Length(S);
  while (n > 0) and (S[n] in [' ', #9, #13]) do
    n := n - 1;
  Result := Copy(S, 1, n);
end;

{ the text after // }
function TLexer.LineComment: string;
var
  start: Integer;
begin
  FPos := FPos + 2;
  start := FPos;
  while (FPos <= Length(FText)) and (FText[FPos] <> #10) do
    FPos := FPos + 1;
  Result := TrimEnd(Copy(FText, start, FPos - start)) + #10;
end;

{ the lines of a block comment, without the stars they start with }
function TLexer.BlockComment: string;
var
  line, col0: Integer;
  s, one: string;
  i: Integer;
begin
  line := FLine;
  col0 := Col;
  FPos := FPos + 2;
  s := '';
  while not ((Peek = '*') and (Peek(1) = '/')) do
  begin
    if FPos > Length(FText) then
      Stop(FFile, line, col0, 'a comment that does not end');
    s := s + FText[FPos];
    Take;
  end;
  FPos := FPos + 2;
  Result := '';
  one := '';
  for i := 1 to Length(s) + 1 do
    if (i > Length(s)) or (s[i] = #10) then
    begin
      one := TrimEnd(one);
      if line > 0 then
        line := -1              { the first line: as it is }
      else
      begin
        one := TrimLeft(one);
        if Copy(one, 1, 1) = '*' then
          Delete(one, 1, 1)
        else if one <> '' then
          one := ' ' + one;
      end;
      if (one <> '') and (one <> '*') then
        Result := Result + one + #10;
      one := '';
    end
    else
      one := one + s[i];
end;

{ blanks and comments: which of these belong to the token before (they start in
  its line) and which to the next one (no empty line between) }
procedure TLexer.Blanks;
var
  last: Integer;               { the line of the token before }
  s: string;
  first: Boolean;
begin
  last := FLine;
  first := FPos <= 4;
  Tok.Lead := '';
  Tok.Trail := '';
  while FPos <= Length(FText) do
    case FText[FPos] of
      ' ', #9, #13, #12, #11: FPos := FPos + 1;
      #10:
        begin
          Take;
          { an empty line: what was said before it is about something else }
          while (FPos <= Length(FText)) and (FText[FPos] in [' ', #9, #13]) do
            FPos := FPos + 1;
          if Peek = #10 then
            Tok.Lead := '';
        end;
      '/':
        begin
          if not (Peek(1) in ['/', '*']) then
            exit;
          if (FLine = last) and not first then
            last := -1
          else
            last := 0;
          if Peek(1) = '/' then
            s := LineComment
          else
            s := BlockComment;
          if last = -1 then
            Tok.Trail := Tok.Trail + s
          else
            Tok.Lead := Tok.Lead + s;
        end;
    else
      exit;
    end;
end;

procedure TLexer.ReadNumber;
var
  start: Integer;
  base, d: Integer;
begin
  start := FPos;
  Tok.Kind := tkInt;
  Tok.Int := 0;
  base := 10;
  if (Peek = '0') and (Peek(1) in ['x', 'X']) then
  begin
    base := 16;
    FPos := FPos + 2;
    if not (Peek in ['0'..'9', 'a'..'f', 'A'..'F']) then
      Bad('a hexadecimal number without digits');
  end
  else if (Peek = '0') and IsDigit(Peek(1)) then
    base := 8;
  while Peek in ['0'..'9', 'a'..'f', 'A'..'F'] do
  begin
    case Peek of
      '0'..'9': d := Ord(Peek) - Ord('0');
      'a'..'f': d := Ord(Peek) - Ord('a') + 10;
    else
      d := Ord(Peek) - Ord('A') + 10;
    end;
    if (base = 10) and (d > 9) then
      break;
    if d >= base then
      Bad('a digit that an octal number does not have');
    if Tok.Int > (High(QWord) - QWord(d)) div QWord(base) then
      Stop(FFile, Tok.Line, Tok.Col, 'a number that is too large');
    Tok.Int := Tok.Int * QWord(base) + QWord(d);
    FPos := FPos + 1;
  end;
  if (base <> 16) and (Peek in ['.', 'e', 'E']) then
  begin
    Tok.Kind := tkFloat;
    if Peek = '.' then
    begin
      FPos := FPos + 1;
      while IsDigit(Peek) do
        FPos := FPos + 1;
    end;
    if Peek in ['e', 'E'] then
    begin
      FPos := FPos + 1;
      if Peek in ['+', '-'] then
        FPos := FPos + 1;
      if not IsDigit(Peek) then
        Bad('an exponent without digits');
      while IsDigit(Peek) do
        FPos := FPos + 1;
    end;
    if Peek in ['f', 'F'] then
      FPos := FPos + 1;
  end;
  if IsLetter(Peek) or IsDigit(Peek) then
    Bad('a number that ends in a letter');
  Tok.Text := Copy(FText, start, FPos - start);
end;

{ (what is in a string is only looked at in import, syntax and reserved) }
procedure TLexer.ReadString;
var
  quote, c: Char;
  n, d: Integer;
begin
  Tok.Kind := tkString;
  Tok.Text := '';
  quote := Peek;
  FPos := FPos + 1;
  while Peek <> quote do
  begin
    c := Peek;
    if (FPos > Length(FText)) or (c = #10) then
      Stop(FFile, Tok.Line, Tok.Col, 'a string that does not end in its line');
    FPos := FPos + 1;
    if c = '\' then
    begin
      c := Peek;
      FPos := FPos + 1;
      case c of
        'n': c := #10;
        't': c := #9;
        'r': c := #13;
        'a': c := #7;
        'b': c := #8;
        'f': c := #12;
        'v': c := #11;
        '\', '''', '"', '?': ;
        '0'..'7':
          begin
            d := Ord(c) - Ord('0');
            n := 1;
            while (n < 3) and (Peek in ['0'..'7']) do
            begin
              d := d * 8 + Ord(Peek) - Ord('0');
              n := n + 1;
              FPos := FPos + 1;
            end;
            c := Chr(d and 255);
          end;
        'x', 'X':
          begin
            d := 0;
            n := 0;
            while (n < 2) and (Peek in ['0'..'9', 'a'..'f', 'A'..'F']) do
            begin
              d := d * 16 + StrToInt('$' + Peek);
              n := n + 1;
              FPos := FPos + 1;
            end;
            if n = 0 then
              Bad('\x without digits');
            c := Chr(d);
          end;
        'u', 'U':
          { (its digits stay as they are: no name has them) }
          Tok.Text := Tok.Text + '\';
      else
        FPos := FPos - 1;
        Bad('an escape that does not exist');
      end;
    end;
    Tok.Text := Tok.Text + c;
  end;
  FPos := FPos + 1;
end;

procedure TLexer.Next;
var
  start: Integer;
begin
  Blanks;
  Tok.Line := FLine;
  Tok.Col := Col;
  Tok.Int := 0;
  if FPos > Length(FText) then
  begin
    Tok.Kind := tkEnd;
    Tok.Text := '';
    exit;
  end;
  case FText[FPos] of
    'a'..'z', 'A'..'Z', '_':
      begin
        start := FPos;
        while IsLetter(Peek) or IsDigit(Peek) do
          FPos := FPos + 1;
        Tok.Kind := tkIdent;
        Tok.Text := Copy(FText, start, FPos - start);
      end;
    '0'..'9': ReadNumber;
    '"', '''': ReadString;
    '.':
      if IsDigit(Peek(1)) then
        ReadNumber
      else
      begin
        Tok.Kind := tkSymbol;
        Tok.Text := '.';
        FPos := FPos + 1;
      end;
    #33, #35..#38, #40..#45, '/', ':'..'@', '['..'^', '`', '{'..'~':
      begin
        Tok.Kind := tkSymbol;
        Tok.Text := FText[FPos];
        FPos := FPos + 1;
      end;
  else
    Bad('a character that cannot be here');
  end;
end;

procedure TLexer.Fail(const Why: string);
begin
  Stop(FFile, Tok.Line, Tok.Col, Why);
end;

function TLexer.Found: string;
begin
  case Tok.Kind of
    tkEnd: Result := 'the end of the file';
    tkString: Result := 'a string';
  else
    Result := '"' + Tok.Text + '"';
  end;
end;

procedure TLexer.Expect(const What: string);
begin
  Fail('expected ' + What + ', found ' + Found);
end;

function TLexer.IsSym(const S: string): Boolean;
begin
  Result := (Tok.Kind = tkSymbol) and (Tok.Text = S);
end;

function TLexer.IsWord(const S: string): Boolean;
begin
  Result := (Tok.Kind = tkIdent) and (Tok.Text = S);
end;

procedure TLexer.Symbol(const S: string);
begin
  if not IsSym(S) then
    Expect('"' + S + '"');
  Next;
end;

function TLexer.Accept(const S: string): Boolean;
begin
  Result := IsSym(S);
  if Result then
    Next;
end;

function TLexer.Quoted: string;
begin
  Result := '';
  while Tok.Kind = tkString do
  begin
    Result := Result + Tok.Text;
    Next;
  end;
end;

function TLexer.AcceptWord(const S: string): Boolean;
begin
  Result := IsWord(S);
  if Result then
    Next;
end;

function TLexer.Ident(const What: string): string;
begin
  if Tok.Kind <> tkIdent then
    Expect(What);
  Result := Tok.Text;
  Next;
end;

function TLexer.FollowedBy(C: Char): Boolean;
var
  p: Integer;
begin
  p := FPos;
  while (p <= Length(FText)) and (FText[p] in [' ', #9, #10, #13]) do
    p := p + 1;
  Result := (p <= Length(FText)) and (FText[p] = C);
end;

{ ---- the parser ---- }

const
  Descriptor = 'google/protobuf/descriptor.proto';

function LoadFile(const Name: string; From: TSourceFile; Line, Col: Integer): TSourceFile; forward;

type
  { an option's value: a word, a number or a string (its text), or something in
    braces ('{') }
  TParser = class
  private
    L: TLexer;
    F: TSourceFile;
    FNesting: Integer;
    procedure SkipBraces;
    procedure ReadOption(out Name, Value: string);
    function BoolOption(const Name, Value: string; Line, Col: Integer): Boolean;
    function DottedName(const What: string): string;
    function ReadType: TTypeRef;
    function ReadNumber(const What: string; Low, High: Int64): Int64;
    procedure ReadReserved(M: TMessage; E: TEnum);
    procedure FieldRest(Fd: TField; M: TMessage; const Lead: string);
    procedure ReadField(M: TMessage; O: TOneof);
    procedure ReadMap(M: TMessage);
    procedure ReadOneof(M: TMessage);
    procedure ReadMessage(const Scope: string);
    procedure ReadEnum(const Scope: string);
    procedure ReadExtend;
    procedure ReadService;
    procedure ReadRpc(S: TService);
    procedure ReadImport;
    procedure ReadPackage;
    procedure Statement(const What: string);
  public
    constructor Create(AFile: TSourceFile);
    procedure Run;
  end;

constructor TParser.Create(AFile: TSourceFile);
begin
  F := AFile;
  L := TLexer.Create(AFile);
end;

{ from an opening brace to the one that closes it }
procedure TParser.SkipBraces;
var
  depth, line, col: Integer;
begin
  line := L.Tok.Line;
  col := L.Tok.Col;
  depth := 0;
  repeat
    if L.Tok.Kind = tkEnd then
      Stop(F, line, col, 'a "{" that is not closed');
    if L.IsSym('{') then
      depth := depth + 1
    else if L.IsSym('}') then
      depth := depth - 1;
    L.Next;
  until depth = 0;
end;

{ after "option" or "[" or ",": name = value }
procedure TParser.ReadOption(out Name, Value: string);
begin
  Name := '';
  repeat
    if L.Accept('(') then
    begin
      Name := Name + '(';
      if L.Accept('.') then
        Name := Name + '.';
      Name := Name + DottedName('the name of an option') + ')';
      L.Symbol(')');
    end
    else
      Name := Name + L.Ident('the name of an option');
    if not L.IsSym('.') then
      break;
    L.Next;
    Name := Name + '.';
  until false;
  L.Symbol('=');
  Value := '';
  if L.IsSym('{') then
  begin
    SkipBraces;
    Value := '{';
    exit;
  end;
  if L.IsSym('-') or L.IsSym('+') then
  begin
    Value := L.Tok.Text;
    L.Next;
  end;
  case L.Tok.Kind of
    tkString:
      while L.Tok.Kind = tkString do    { strings one after the other are one }
      begin
        Value := Value + L.Tok.Text;
        L.Next;
      end;
    tkInt, tkFloat:
      begin
        Value := Value + L.Tok.Text;
        L.Next;
      end;
    tkIdent: Value := Value + DottedName('a value');
  else
    L.Expect('the value of the option');
  end;
end;

function TParser.BoolOption(const Name, Value: string; Line, Col: Integer): Boolean;
begin
  if (Value <> 'true') and (Value <> 'false') then
    Stop(F, Line, Col, 'the option "' + Name + '" is true or false');
  Result := Value = 'true';
end;

function TParser.DottedName(const What: string): string;
begin
  Result := L.Ident(What);
  while L.Accept('.') do
    Result := Result + '.' + L.Ident('a name after the "."');
end;

function ScalarOf(const S: string): TScalar;
begin
  Result := case S of
    'double': scDouble;
    'float': scFloat;
    'int32': scInt32;
    'int64': scInt64;
    'uint32': scUInt32;
    'uint64': scUInt64;
    'sint32': scSInt32;
    'sint64': scSInt64;
    'fixed32': scFixed32;
    'fixed64': scFixed64;
    'sfixed32': scSFixed32;
    'sfixed64': scSFixed64;
    'bool': scBool;
    'string': scString;
    'bytes': scBytes;
  else
    scNone;
  end;
end;

function TParser.ReadType: TTypeRef;
begin
  Result.Line := L.Tok.Line;
  Result.Col := L.Tok.Col;
  Result.Message := nil;
  Result.Enum := nil;
  Result.Text := '';
  if L.Accept('.') then
    Result.Text := '.';
  Result.Text := Result.Text + DottedName('a type');
  Result.Scalar := ScalarOf(Result.Text);
end;

function TParser.ReadNumber(const What: string; Low, High: Int64): Int64;
var
  neg: Boolean;
  line, col: Integer;
begin
  line := L.Tok.Line;
  col := L.Tok.Col;
  neg := L.Accept('-');
  if L.Tok.Kind <> tkInt then
    L.Expect(What);
  if (L.Tok.Int > QWord($100000000)) then
    Stop(F, line, col, What + ' is from ' + IntToStr(Low) + ' to ' + IntToStr(High));
  Result := Int64(L.Tok.Int);
  if neg then
    Result := -Result;
  if (Result < Low) or (Result > High) then
    Stop(F, line, col, What + ' is from ' + IntToStr(Low) + ' to ' + IntToStr(High));
  L.Next;
end;

{ reserved 2, 9 to 11, 40 to max;  reserved "foo", "bar"; }
procedure TParser.ReadReserved(M: TMessage; E: TEnum);
var
  r: TRange;
  low, high: Int64;
  what, name: string;
  n, line, col: Integer;
begin
  L.Next;
  if L.Tok.Kind = tkString then
    repeat
      if L.Tok.Kind <> tkString then
        L.Expect('a name in quotes');
      name := L.Quoted;
      if M <> nil then
      begin
        n := Length(M.ReservedNames);
        SetLength(M.ReservedNames, n + 1);
        M.ReservedNames[n] := name;
      end
      else
      begin
        n := Length(E.ReservedNames);
        SetLength(E.ReservedNames, n + 1);
        E.ReservedNames[n] := name;
      end;
    until not L.Accept(',')
  else
  begin
    if M <> nil then
    begin
      low := 1;
      high := MaxField;
      what := 'a field number';
    end
    else
    begin
      low := -2147483648;
      high := 2147483647;
      what := 'the value of an enumeration';
    end;
    repeat
      r.First := ReadNumber(what, low, high);
      r.Last := r.First;
      if L.AcceptWord('to') then
        if L.AcceptWord('max') then
          r.Last := high
        else
        begin
          line := L.Tok.Line;
          col := L.Tok.Col;
          r.Last := ReadNumber(what, low, high);
          if r.Last < r.First then
            Stop(F, line, col, 'a range that ends before it starts');
        end;
      if M <> nil then
      begin
        n := Length(M.ReservedRanges);
        SetLength(M.ReservedRanges, n + 1);
        M.ReservedRanges[n] := r;
      end
      else
      begin
        n := Length(E.ReservedRanges);
        SetLength(E.ReservedRanges, n + 1);
        E.ReservedRanges[n] := r;
      end;
    until not L.Accept(',');
  end;
  Statement('the reserved ones');
end;

{ the ";" at the end of something }
procedure TParser.Statement(const What: string);
begin
  if not L.IsSym(';') then
    L.Expect('";" after ' + What);
  L.Next;
end;

{ name = number [options];  Fd has its place and its type }
procedure TParser.FieldRest(Fd: TField; M: TMessage; const Lead: string);
var
  name, value: string;
  line, col, i: Integer;
  numLine, numCol: Integer;
begin
  Fd.Line := L.Tok.Line;
  Fd.Col := L.Tok.Col;
  Fd.Kind := syField;
  Fd.Comment := Lead;
  name := L.Ident('the name of the field');
  Declare(Fd, F, M.Full, name);
  L.Symbol('=');
  numLine := L.Tok.Line;
  numCol := L.Tok.Col;
  Fd.Number := Integer(ReadNumber('a field number', 1, MaxField));
  if (Fd.Number >= 19000) and (Fd.Number <= 19999) then
    Stop(F, numLine, numCol, 'the field numbers 19000 to 19999 are kept for protobuf itself');
  for i := 0 to High(M.Fields) do
    if M.Fields[i].Number = Fd.Number then
      Stop(F, numLine, numCol, 'the field number ' + IntToStr(Fd.Number) +
           ' is already used by "' + M.Fields[i].Name + '"');
  if L.Accept('[') then
  begin
    repeat
      line := L.Tok.Line;
      col := L.Tok.Col;
      ReadOption(name, value);
      if name = 'packed' then
      begin
        Fd.PackedSaid := true;
        Fd.PackedValue := BoolOption(name, value, line, col);
        if not Fd.IsRepeated or Fd.IsMap or (Fd.TypeRef.Scalar in [scString, scBytes]) then
          Stop(F, line, col, '"packed" is for repeated numbers');
      end
      else if name = 'deprecated' then
        Fd.Deprecated := BoolOption(name, value, line, col)
      else if name = 'default' then
        Stop(F, line, col, 'proto3 has no default values');
    until not L.Accept(',');
    L.Symbol(']');
  end;
  Statement('the field');
  Fd.Comment := Fd.Comment + L.Tok.Trail;
  SetLength(M.Fields, Length(M.Fields) + 1);
  M.Fields[High(M.Fields)] := Fd;
end;

procedure TParser.ReadField(M: TMessage; O: TOneof);
var
  fd: TField;
  lead: string;
begin
  lead := L.Tok.Lead;
  if L.IsWord('required') then
    L.Fail('proto3 has no required fields');
  if L.IsWord('group') then
    L.Fail('proto3 has no groups');
  fd := TField.Create;
  fd.Oneof := O;
  if L.IsWord('repeated') or L.IsWord('optional') then
  begin
    if O <> nil then
      L.Fail('a field of a oneof is not ' + L.Tok.Text);
    fd.IsRepeated := L.IsWord('repeated');
    fd.IsOptional := not fd.IsRepeated;
    L.Next;
    if L.IsWord('map') and L.FollowedBy('<') then
      L.Fail('a map is not repeated or optional');
    if L.IsWord('group') then
      L.Fail('proto3 has no groups');
  end;
  fd.TypeRef := ReadType;
  FieldRest(fd, M, lead);
end;

(* map<K, V> name = N;  is  repeated NameEntry name = N;  with
  message NameEntry { K key = 1; V value = 2; } *)
procedure TParser.ReadMap(M: TMessage);
var
  fd: TField;
  entry: TMessage;
  lead, name: string;
  key, value: TTypeRef;
  i, start: Integer;
  up: Boolean;

  procedure Part(const Name: string; Number: Integer; const T: TTypeRef);
  var
    p: TField;
  begin
    p := TField.Create;
    p.Kind := syField;
    p.Line := T.Line;
    p.Col := T.Col;
    Declare(p, F, entry.Full, Name);
    p.Number := Number;
    p.TypeRef := T;
    SetLength(entry.Fields, Number);
    entry.Fields[Number - 1] := p;
  end;

begin
  lead := L.Tok.Lead;
  L.Next;
  L.Symbol('<');
  key := ReadType;
  if key.Scalar in [scNone, scDouble, scFloat, scBytes] then
    Stop(F, key.Line, key.Col, 'the key of a map is an integer, a bool or a string');
  L.Symbol(',');
  if L.IsWord('map') and L.FollowedBy('<') then
    L.Fail('the value of a map is not a map');
  value := ReadType;
  L.Symbol('>');
  { the entry's name: that of the field, in capitals and small letters }
  name := '';
  up := true;
  start := L.Tok.Line;
  if L.Tok.Kind = tkIdent then
    for i := 1 to Length(L.Tok.Text) do
      if L.Tok.Text[i] = '_' then
        up := true
      else
      begin
        if up then
          name := name + UpCase(L.Tok.Text[i])
        else
          name := name + L.Tok.Text[i];
        up := false;
      end;
  entry := TMessage.Create;
  entry.Kind := syMessage;
  entry.Line := start;
  entry.Col := L.Tok.Col;
  entry.IsEntry := true;
  fd := TField.Create;
  fd.IsRepeated := true;
  fd.IsMap := true;
  fd.TypeRef.Text := name + 'Entry';
  fd.TypeRef.Message := entry;
  FieldRest(fd, M, lead);
  Declare(entry, F, M.Full, name + 'Entry');
  Part('key', 1, key);
  Part('value', 2, value);
  SetLength(F.Messages, Length(F.Messages) + 1);
  F.Messages[High(F.Messages)] := entry;
end;

procedure TParser.ReadOneof(M: TMessage);
var
  o: TOneof;
  count: Integer;
  name, value: string;
begin
  o := TOneof.Create;
  o.Kind := syOneof;
  o.Comment := L.Tok.Lead;
  L.Next;
  o.Line := L.Tok.Line;
  o.Col := L.Tok.Col;
  Declare(o, F, M.Full, L.Ident('the name of the oneof'));
  SetLength(M.Oneofs, Length(M.Oneofs) + 1);
  M.Oneofs[High(M.Oneofs)] := o;
  L.Symbol('{');
  count := Length(M.Fields);
  while not L.IsSym('}') do
  begin
    if L.Accept(';') then
      continue;
    if L.IsWord('option') and not L.FollowedBy('.') then
    begin
      L.Next;
      ReadOption(name, value);
      Statement('the option');
      continue;
    end;
    if L.IsWord('map') and L.FollowedBy('<') then
      L.Fail('a field of a oneof is not a map');
    ReadField(M, o);
  end;
  if Length(M.Fields) = count then
    Stop(F, o.Line, o.Col, 'a oneof without fields');
  L.Next;
end;

procedure TParser.ReadMessage(const Scope: string);
var
  m: TMessage;
  name, value: string;
  line, col, i, k: Integer;
begin
  m := TMessage.Create;
  m.Kind := syMessage;
  m.Comment := L.Tok.Lead;
  L.Next;
  m.Line := L.Tok.Line;
  m.Col := L.Tok.Col;
  Declare(m, F, Scope, L.Ident('the name of the message'));
  FNesting := FNesting + 1;
  if FNesting > MaxNesting then
    Stop(F, m.Line, m.Col, 'messages nested more than ' + IntToStr(MaxNesting) + ' deep');
  SetLength(F.Messages, Length(F.Messages) + 1);
  F.Messages[High(F.Messages)] := m;
  L.Symbol('{');
  while not L.IsSym('}') do
  begin
    if L.Accept(';') then
      continue;
    if L.Tok.Kind = tkEnd then
      L.Expect('"}" at the end of the message "' + m.Name + '"');
    if L.IsWord('message') then
      ReadMessage(m.Full)
    else if L.IsWord('enum') then
      ReadEnum(m.Full)
    else if L.IsWord('oneof') then
      ReadOneof(m)
    else if L.IsWord('map') and L.FollowedBy('<') then
      ReadMap(m)
    else if L.IsWord('reserved') then
      ReadReserved(m, nil)
    else if L.IsWord('extend') then
      ReadExtend
    else if L.IsWord('extensions') then
      L.Fail('proto3 has no extensions, but for options')
    else if L.IsWord('option') then
    begin
      L.Next;
      line := L.Tok.Line;
      col := L.Tok.Col;
      ReadOption(name, value);
      if name = 'deprecated' then
        m.Deprecated := BoolOption(name, value, line, col)
      else if name = 'map_entry' then
        Stop(F, line, col, 'write map<K, V>, not the option "map_entry"')
      else if name = 'message_set_wire_format' then
        Stop(F, line, col, 'proto3 has no message sets');
      Statement('the option');
    end
    else
      ReadField(m, nil);
  end;
  L.Next;
  FNesting := FNesting - 1;
  for i := 0 to High(m.Fields) do
  begin
    for k := 0 to High(m.ReservedRanges) do
      if (m.Fields[i].Number >= m.ReservedRanges[k].First) and
         (m.Fields[i].Number <= m.ReservedRanges[k].Last) then
        Stop(F, m.Fields[i].Line, m.Fields[i].Col, 'the field "' + m.Fields[i].Name +
             '" has the number ' + IntToStr(m.Fields[i].Number) + ', which is reserved');
    for k := 0 to High(m.ReservedNames) do
      if m.Fields[i].Name = m.ReservedNames[k] then
        Stop(F, m.Fields[i].Line, m.Fields[i].Col, 'the name "' + m.Fields[i].Name +
             '" is reserved');
  end;
end;

procedure TParser.ReadEnum(const Scope: string);
var
  e: TEnum;
  v: TValue;
  name, value: string;
  line, col, i, k: Integer;
begin
  e := TEnum.Create;
  e.Kind := syEnum;
  e.Comment := L.Tok.Lead;
  L.Next;
  e.Line := L.Tok.Line;
  e.Col := L.Tok.Col;
  Declare(e, F, Scope, L.Ident('the name of the enumeration'));
  SetLength(F.Enums, Length(F.Enums) + 1);
  F.Enums[High(F.Enums)] := e;
  L.Symbol('{');
  while not L.IsSym('}') do
  begin
    if L.Accept(';') then
      continue;
    if L.Tok.Kind = tkEnd then
      L.Expect('"}" at the end of the enumeration "' + e.Name + '"');
    if L.IsWord('option') and not L.FollowedBy('=') then
    begin
      L.Next;
      line := L.Tok.Line;
      col := L.Tok.Col;
      ReadOption(name, value);
      if name = 'allow_alias' then
        e.AllowAlias := BoolOption(name, value, line, col)
      else if name = 'deprecated' then
        e.Deprecated := BoolOption(name, value, line, col);
      Statement('the option');
      continue;
    end;
    if L.IsWord('reserved') and not L.FollowedBy('=') then
    begin
      ReadReserved(nil, e);
      continue;
    end;
    v := TValue.Create;
    v.Kind := syValue;
    v.Comment := L.Tok.Lead;
    v.Line := L.Tok.Line;
    v.Col := L.Tok.Col;
    { (its scope is that of the enumeration, as in C++) }
    Declare(v, F, Scope, L.Ident('the name of a value'));
    L.Symbol('=');
    line := L.Tok.Line;
    col := L.Tok.Col;
    v.Number := Integer(ReadNumber('the value of an enumeration', -2147483648, 2147483647));
    if (Length(e.Values) = 0) and (v.Number <> 0) then
      Stop(F, line, col, 'the first value of an enumeration is 0 in proto3');
    if L.Accept('[') then
    begin
      repeat
        line := L.Tok.Line;
        col := L.Tok.Col;
        ReadOption(name, value);
        if name = 'deprecated' then
          v.Deprecated := BoolOption(name, value, line, col);
      until not L.Accept(',');
      L.Symbol(']');
    end;
    Statement('the value');
    v.Comment := v.Comment + L.Tok.Trail;
    SetLength(e.Values, Length(e.Values) + 1);
    e.Values[High(e.Values)] := v;
  end;
  if Length(e.Values) = 0 then
    Stop(F, e.Line, e.Col, 'an enumeration without values');
  L.Next;
  for i := 0 to High(e.Values) do
  begin
    v := e.Values[i];
    if not e.AllowAlias then
      for k := 0 to i - 1 do
        if e.Values[k].Number = v.Number then
          Stop(F, v.Line, v.Col, '"' + v.Name + '" has the value of "' + e.Values[k].Name +
               '": that needs "option allow_alias = true;"');
    for k := 0 to High(e.ReservedRanges) do
      if (v.Number >= e.ReservedRanges[k].First) and (v.Number <= e.ReservedRanges[k].Last) then
        Stop(F, v.Line, v.Col, '"' + v.Name + '" has the value ' + IntToStr(v.Number) +
             ', which is reserved');
    for k := 0 to High(e.ReservedNames) do
      if v.Name = e.ReservedNames[k] then
        Stop(F, v.Line, v.Col, 'the name "' + v.Name + '" is reserved');
  end;
end;

(* extend google.protobuf.FieldOptions { ... }: an option of someone's own, which
  means nothing here *)
procedure TParser.ReadExtend;
var
  t: TTypeRef;
  name: string;
begin
  L.Next;
  t := ReadType;
  name := t.Text;
  if Copy(name, 1, 1) = '.' then
    Delete(name, 1, 1);
  if not ((Copy(name, 1, 16) = 'google.protobuf.') and
          (Copy(name, Length(name) - 6, 7) = 'Options')) then
    Stop(F, t.Line, t.Col, 'proto3 has no extensions, but for options');
  if not L.IsSym('{') then
    L.Expect('"{"');
  SkipBraces;
end;

procedure TParser.ReadRpc(S: TService);
var
  m: TMethod;
  name, value: string;
  line, col: Integer;

  function Side(out Streams: Boolean): TTypeRef;
  begin
    L.Symbol('(');
    { (a message may be called stream) }
    Streams := L.IsWord('stream') and not L.FollowedBy(')');
    if Streams then
      L.Next;
    Result := ReadType;
    L.Symbol(')');
  end;

begin
  m := TMethod.Create;
  m.Kind := syMethod;
  m.Comment := L.Tok.Lead;
  L.Next;
  m.Line := L.Tok.Line;
  m.Col := L.Tok.Col;
  Declare(m, F, S.Full, L.Ident('the name of the method'));
  m.Input := Side(m.ClientStreams);
  if not L.AcceptWord('returns') then
    L.Expect('"returns"');
  m.Output := Side(m.ServerStreams);
  if L.Accept('{') then
  begin
    while not L.IsSym('}') do
    begin
      if L.Accept(';') then
        continue;
      if not L.AcceptWord('option') then
        L.Expect('"option" or "}"');
      line := L.Tok.Line;
      col := L.Tok.Col;
      ReadOption(name, value);
      if name = 'deprecated' then
        m.Deprecated := BoolOption(name, value, line, col);
      Statement('the option');
    end;
    L.Next;
  end
  else
    Statement('the method');
  SetLength(S.Methods, Length(S.Methods) + 1);
  S.Methods[High(S.Methods)] := m;
end;

procedure TParser.ReadService;
var
  s: TService;
  name, value: string;
begin
  s := TService.Create;
  s.Kind := syService;
  s.Comment := L.Tok.Lead;
  L.Next;
  s.Line := L.Tok.Line;
  s.Col := L.Tok.Col;
  Declare(s, F, F.Package, L.Ident('the name of the service'));
  SetLength(F.Services, Length(F.Services) + 1);
  F.Services[High(F.Services)] := s;
  L.Symbol('{');
  while not L.IsSym('}') do
    if L.Accept(';') then
      continue
    else if L.IsWord('rpc') then
      ReadRpc(s)
    else if L.AcceptWord('option') then
    begin
      ReadOption(name, value);
      Statement('the option');
    end
    else
      L.Expect('"rpc", "option" or "}"');
  L.Next;
end;

procedure TParser.ReadImport;
var
  line, col, i: Integer;
  name: string;
  imp: TImport;
begin
  L.Next;
  imp.IsPublic := L.AcceptWord('public');
  if not imp.IsPublic then
    L.AcceptWord('weak');
  if L.Tok.Kind <> tkString then
    L.Expect('the name of a file, in quotes');
  line := L.Tok.Line;
  col := L.Tok.Col;
  name := L.Quoted;
  Statement('the import');
  if name = Descriptor then
    imp.Source := nil             { (proto2, and only for options) }
  else
    imp.Source := LoadFile(name, F, line, col);
  for i := 0 to High(F.Imports) do
    if (F.Imports[i].Source = imp.Source) and (imp.Source <> nil) then
      Stop(F, line, col, '"' + name + '" is imported twice');
  SetLength(F.Imports, Length(F.Imports) + 1);
  F.Imports[High(F.Imports)] := imp;
end;

procedure TParser.ReadPackage;
var
  line, col, i: Integer;
  part: string;
  s: TSymbol;
begin
  if F.Package <> '' then
    L.Fail('a second package');
  L.Next;
  line := L.Tok.Line;
  col := L.Tok.Col;
  F.Package := DottedName('the name of the package');
  Statement('the package');
  part := '';
  for i := 1 to Length(F.Package) + 1 do
  begin
    if (i > Length(F.Package)) or (F.Package[i] = '.') then
    begin
      s := Lookup(part);
      if s = nil then
      begin
        s := TSymbol.Create;
        s.Kind := syPackage;
        s.Name := part;
        s.Full := part;
        AddSymbol(s);
      end
      else if s.Kind <> syPackage then
        Stop(F, line, col, '"' + part + '" is already defined in ' + s.Source.Path);
    end;
    if i <= Length(F.Package) then
      part := part + F.Package[i];
  end;
end;

procedure TParser.Run;
var
  name, value: string;
begin
  if L.IsWord('edition') then
    L.Fail('editions are not supported: only syntax = "proto3"');
  if not L.IsWord('syntax') then
    L.Fail('expected syntax = "proto3"; first (without it the file is proto2, which is not supported)');
  L.Next;
  L.Symbol('=');
  if L.Tok.Kind <> tkString then
    L.Expect('"proto3"');
  if L.Tok.Text = 'proto2' then
    L.Fail('proto2 is not supported, only proto3');
  if L.Tok.Text <> 'proto3' then
    L.Fail('a syntax that does not exist: "' + L.Tok.Text + '"');
  L.Next;
  Statement('the syntax');
  while L.Tok.Kind <> tkEnd do
  begin
    if L.Accept(';') then
      continue;
    if L.IsWord('import') then
      ReadImport
    else if L.IsWord('package') then
    begin
      if (Length(F.Messages) > 0) or (Length(F.Enums) > 0) or (Length(F.Services) > 0) then
        L.Fail('the package comes before what is declared in it');
      ReadPackage;
    end
    else if L.IsWord('message') then
      ReadMessage(F.Package)
    else if L.IsWord('enum') then
      ReadEnum(F.Package)
    else if L.IsWord('service') then
      ReadService
    else if L.IsWord('extend') then
      ReadExtend
    else if L.AcceptWord('option') then
    begin
      ReadOption(name, value);
      Statement('the option');
    end
    else
      L.Expect('"message", "enum", "service", "import", "package" or "option"');
  end;
end;

{ ---- files ---- }

function ReadWhole(const Path: string): string;
var
  s: TFileStream;
begin
  s := TFileStream.Create(Path, fmOpenRead);
  try
    if s.Size > MaxInt then
      raise ETranslate.Create(Path + ': error: the file is too large');
    SetLength(Result, Integer(s.Size));
    if Length(Result) > 0 then
      s.ReadBuffer(Result[1], Length(Result));
  finally
    s.Free;
  end;
end;

function KnownText(const Name: string): string;
begin
  Result := case Name of
    'google/protobuf/any.proto': KnownAny;
    'google/protobuf/duration.proto': KnownDuration;
    'google/protobuf/empty.proto': KnownEmpty;
    'google/protobuf/field_mask.proto': KnownFieldMask;
    'google/protobuf/struct.proto': KnownStruct;
    'google/protobuf/timestamp.proto': KnownTimestamp;
    'google/protobuf/wrappers.proto': KnownWrappers;
    'google/rpc/status.proto': KnownStatus;
  else
    '';
  end;
end;

function InRoot(const Root, Name: string): string;
begin
  if (Root = '') or (Root = '.') then
    Result := Name
  else if Root[Length(Root)] in ['/', '\'] then
    Result := Root + Name
  else
    Result := Root + '/' + Name;
end;

function UnitNameOf(const Name: string): string;
var
  i: Integer;
begin
  Result := Name;
  if Copy(Result, Length(Result) - 5, 6) = '.proto' then
    SetLength(Result, Length(Result) - 6);
  for i := 1 to Length(Result) do
    if not (IsLetter(Result[i]) or IsDigit(Result[i])) then
      Result[i] := '_';
  if (Result = '') or IsDigit(Result[1]) then
    Result := '_' + Result;
  Result := Result + '_pb';
end;

procedure ResolveFile(F: TSourceFile); forward;

{ The file with that name, read if it was not yet. From (and where in it): who
  imports it; nil for one of the command line. }
function LoadFile(const Name: string; From: TSourceFile; Line, Col: Integer): TSourceFile;
var
  i: Integer;
  f: TSourceFile;
  p: TParser;
  path: string;

  procedure Refuse(const Why: string);
  begin
    if From <> nil then
      Stop(From, Line, Col, Why);
    raise ETranslate.Create('p3proto: error: ' + Why);
  end;

begin
  for i := 0 to High(Files) do
    if Files[i].Name = Name then
    begin
      if Files[i].Reading then
        Refuse('"' + Name + '" imports itself, through the files that it imports');
      exit(Files[i]);
    end;
  path := '';
  for i := 0 to High(Roots) do
    if (path = '') and FileExists(InRoot(Roots[i], Name)) then
      path := InRoot(Roots[i], Name);
  if (path = '') and (KnownText(Name) = '') then
  begin
    path := '';
    for i := 0 to High(Roots) do
      path := path + ' ' + InRoot(Roots[i], Name);
    Refuse('there is no "' + Name + '" (looked for as' + path + ')');
  end;
  f := TSourceFile.Create;
  f.Name := Name;
  f.UnitName := UnitNameOf(Name);
  if path = '' then
  begin
    f.Path := Name;
    f.Text := KnownText(Name);
  end
  else
  begin
    f.Path := path;
    f.Text := ReadWhole(path);
  end;
  for i := 0 to High(Files) do
    if LowerCase(Files[i].UnitName) = LowerCase(f.UnitName) then
      Refuse('"' + Name + '" and "' + Files[i].Name + '" would both be the unit ' + f.UnitName);
  SetLength(Files, Length(Files) + 1);
  Files[High(Files)] := f;
  f.Reading := true;
  p := TParser.Create(f);
  p.Run;
  ResolveFile(f);
  f.Reading := false;
  Result := f;
end;

{ ---- types that are named ---- }

function Sees(F, Other: TSourceFile): Boolean;

  { what is imported with "import public" is seen by who imports the importer }
  function Through(G: TSourceFile): Boolean;
  var
    i: Integer;
  begin
    if G = Other then
      exit(true);
    for i := 0 to High(G.Imports) do
      if G.Imports[i].IsPublic and (G.Imports[i].Source <> nil) and
         Through(G.Imports[i].Source) then
        exit(true);
    Result := false;
  end;

var
  i: Integer;
begin
  if F = Other then
    exit(true);
  for i := 0 to High(F.Imports) do
    if (F.Imports[i].Source <> nil) and Through(F.Imports[i].Source) then
      exit(true);
  Result := false;
end;

{ The first part of a name is looked for in Scope, then in the one around it,
  and so on; where it is, the rest of the name has to be too (as in C++). }
procedure ResolveType(F: TSourceFile; const Scope: string; var T: TTypeRef);
var
  first, sc: string;
  s: TSymbol;
  dot: Integer;
begin
  if (T.Scalar <> scNone) or (T.Message <> nil) then
    exit;
  s := nil;
  if T.Text[1] = '.' then
    s := Lookup(Copy(T.Text, 2, MaxInt))
  else
  begin
    dot := Pos('.', T.Text);
    first := T.Text;
    if dot > 0 then
      first := Copy(T.Text, 1, dot - 1);
    sc := Scope;
    while true do
    begin
      s := Lookup(Join(sc, first));
      if s <> nil then
        if dot = 0 then
        begin
          if s.Kind in [syMessage, syEnum] then
            break;
        end
        else if s.Kind in [syMessage, syEnum, syPackage, syService] then
        begin
          s := Lookup(Join(sc, T.Text));
          if (s = nil) and (sc <> '') then
            Stop(F, T.Line, T.Col, 'there is no type "' + T.Text + '": "' + first +
                 '" is "' + Join(sc, first) + '" here (a "." before the name starts at the outermost)');
          break;
        end;
      s := nil;
      if sc = '' then
        break;
      dot := Length(sc);
      while (dot > 0) and (sc[dot] <> '.') do
        dot := dot - 1;
      sc := Copy(sc, 1, dot - 1);
      dot := Pos('.', T.Text);
    end;
  end;
  if s = nil then
    Stop(F, T.Line, T.Col, 'there is no type "' + T.Text + '"');
  if not (s.Kind in [syMessage, syEnum]) then
    Stop(F, T.Line, T.Col, '"' + T.Text + '" is not a type');
  if not Sees(F, s.Source) then
    Stop(F, T.Line, T.Col, '"' + s.Full + '" is in "' + s.Source.Name + '", which "' +
         F.Name + '" does not import');
  if s.Kind = syMessage then
  begin
    T.Message := TMessage(s);
    if T.Message.IsEntry then
      Stop(F, T.Line, T.Col, '"' + s.Full + '" is the entry of a map: it is not a type to use');
  end
  else
    T.Enum := TEnum(s);
end;

procedure ResolveFile(F: TSourceFile);
var
  i, k: Integer;
  m: TMethod;
  fd: TField;
begin
  for i := 0 to High(F.Messages) do
    for k := 0 to High(F.Messages[i].Fields) do
    begin
      fd := F.Messages[i].Fields[k];
      ResolveType(F, F.Messages[i].Full, fd.TypeRef);
      if fd.PackedSaid and (fd.TypeRef.Message <> nil) then
        Stop(F, fd.Line, fd.Col, '"packed" is for repeated numbers');
    end;
  for i := 0 to High(F.Services) do
    for k := 0 to High(F.Services[i].Methods) do
    begin
      m := F.Services[i].Methods[k];
      ResolveType(F, F.Services[i].Full, m.Input);
      ResolveType(F, F.Services[i].Full, m.Output);
      if m.Input.Message = nil then
        Stop(F, m.Input.Line, m.Input.Col, '"' + m.Input.Text + '" is not a message');
      if m.Output.Message = nil then
        Stop(F, m.Output.Line, m.Output.Col, '"' + m.Output.Text + '" is not a message');
    end;
end;

{ ---- Pascal names ---- }

const
  { words that are never a name (these lists are put one after the other) }
  Words = ' and array as asm begin case class const constructor destructor div do downto else' +
    ' end except exports file finalization finally for function goto if implementation in' +
    ' inherited initialization inline interface is label library mod nil not object of on' +
    ' operator or out packed procedure program property raise record repeat resourcestring' +
    ' set shl shr string then threadvar to try type unit until uses var while with xor ';
  { what the code below uses, or what a program would miss }
  Used = 'integer int64 cardinal qword boolean single double char byte longint pointer' +
    ' ansistring true false maxint self result exit break continue length setlength high low' +
    ' copy inc dec ord chr move delete insert write writeln read readln halt assert' +
    ' doubletobits protofloatiszero protobuf netgrpc threading sysutils system tprotomessage tprotowriter' +
    ' tgrpcserver tgrpcchannel tgrpcservercall tgrpcoptions wait async await' +
    ' tprotoreader eprotoerror tobject exception ';
  { members of TProtoMessage and TObject, and the parameters and locals of the
    methods below }
  Members = 'create destroy free classname classtype classparent inheritsfrom instancesize' +
    ' tostring equals gethashcode newinstance freeinstance afterconstruction beforedestruction' +
    ' dispatch defaulthandler methodname methodaddress fieldaddress' +
    ' writeto mergefrom clear tobytes frombytes mergebytes unknownfields keepunknown' +
    ' funknown protoname awriter areader avalue akey lindex lcount ';

  { and of the classes for services }
  ServiceMembers = 'register fchannel channel acall aserver achannel arequest areply aoptions' +
    ' astream lrequest lreply lstream scope spawn ';

type
  { the names that are taken in a scope, in small letters }
  TNames = class
  private
    FTaken: string;
  public
    constructor Create(const Taken: string);
    function IsFree(const Name: string): Boolean;
    procedure Take(const Name: string);
    { Name, or with _ after it, that is free: it is taken then }
    function Make(const Name: string): string;
  end;

constructor TNames.Create(const Taken: string);
begin
  FTaken := Taken;
end;

function TNames.IsFree(const Name: string): Boolean;
begin
  Result := not InSet(LowerCase(Name), FTaken);
end;

procedure TNames.Take(const Name: string);
begin
  FTaken := FTaken + LowerCase(Name) + ' ';
end;

function TNames.Make(const Name: string): string;
begin
  Result := Name;
  while not IsFree(Result) do
    Result := Result + '_';
  Take(Result);
end;

{ line_count: LineCount }
function Camel(const S: string): string;
var
  i: Integer;
  up: Boolean;
begin
  Result := '';
  up := true;
  for i := 1 to Length(S) do
    if S[i] = '_' then
      up := true
    else
    begin
      if up then
        Result := Result + UpCase(S[i])
      else
        Result := Result + S[i];
      up := false;
    end;
  if (Result = '') or IsDigit(Result[1]) then
    Result := '_' + Result;
end;

{ Order.Line in the package shop: Order_Line }
function InFile(S: TSymbol): string;
var
  i: Integer;
begin
  Result := S.Full;
  if S.Source.Package <> '' then
    Delete(Result, 1, Length(S.Source.Package) + 1);
  for i := 1 to Length(Result) do
    if Result[i] = '.' then
      Result[i] := '_';
end;

procedure NameServices(F: TSourceFile; Names: TNames); forward;

{ The names only depend on the file itself, so that who imports it finds the
  same ones. }
procedure NameFile(F: TSourceFile);
var
  names, inner: TNames;
  m: TMessage;
  fd: TField;
  i, k: Integer;
  s: string;
  special: Boolean;

  { the constants of a oneof: Order_Kind_None, Order_Kind_A, ... }
  procedure NameCases(M: TMessage; O: TOneof);
  var
    i: Integer;
    prefix: string;
    free: Boolean;
  begin
    prefix := InFile(M) + '_' + Camel(O.Name) + '_';
    repeat
      free := names.IsFree(prefix + 'None');
      for i := 0 to High(M.Fields) do
        if M.Fields[i].Oneof = O then
          free := free and names.IsFree(prefix + M.Fields[i].PasName);
      if not free then
        prefix := prefix + '_';
    until free;
    O.ConstPrefix := prefix;
    names.Take(prefix + 'None');
    for i := 0 to High(M.Fields) do
      if M.Fields[i].Oneof = O then
        names.Take(prefix + M.Fields[i].PasName);
  end;

begin
  if F.Named then
    exit;
  F.Named := true;
  names := TNames.Create(Words + Used + LowerCase(F.UnitName) + ' ');
  for i := 0 to High(F.Imports) do
    if F.Imports[i].Source <> nil then
      names.Take(F.Imports[i].Source.UnitName);
  for i := 0 to High(F.Messages) do
    F.Messages[i].PasName := names.Make('T' + InFile(F.Messages[i]));
  for i := 0 to High(F.Enums) do
    F.Enums[i].PasName := names.Make('T' + InFile(F.Enums[i]));
  for i := 0 to High(F.Enums) do
    for k := 0 to High(F.Enums[i].Values) do
      F.Enums[i].Values[k].PasName := names.Make(InFile(F.Enums[i].Values[k]));
  for i := 0 to High(F.Messages) do
  begin
    m := F.Messages[i];
    inner := TNames.Create(Words + Used + Members);
    for k := 0 to High(m.Oneofs) do
    begin
      s := Camel(m.Oneofs[k].Name);
      while not (inner.IsFree(s + 'Case') and inner.IsFree('F' + s + 'Case') and
                 inner.IsFree('Clear' + s)) do
        s := s + '_';
      inner.Take(s + 'Case');
      inner.Take('F' + s + 'Case');
      inner.Take('Clear' + s);
      m.Oneofs[k].PasName := s;
    end;
    for k := 0 to High(m.Fields) do
    begin
      fd := m.Fields[k];
      s := Camel(fd.Name);
      special := (fd.Oneof <> nil) or (fd.IsOptional and (fd.TypeRef.Message = nil));
      while not inner.IsFree(s) or
            (special and not (inner.IsFree('F' + s) and inner.IsFree('Set' + s) and
                              inner.IsFree('Has' + s) and inner.IsFree('FHas' + s) and
                              inner.IsFree('Clear' + s))) or
            (fd.IsMap and not inner.IsFree('Find' + s)) do
        s := s + '_';
      inner.Take(s);
      if special then
      begin
        inner.Take('F' + s);
        inner.Take('Set' + s);
        if fd.IsOptional then
        begin
          inner.Take('Has' + s);
          inner.Take('FHas' + s);
          inner.Take('Clear' + s);
        end;
      end;
      if fd.IsMap then
        inner.Take('Find' + s);
      fd.PasName := s;
    end;
    for k := 0 to High(m.Oneofs) do
      NameCases(m, m.Oneofs[k]);
  end;
  NameServices(F, names);
end;

{ (after the messages, whose names are the same with services and without) }
procedure NameServices(F: TSourceFile; Names: TNames);
var
  i, k: Integer;
  s: TService;
  m: TMethod;
  server, client: TNames;
  n: string;
begin
  for i := 0 to High(F.Services) do
  begin
    s := F.Services[i];
    s.ServerClass := Names.Make('T' + InFile(s) + 'Server');
    s.ClientClass := Names.Make('T' + InFile(s) + 'Client');
    s.NameConst := Names.Make(InFile(s) + '_Service');
    server := TNames.Create(Words + Used + Members + ServiceMembers);
    client := TNames.Create(Words + Used + Members + ServiceMembers);
    for k := 0 to High(s.Methods) do
    begin
      m := s.Methods[k];
      n := Camel(m.Name);
      while not (server.IsFree(n) and server.IsFree('Handle' + n)) do
        n := n + '_';
      server.Take(n);
      server.Take('Handle' + n);
      m.ServerName := n;
      m.ClientName := client.Make(Camel(m.Name));
      if m.ClientStreams or m.ServerStreams then
      begin
        m.ServerStream := Names.Make('T' + InFile(s) + '_' + Camel(m.Name) + 'ServerStream');
        m.ClientStream := Names.Make('T' + InFile(s) + '_' + Camel(m.Name) + 'ClientStream');
      end;
    end;
  end;
end;

{ ---- the unit ---- }

type
  TEmitter = class
  private
    F: TSourceFile;
    FOut: string;
    FUses: array of TSourceFile;
    procedure Line(const S: string);
    procedure Comment(const Indent: string; S: TSymbol);
    procedure Needs(Other: TSourceFile);
    function TypeName(const T: TTypeRef): string;
    function IsSpecial(Fd: TField): Boolean;
    procedure DeclareClass(M: TMessage);
    procedure DeclareConsts;
    function Written(Fd: TField; const What: string): string;
    function NotDefault(Fd: TField; const What: string): string;
    procedure WriteField(Fd: TField; InEntry: Boolean);
    procedure ReadField(Fd: TField);
    procedure ClearField(Fd: TField; const Indent, Name: string);
    procedure Methods(M: TMessage);
    procedure DeclareService(S: TService);
    procedure ServiceMethods(S: TService);
  public
    constructor Create(AFile: TSourceFile);
    function Run: string;
  end;

constructor TEmitter.Create(AFile: TSourceFile);
begin
  F := AFile;
end;

procedure TEmitter.Line(const S: string);
begin
  FOut := FOut + S + #10;
end;

procedure TEmitter.Comment(const Indent: string; S: TSymbol);
var
  i, start: Integer;
begin
  start := 1;
  for i := 1 to Length(S.Comment) do
    if S.Comment[i] = #10 then
    begin
      Line(Indent + '//' + Copy(S.Comment, start, i - start));
      start := i + 1;
    end;
  if S.Deprecated then
    Line(Indent + '// (deprecated)');
end;

procedure TEmitter.Needs(Other: TSourceFile);
var
  i, k: Integer;
begin
  if Other = F then
    exit;
  NameFile(Other);
  i := 0;
  while (i < Length(FUses)) and (FUses[i].UnitName < Other.UnitName) do
    i := i + 1;
  if (i < Length(FUses)) and (FUses[i] = Other) then
    exit;
  SetLength(FUses, Length(FUses) + 1);
  for k := High(FUses) downto i + 1 do
    FUses[k] := FUses[k - 1];
  FUses[i] := Other;
end;

function TEmitter.TypeName(const T: TTypeRef): string;
var
  s: TSymbol;
begin
  case T.Scalar of
    scDouble: exit('Double');
    scFloat: exit('Single');
    scInt32, scSInt32, scSFixed32: exit('Integer');
    scInt64, scSInt64, scSFixed64: exit('Int64');
    scUInt32, scFixed32: exit('Cardinal');
    scUInt64, scFixed64: exit('QWord');
    scBool: exit('Boolean');
    scString, scBytes: exit('string');
  end;
  if T.Message <> nil then
    s := T.Message
  else
    s := T.Enum;
  Needs(s.Source);
  Result := s.PasName;
  if s.Source <> F then
    Result := s.Source.UnitName + '.' + Result;
end;

{ a property with a field behind it, rather than a field }
function TEmitter.IsSpecial(Fd: TField): Boolean;
begin
  Result := (Fd.Oneof <> nil) or (Fd.IsOptional and (Fd.TypeRef.Message = nil));
end;

procedure TEmitter.DeclareClass(M: TMessage);
var
  i: Integer;
  fd: TField;
  t, own: string;
  hidden: Boolean;
begin
  Line('');
  Comment('  ', M);
  Line('  ' + M.PasName + ' = class(TProtoMessage)');
  hidden := Length(M.Oneofs) > 0;
  for i := 0 to High(M.Fields) do
    hidden := hidden or IsSpecial(M.Fields[i]);
  if hidden then
  begin
    Line('  private');
    for i := 0 to High(M.Oneofs) do
      Line('    F' + M.Oneofs[i].PasName + 'Case: Integer;');
    for i := 0 to High(M.Fields) do
    begin
      fd := M.Fields[i];
      if not IsSpecial(fd) then
        continue;
      own := '';
      if fd.TypeRef.Message <> nil then
        own := ' owned';
      Line('    F' + fd.PasName + ': ' + TypeName(fd.TypeRef) + own + ';');
      if fd.IsOptional then
        Line('    FHas' + fd.PasName + ': Boolean;');
    end;
    for i := 0 to High(M.Fields) do
      if IsSpecial(M.Fields[i]) then
      begin
        t := TypeName(M.Fields[i].TypeRef);
        if M.Fields[i].TypeRef.Message = nil then
          t := 'const AValue: ' + t
        else
          t := 'AValue: ' + t;
        Line('    procedure Set' + M.Fields[i].PasName + '(' + t + ');');
      end;
  end;
  Line('  public');
  for i := 0 to High(M.Fields) do
  begin
    fd := M.Fields[i];
    if IsSpecial(fd) then
      continue;
    Comment('    ', fd);
    t := TypeName(fd.TypeRef);
    if fd.IsRepeated then
      t := 'array of ' + t;
    if fd.TypeRef.Message <> nil then
      t := t + ' owned';
    Line('    ' + fd.PasName + ': ' + t + ';');
  end;
  for i := 0 to High(M.Fields) do
  begin
    fd := M.Fields[i];
    if fd.IsMap then
    begin
      Line('    { the place in ' + fd.PasName + ' of the entry with this key, or -1 }');
      Line('    function Find' + fd.PasName + '(const AKey: ' +
           TypeName(fd.TypeRef.Message.Fields[0].TypeRef) + '): Integer;');
    end;
    if not IsSpecial(fd) then
      continue;
    Comment('    ', fd);
    Line('    property ' + fd.PasName + ': ' + TypeName(fd.TypeRef) + ' read F' + fd.PasName +
         ' write Set' + fd.PasName + ';');
    if fd.IsOptional then
    begin
      Line('    property Has' + fd.PasName + ': Boolean read FHas' + fd.PasName + ';');
      Line('    procedure Clear' + fd.PasName + ';');
    end;
  end;
  for i := 0 to High(M.Oneofs) do
  begin
    Comment('    ', M.Oneofs[i]);
    Line('    { which one there is: ' + M.Oneofs[i].ConstPrefix + '... }');
    Line('    property ' + M.Oneofs[i].PasName + 'Case: Integer read F' + M.Oneofs[i].PasName + 'Case;');
    Line('    procedure Clear' + M.Oneofs[i].PasName + ';');
  end;
  Line('    class function ProtoName: string; override;');
  Line('    procedure Clear; override;');
  Line('    procedure WriteTo(AWriter: TProtoWriter); override;');
  Line('    procedure MergeFrom(AReader: TProtoReader); override;');
  Line('  end;');
end;

procedure TEmitter.DeclareConsts;
var
  i, k, n: Integer;
  m: TMessage;
begin
  if Length(F.Enums) > 0 then
  begin
    Line('');
    Line('const');
    for i := 0 to High(F.Enums) do
    begin
      Line('  { ' + F.Enums[i].PasName + ' }');
      for k := 0 to High(F.Enums[i].Values) do
      begin
        Comment('  ', F.Enums[i].Values[k]);
        Line('  ' + F.Enums[i].Values[k].PasName + ' = ' + IntToStr(F.Enums[i].Values[k].Number) + ';');
      end;
    end;
  end;
  n := 0;
  for i := 0 to High(F.Messages) do
  begin
    m := F.Messages[i];
    for k := 0 to High(m.Oneofs) do
    begin
      if n = 0 then
      begin
        Line('');
        Line('const');
      end;
      n := n + 1;
      Line('  { ' + m.PasName + '.' + m.Oneofs[k].PasName + 'Case }');
      Line('  ' + m.Oneofs[k].ConstPrefix + 'None = 0;');
      for var j := 0 to High(m.Fields) do
        if m.Fields[j].Oneof = m.Oneofs[k] then
          Line('  ' + m.Oneofs[k].ConstPrefix + m.Fields[j].PasName + ' = ' +
               IntToStr(m.Fields[j].Number) + ';');
    end;
  end;
end;

{ the name of the type in WriteXxx and AsXxx }
function MethodOf(const T: TTypeRef): string;
begin
  case T.Scalar of
    scDouble: Result := 'Double';
    scFloat: Result := 'Float';
    scInt64: Result := 'Int64';
    scUInt32: Result := 'UInt32';
    scUInt64: Result := 'UInt64';
    scSInt32: Result := 'SInt32';
    scSInt64: Result := 'SInt64';
    scFixed32: Result := 'Fixed32';
    scFixed64: Result := 'Fixed64';
    scSFixed32: Result := 'SFixed32';
    scSFixed64: Result := 'SFixed64';
    scBool: Result := 'Bool';
    scString: Result := 'String';
    scBytes: Result := 'Bytes';
  else
    Result := 'Int32';           { and enumerations }
  end;
end;

function WireOf(const T: TTypeRef): Integer;
begin
  case T.Scalar of
    scDouble, scFixed64, scSFixed64: Result := 1;
    scFloat, scFixed32, scSFixed32: Result := 5;
    scString, scBytes: Result := 2;
  else
    Result := 0;
  end;
  if T.Message <> nil then
    Result := 2;
end;

function TagOf(Number, Wire: Integer): string;
begin
  Result := IntToStr(Int64(Number) * 8 + Wire);
end;

{ the statement that writes What as the field }
function TEmitter.Written(Fd: TField; const What: string): string;
var
  how: string;
begin
  if Fd.TypeRef.Message <> nil then
    how := 'Message'
  else
    how := MethodOf(Fd.TypeRef);
  Result := 'AWriter.Write' + how + '(' + IntToStr(Fd.Number) + ', ' + What + ');';
end;

function TEmitter.NotDefault(Fd: TField; const What: string): string;
begin
  case Fd.TypeRef.Scalar of
    scString, scBytes: Result := What + ' <> ''''';
    scBool: Result := What;
    { (-0.0 is not the default) }
    scDouble: Result := 'DoubleToBits(' + What + ') <> 0';
    scFloat: Result := 'not ProtoFloatIsZero(' + What + ')';
  else
    Result := What + ' <> 0';
  end;
end;

procedure TEmitter.WriteField(Fd: TField; InEntry: Boolean);
var
  n, add: string;
begin
  n := Fd.PasName;
  if Fd.Oneof <> nil then
  begin
    Line('  if F' + Fd.Oneof.PasName + 'Case = ' + IntToStr(Fd.Number) + ' then');
    Line('    ' + Written(Fd, 'F' + n));
  end
  else if Fd.IsRepeated then
  begin
    if (WireOf(Fd.TypeRef) = 2) or (Fd.PackedSaid and not Fd.PackedValue) then
    begin
      Line('  for LIndex := 0 to High(' + n + ') do');
      Line('    ' + Written(Fd, n + '[LIndex]'));
    end
    else
    begin
      add := n + '[LIndex]';
      case Fd.TypeRef.Scalar of
        scUInt32, scUInt64: add := 'AddVarint(' + add + ')';
        scBool: add := 'AddVarint(Ord(' + add + '))';
        scSInt32, scSInt64: add := 'AddSInt64(' + add + ')';
        scNone, scInt32, scInt64: add := 'AddInt64(' + add + ')';
      else
        add := 'Add' + MethodOf(Fd.TypeRef) + '(' + add + ')';
      end;
      Line('  if Length(' + n + ') > 0 then');
      Line('  begin');
      Line('    AWriter.Open(' + IntToStr(Fd.Number) + ');');
      Line('    for LIndex := 0 to High(' + n + ') do');
      Line('      AWriter.' + add + ';');
      Line('    AWriter.Close;');
      Line('  end;');
    end;
  end
  else if Fd.TypeRef.Message <> nil then
    Line('  ' + Written(Fd, n))
  else if Fd.IsOptional then
  begin
    Line('  if FHas' + n + ' then');
    Line('    ' + Written(Fd, 'F' + n));
  end
  else if InEntry then
    Line('  ' + Written(Fd, n))
  else
  begin
    Line('  if ' + NotDefault(Fd, n) + ' then');
    Line('    ' + Written(Fd, n));
  end;
end;

procedure TEmitter.ReadField(Fd: TField);
var
  n, t, tag: string;
  wire: Integer;
begin
  n := Fd.PasName;
  wire := WireOf(Fd.TypeRef);
  tag := TagOf(Fd.Number, wire);
  t := TypeName(Fd.TypeRef);
  if Fd.IsRepeated and (wire <> 2) then
  begin
    { packed or not, whatever the file says }
    Line('      ' + tag + ', ' + TagOf(Fd.Number, 2) + ':');
    Line('        begin');
    Line('          LCount := Length(' + n + ');');
    Line('          SetLength(' + n + ', LCount + AReader.ItemCount(' + IntToStr(wire) + '));');
    Line('          while AReader.NextItem do');
    Line('          begin');
    Line('            ' + n + '[LCount] := AReader.As' + MethodOf(Fd.TypeRef) + ';');
    Line('            LCount := LCount + 1;');
    Line('          end;');
    Line('        end;');
  end
  else if Fd.IsRepeated then
  begin
    Line('      ' + tag + ':');
    Line('        begin');
    Line('          LCount := Length(' + n + ');');
    Line('          SetLength(' + n + ', LCount + 1);');
    if Fd.TypeRef.Message <> nil then
    begin
      Line('          ' + n + '[LCount] := ' + t + '.Create;');
      Line('          AReader.ReadMessage(' + n + '[LCount]);');
    end
    else
      Line('          ' + n + '[LCount] := AReader.As' + MethodOf(Fd.TypeRef) + ';');
    Line('        end;');
  end
  else if Fd.TypeRef.Message <> nil then
  begin
    { a message that is there is merged with; in a oneof, setting it clears the
      others }
    Line('      ' + tag + ':');
    Line('        begin');
    Line('          if ' + n + ' = nil then');
    Line('            ' + n + ' := ' + t + '.Create;');
    Line('          AReader.ReadMessage(' + n + ');');
    Line('        end;');
  end
  else
    Line('      ' + tag + ': ' + n + ' := AReader.As' + MethodOf(Fd.TypeRef) + ';');
end;

procedure TEmitter.ClearField(Fd: TField; const Indent, Name: string);
var
  v: string;
begin
  if Fd.IsRepeated and (Fd.TypeRef.Message <> nil) then
  begin
    Line(Indent + 'SetLength(' + Name + ', 0);');
    exit;
  end;
  if Fd.IsRepeated or (Fd.TypeRef.Message <> nil) then
    v := 'nil'
  else
    v := case Fd.TypeRef.Scalar of
      scString, scBytes: '''''';
      scBool: 'false';
    else
      '0';
    end;
  Line(Indent + Name + ' := ' + v + ';');
end;

{ the fields by their numbers, as they are written }
function Sorted(M: TMessage): TFields;
var
  i, k: Integer;
  fd: TField;
begin
  SetLength(Result, Length(M.Fields));
  for i := 0 to High(M.Fields) do
  begin
    fd := M.Fields[i];
    k := i;
    while (k > 0) and (Result[k - 1].Number > fd.Number) do
    begin
      Result[k] := Result[k - 1];
      k := k - 1;
    end;
    Result[k] := fd;
  end;
end;

procedure TEmitter.Methods(M: TMessage);
var
  i, k: Integer;
  fd: TField;
  fields: TFields;
  loops, counts: Boolean;
  key: TField;
  o: TOneof;
begin
  fields := Sorted(M);
  Line('');
  Line('{ ' + M.PasName + ' }');
  { properties }
  for i := 0 to High(M.Fields) do
  begin
    fd := M.Fields[i];
    if fd.IsMap then
    begin
      key := fd.TypeRef.Message.Fields[0];
      Line('');
      Line('function ' + M.PasName + '.Find' + fd.PasName + '(const AKey: ' +
           TypeName(key.TypeRef) + '): Integer;');
      Line('begin');
      Line('  Result := High(' + fd.PasName + ');');
      Line('  while (Result >= 0) and (' + fd.PasName + '[Result].' + key.PasName + ' <> AKey) do');
      Line('    Result := Result - 1;');
      Line('end;');
    end;
    if not IsSpecial(fd) then
      continue;
    Line('');
    if fd.TypeRef.Message <> nil then
    begin
      Line('procedure ' + M.PasName + '.Set' + fd.PasName + '(AValue: ' + TypeName(fd.TypeRef) + ');');
      Line('begin');
      Line('  if AValue = F' + fd.PasName + ' then');
      Line('    exit;');
      Line('  Clear' + fd.Oneof.PasName + ';');
      Line('  F' + fd.PasName + ' := AValue;');
      Line('  if AValue <> nil then');
      Line('    F' + fd.Oneof.PasName + 'Case := ' + IntToStr(fd.Number) + ';');
      Line('end;');
      continue;
    end;
    Line('procedure ' + M.PasName + '.Set' + fd.PasName + '(const AValue: ' + TypeName(fd.TypeRef) + ');');
    Line('begin');
    if fd.Oneof <> nil then
    begin
      Line('  if F' + fd.Oneof.PasName + 'Case <> ' + IntToStr(fd.Number) + ' then');
      Line('    Clear' + fd.Oneof.PasName + ';');
      Line('  F' + fd.PasName + ' := AValue;');
      Line('  F' + fd.Oneof.PasName + 'Case := ' + IntToStr(fd.Number) + ';');
    end
    else
    begin
      Line('  F' + fd.PasName + ' := AValue;');
      Line('  FHas' + fd.PasName + ' := true;');
    end;
    Line('end;');
    if fd.IsOptional then
    begin
      Line('');
      Line('procedure ' + M.PasName + '.Clear' + fd.PasName + ';');
      Line('begin');
      ClearField(fd, '  ', 'F' + fd.PasName);
      Line('  FHas' + fd.PasName + ' := false;');
      Line('end;');
    end;
  end;
  for i := 0 to High(M.Oneofs) do
  begin
    o := M.Oneofs[i];
    Line('');
    Line('procedure ' + M.PasName + '.Clear' + o.PasName + ';');
    Line('begin');
    Line('  case F' + o.PasName + 'Case of');
    for k := 0 to High(fields) do
      if fields[k].Oneof = o then
        ClearField(fields[k], '    ' + IntToStr(fields[k].Number) + ': ', 'F' + fields[k].PasName);
    Line('  end;');
    Line('  F' + o.PasName + 'Case := 0;');
    Line('end;');
  end;
  Line('');
  Line('class function ' + M.PasName + '.ProtoName: string;');
  Line('begin');
  Line('  Result := ''' + M.Full + ''';');
  Line('end;');
  Line('');
  Line('procedure ' + M.PasName + '.Clear;');
  Line('begin');
  Line('  inherited Clear;');
  for i := 0 to High(M.Fields) do
  begin
    fd := M.Fields[i];
    if fd.Oneof <> nil then
      continue;
    if IsSpecial(fd) then
      Line('  Clear' + fd.PasName + ';')
    else
      ClearField(fd, '  ', fd.PasName);
  end;
  for i := 0 to High(M.Oneofs) do
    Line('  Clear' + M.Oneofs[i].PasName + ';');
  Line('end;');
  loops := false;
  for i := 0 to High(fields) do
    loops := loops or fields[i].IsRepeated;
  counts := loops;
  Line('');
  Line('procedure ' + M.PasName + '.WriteTo(AWriter: TProtoWriter);');
  if loops then
  begin
    Line('var');
    Line('  LIndex: Integer;');
  end;
  Line('begin');
  for i := 0 to High(fields) do
    WriteField(fields[i], M.IsEntry);
  Line('  AWriter.Add(UnknownFields);');
  Line('end;');
  Line('');
  Line('procedure ' + M.PasName + '.MergeFrom(AReader: TProtoReader);');
  if counts then
  begin
    Line('var');
    Line('  LCount: Integer;');
  end;
  Line('begin');
  Line('  while AReader.Next do');
  if Length(fields) = 0 then
    Line('    KeepUnknown(AReader);')
  else
  begin
    Line('    case AReader.Tag of');
    for i := 0 to High(fields) do
      ReadField(fields[i]);
    Line('    else');
    Line('      KeepUnknown(AReader);');
    Line('    end;');
  end;
  Line('end;');
end;

{ a method for clients: what follows the name of its class }
{ Of_: the class and a dot, or '' within it }
function ClientHead(M: TMethod; const Of_, Input, Output: string; Options: Boolean): string;
var
  a: string;
begin
  a := '';
  if not M.ClientStreams then
    a := 'ARequest: ' + Input;
  if not (M.ClientStreams or M.ServerStreams) then
    a := a + '; AReply: ' + Output;
  if Options then
  begin
    if a <> '' then
      a := a + '; ';
    a := a + 'const AOptions: TGrpcOptions';
  end;
  Result := Of_ + M.ClientName;
  if a <> '' then
    Result := Result + '(' + a + ')';
  if M.ClientStreams or M.ServerStreams then
    Result := 'function ' + Result + ': ' + M.ClientStream + ';'
  else
    Result := 'procedure ' + Result + ';';
end;

{ and one for servers }
function ServerHead(M: TMethod; const Input, Output: string): string;
begin
  Result := M.ServerName + '(';
  if M.ClientStreams or M.ServerStreams then
    Result := Result + 'AStream: ' + M.ServerStream
  else
    Result := Result + 'ACall: TGrpcServerCall';
  if not M.ClientStreams then
    Result := Result + '; ARequest: ' + Input;
  if not M.ServerStreams then
    Result := Result + '; AReply: ' + Output;
  Result := Result + '): async;';
end;

procedure TEmitter.DeclareService(S: TService);
var
  i: Integer;
  m: TMethod;
  q, a: string;
  streams: Boolean;
begin
  streams := false;
  for i := 0 to High(S.Methods) do
  begin
    m := S.Methods[i];
    if not (m.ClientStreams or m.ServerStreams) then
      continue;
    if not streams then
      Line('');
    streams := true;
    q := TypeName(m.Input);
    a := TypeName(m.Output);
    Line('  ' + m.ServerStream + ' = specialize TGrpcServerStream<' + q + ', ' + a + '>;');
    Line('  ' + m.ClientStream + ' = specialize TGrpcClientStream<' + a + ', ' + q + '>;');
  end;
  Line('');
  Comment('  ', S);
  Line('  { For a server: override the methods, and Register an object of it. They run');
  Line('    at the same time, for different calls. One that is not overridden answers');
  Line('    UNIMPLEMENTED. }');
  Line('  ' + S.ServerClass + ' = class');
  if Length(S.Methods) > 0 then
    Line('  private');
  for i := 0 to High(S.Methods) do
    Line('    procedure Handle' + S.Methods[i].ServerName + '(ACall: TGrpcServerCall);');
  Line('  public');
  for i := 0 to High(S.Methods) do
  begin
    m := S.Methods[i];
    Comment('    ', m);
    Line('    function ' + ServerHead(m, TypeName(m.Input), TypeName(m.Output)) + ' virtual;');
  end;
  Line('    { (free it after AServer) }');
  Line('    procedure Register(AServer: TGrpcServer);');
  Line('  end;');
  Line('');
  Comment('  ', S);
  Line('  { For a client: calls through AChannel, which stays the program''s. }');
  Line('  ' + S.ClientClass + ' = class');
  Line('  private');
  Line('    FChannel: TGrpcChannel;');
  Line('  public');
  Line('    constructor Create(AChannel: TGrpcChannel);');
  for i := 0 to High(S.Methods) do
  begin
    m := S.Methods[i];
    q := TypeName(m.Input);
    a := TypeName(m.Output);
    Comment('    ', m);
    Line('    ' + ClientHead(m, '', q, a, false));
    Line('    ' + ClientHead(m, '', q, a, true));
  end;
  Line('    property Channel: TGrpcChannel read FChannel;');
  Line('  end;');
end;

procedure TEmitter.ServiceMethods(S: TService);
var
  i, k: Integer;
  m: TMethod;
  q, a, path, options: string;
  streams: Boolean;
begin
  Line('');
  Line('{ ' + S.ServerClass + ' }');
  for i := 0 to High(S.Methods) do
  begin
    m := S.Methods[i];
    q := TypeName(m.Input);
    a := TypeName(m.Output);
    streams := m.ClientStreams or m.ServerStreams;
    Line('');
    Line('function ' + S.ServerClass + '.' + ServerHead(m, q, a));
    Line('begin');
    Line('  raise EGrpcError.Create(gsUnimplemented, ''' + S.Full + '.' + m.Name + ' is not there'');');
    Line('end;');
    Line('');
    Line('procedure ' + S.ServerClass + '.Handle' + m.ServerName + '(ACall: TGrpcServerCall);');
    Line('var');
    if streams then
      Line('  LStream: ' + m.ServerStream + ';');
    if not m.ClientStreams then
      Line('  LRequest: ' + q + ' owned;');
    if not m.ServerStreams then
      Line('  LReply: ' + a + ' owned;');
    Line('begin');
    if streams then
      Line('  LStream.Call := ACall;');
    if not m.ClientStreams then
    begin
      Line('  LRequest := ' + q + '.Create;');
      Line('  ACall.ReceiveOnly(LRequest);');
    end;
    if not m.ServerStreams then
      Line('  LReply := ' + a + '.Create;');
    if streams then
      path := 'LStream'
    else
      path := 'ACall';
    if not m.ClientStreams then
      path := path + ', LRequest';
    if not m.ServerStreams then
      path := path + ', LReply';
    { (not await: when the call is cancelled, it would not wait for the
      method, which uses these messages until it has left) }
    Line('  scope');
    Line('    spawn ' + m.ServerName + '(' + path + ');');
    Line('  end;');
    if not m.ServerStreams then
      Line('  ACall.Send(LReply);');
    Line('end;');
  end;
  Line('');
  Line('procedure ' + S.ServerClass + '.Register(AServer: TGrpcServer);');
  Line('begin');
  for i := 0 to High(S.Methods) do
    Line('  AServer.Add(''/' + S.Full + '/' + S.Methods[i].Name +
         ''', procedure(ACall: TGrpcServerCall) => Handle' + S.Methods[i].ServerName + '(ACall));');
  Line('end;');
  Line('');
  Line('{ ' + S.ClientClass + ' }');
  Line('');
  Line('constructor ' + S.ClientClass + '.Create(AChannel: TGrpcChannel);');
  Line('begin');
  Line('  inherited Create;');
  Line('  FChannel := AChannel;');
  Line('end;');
  for i := 0 to High(S.Methods) do
  begin
    m := S.Methods[i];
    q := TypeName(m.Input);
    a := TypeName(m.Output);
    path := '''/' + S.Full + '/' + m.Name + '''';
    for k := 0 to 1 do
    begin
      options := '';
      if k = 1 then
        options := ', AOptions';
      Line('');
      Line(ClientHead(m, S.ClientClass + '.', q, a, k = 1));
      Line('begin');
      if not (m.ClientStreams or m.ServerStreams) then
        Line('  FChannel.Call(' + path + ', ARequest, AReply' + options + ');')
      else if m.ClientStreams then
        Line('  Result := ' + m.ClientStream + '.Create(FChannel.Open(' + path + options + '));')
      else
      begin
        Line('  Result := ' + m.ClientStream + '.Create(FChannel.Open(' + path + options + '));');
        Line('  try');
        Line('    Result.Send(ARequest);');
        Line('    Result.CloseSend;');
        Line('  except');
        Line('    Result.Free;');
        Line('    raise;');
        Line('  end;');
      end;
      Line('end;');
    end;
  end;
end;

function TEmitter.Run: string;
var
  i: Integer;
  head, decls, bodies: string;
  services: Boolean;
begin
  NameFile(F);
  { what the unit uses is known at the end }
  FOut := '';
  services := WithServices and (Length(F.Services) > 0);
  if (Length(F.Messages) > 0) or (Length(F.Enums) > 0) or services then
  begin
    Line('');
    Line('type');
    for i := 0 to High(F.Messages) do
      Line('  ' + F.Messages[i].PasName + ' = class;');
    for i := 0 to High(F.Enums) do
    begin
      Comment('  ', F.Enums[i]);
      Line('  ' + F.Enums[i].PasName + ' = Integer;');
    end;
    for i := 0 to High(F.Messages) do
      DeclareClass(F.Messages[i]);
    if services then
      for i := 0 to High(F.Services) do
        DeclareService(F.Services[i]);
    DeclareConsts;
    if services then
    begin
      Line('');
      Line('const');
      for i := 0 to High(F.Services) do
        Line('  ' + F.Services[i].NameConst + ' = ''' + F.Services[i].Full + ''';');
    end;
  end;
  decls := FOut;
  FOut := '';
  for i := 0 to High(F.Messages) do
    Methods(F.Messages[i]);
  if services then
    for i := 0 to High(F.Services) do
      ServiceMethods(F.Services[i]);
  bodies := FOut;
  FOut := '';
  Line('{ Made by p3proto from ' + F.Name + ': change that file, not this one. }');
  Line('unit ' + F.UnitName + ';');
  Line('');
  Line('{$H+}');
  Line('');
  Line('interface');
  Line('');
  head := 'uses protobuf';
  if services then
    head := 'uses threading, protobuf, netgrpc';
  for i := 0 to High(FUses) do
    head := head + ', ' + FUses[i].UnitName;
  Line(head + ';');
  Result := FOut + decls + #10'implementation'#10 + bodies + #10'end.'#10;
end;

{ ---- the command line ---- }

procedure Usage;
begin
  Writeln('usage: p3proto [-I DIR]... [--out=DIR] FILE.proto...');
  Writeln('Writes the Pascal unit of each .proto file (proto3).');
  Writeln('  -I DIR, --proto-path=DIR   where the files and their imports are (default: .)');
  Writeln('  --out=DIR                  where the units go (default: .)');
  Writeln('  --no-services              only the messages: no unit then needs netgrpc');
end;

{ Path as it is seen from a root: what an import would call it }
function NameInRoots(const Path: string): string;
var
  i, k: Integer;
  p, root: string;
begin
  p := Path;
  for i := 1 to Length(p) do
    if p[i] = '\' then
      p[i] := '/';
  while Copy(p, 1, 2) = './' do
    Delete(p, 1, 2);
  for i := 0 to High(Roots) do
  begin
    root := Roots[i];
    for k := 1 to Length(root) do
      if root[k] = '\' then
        root[k] := '/';
    while Copy(root, 1, 2) = './' do
      Delete(root, 1, 2);
    while (Length(root) > 1) and (root[Length(root)] = '/') do
      SetLength(root, Length(root) - 1);
    if (root <> '') and (root <> '.') and (Copy(p, 1, Length(root) + 1) = root + '/') then
      exit(Copy(p, Length(root) + 2, MaxInt));
  end;
  { its name already, or below the current directory when that is a root }
  for i := 0 to High(Roots) do
    if FileExists(InRoot(Roots[i], p)) then
      exit(p);
  if not FileExists(Path) then
    raise ETranslate.Create('p3proto: error: there is no file "' + Path + '"');
  raise ETranslate.Create('p3proto: error: "' + Path + '" is not in a directory given with -I');
end;

procedure Main;
var
  i, n: Integer;
  a: string;
  named: array of string;
  units: array of string;
  chosen: array of TSourceFile;
  e: TEmitter;
  s: TFileStream;

  procedure AddRoot(const Dir: string);
  begin
    SetLength(Roots, Length(Roots) + 1);
    Roots[High(Roots)] := Dir;
  end;

  function Value: string;
  begin
    if i >= ParamCount then
      raise ETranslate.Create('p3proto: error: ' + a + ' needs a directory');
    i := i + 1;
    Result := ParamStr(i);
  end;

begin
  i := 0;
  while i < ParamCount do
  begin
    i := i + 1;
    a := ParamStr(i);
    if (a = '-h') or (a = '--help') then
    begin
      Usage;
      exit;
    end
    else if a = '-I' then
      AddRoot(Value)
    else if Copy(a, 1, 13) = '--proto-path=' then
      AddRoot(Copy(a, 14, MaxInt))
    else if Copy(a, 1, 6) = '--out=' then
      OutDir := Copy(a, 7, MaxInt)
    else if a = '--no-services' then
      WithServices := false
    else if a = '--out' then
      OutDir := Value
    else if Copy(a, 1, 2) = '-I' then
      AddRoot(Copy(a, 3, MaxInt))
    else if Copy(a, 1, 1) = '-' then
      raise ETranslate.Create('p3proto: error: there is no option ' + a + ' (see --help)')
    else
    begin
      SetLength(named, Length(named) + 1);
      named[High(named)] := a;
    end;
  end;
  if Length(named) = 0 then
  begin
    Usage;
    Halt(1);
  end;
  if Length(Roots) = 0 then
    AddRoot('.');
  SetLength(chosen, Length(named));
  for n := 0 to High(named) do
    chosen[n] := LoadFile(NameInRoots(named[n]), nil, 0, 0);
  { all of them are right: now they are written }
  SetLength(units, Length(named));
  for n := 0 to High(named) do
  begin
    e := TEmitter.Create(chosen[n]);
    units[n] := e.Run;
  end;
  for n := 0 to High(named) do
  begin
    s := TFileStream.Create(InRoot(OutDir, chosen[n].UnitName + '.pas'), fmCreate);
    s.WriteBuffer(units[n][1], Length(units[n]));
    s.Free;
  end;
end;

begin
  try
    Main;
  except
    on E: ETranslate do
    begin
      Writeln(E.Text);
      Halt(1);
    end;
    on E: Exception do
    begin
      Writeln('p3proto: error: ', E.Message);
      Halt(1);
    end;
  end;
end.
