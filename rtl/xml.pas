{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit xml;
(* XML 1.0, after Rust's quick-xml and roxmltree, and built to the same shape
   as unit json.

   TXmlReader is a pull reader: Read moves to the next token (the XML
   declaration, a DOCTYPE, a processing instruction, a comment, the start or
   end of an element, character data, a CDATA section) and checks XML 1.0
   well-formedness on the way. A self-closing tag <item id="1"/> yields
   xtStartElement (IsEmptyElement = True, attributes available) followed on
   the next Read by xtEndElement, so callers handle <item/> and <item></item>
   the same way. Skip jumps over a whole element subtree. Everything else in
   this unit is built on it.

   Speed: text runs, attribute values, comments, CDATA, UTF-8 ASCII checks,
   entity decoding, escaping and Skip scan 16 bytes at a time with SIMD
   vectors (vector[16] of Byte); unescaped names, attributes and text are
   zero-copy slices until asked for as strings, and NameEquals / AttrEquals
   compare in place 8 bytes at a time without allocating. External DTDs and
   custom entity expansions are never evaluated (immune to XXE and Billion
   Laughs).

   Errors raise EXmlError, with the byte offset (0-based), line and column
   (1-based) and Reason. Strings are checked to be valid UTF-8 unless
   xroNoUtf8Check is passed. *)

{$H+}
{$modeswitch advancedrecords}

interface

uses sysutils;

type
  EXmlError = class(Exception)
  public
    Offset, Line, Column: Integer;
    Reason: string;
  end;

  TXmlToken = (
    xtNone,
    xtDeclaration,
    xtDoctype,
    xtPI,
    xtComment,
    xtStartElement,
    xtEndElement,
    xtText,
    xtCData,
    xtEnd
  );

  TXmlReaderOption = (
    xroNoUtf8Check,
    xroIgnoreComments,
    xroIgnoreWhitespace,
    xroFragment
  );
  TXmlReaderOptions = set of TXmlReaderOption;

  TXmlRawAttr = record
    NameStart, NameLen, NameColon: Integer;
    ValStart, ValLen: Integer;
    Escaped: Boolean;
  end;

  TXmlNsBinding = record
    Depth: Integer;
    PrefixStart, PrefixLen: Integer;
    Uri: string;
  end;

  TXmlOpenElem = record
    NameStart, NameLen, NameColon: Integer;
    NsMark: Integer;
  end;

  TXmlReader = class
  private
    FText: string;
    FP: PChar;
    FBase, FLen, FPos: Integer;
    FToken: TXmlToken;
    FNameStart, FNameLen, FNameColon: Integer;
    FStart, FStop: Integer;
    FEscaped: Boolean;
    FIsEmpty: Boolean;
    FPendingEmptyEnd: Boolean;
    FPendingNsPop: Integer;
    FIsWhitespace: Boolean;
    FAttrs: array of TXmlRawAttr;
    FAttrCount: Integer;
    FStack: array of TXmlOpenElem;
    FDepth, FMaxDepth: Integer;
    FNs: array of TXmlNsBinding;
    FNsCount: Integer;
    FSeenDecl, FSeenDoctype, FSeenRoot, FRootClosed: Boolean;
    FDeclVersion, FDeclEncoding, FDeclStandalone: string;
    FOptions: TXmlReaderOptions;
    procedure Fail(const Reason: string; At: Integer);
    function ScanName(out Start, Len, Colon: Integer): Boolean;
    procedure CheckUtf8Range(Start, Stop: Integer);
    procedure ValidateEntityAt(var PosIdx: Integer; StopIdx: Integer);
    procedure ParseAttributes(AllowXmlDecl: Boolean);
    procedure PushElement(NameStart, NameLen, NameColon, NsMark: Integer);
    procedure PopElement;
    procedure ReadDeclarationOrPI(TagAt: Integer);
    procedure ReadComment(TagAt: Integer);
    procedure ReadCData(TagAt: Integer);
    procedure ReadDoctype(TagAt: Integer);
    procedure ReadStartOrEmptyTag(TagAt: Integer);
    procedure ReadEndTag(TagAt: Integer);
    procedure ReadTextRun;
    procedure SkipElementSubtree;
    function LookupNamespace(PrefixStart, PrefixLen: Integer): string;
  public
    constructor Create(const Text: string; Options: TXmlReaderOptions = []);
    constructor CreateRange(const Text: string; Start, Len: Integer;
                            Options: TXmlReaderOptions = []);
    function Read: Boolean;
    procedure Skip;
    { When at xtStartElement, reads and concatenates any inner text/CDATA up
      to its matching xtEndElement (raises EXmlError if a child element is met) }
    function ReadElementText: string;
    property Token: TXmlToken read FToken;
    { Element name (xtStartElement/xtEndElement), PI target (xtPI), or DOCTYPE name }
    function Name: string;
    function Prefix: string;
    function LocalName: string;
    function NamespaceUri: string;
    function NameEquals(const S: string): Boolean;
    function LocalNameEquals(const S: string): Boolean;
    { Decoded text (xtText, xtCData, xtComment, xtPI) }
    function AsString: string;
    function RawText: string;
    function AsInt64: Int64;
    function AsUInt64: QWord;
    function AsDouble: Double;
    function AsBoolean: Boolean;
    function IsEmptyElement: Boolean;
    function IsWhitespace: Boolean;
    { Attributes of the current xtStartElement }
    property AttrCount: Integer read FAttrCount;
    function AttrName(I: Integer): string;
    function AttrPrefix(I: Integer): string;
    function AttrLocalName(I: Integer): string;
    function AttrNamespaceUri(I: Integer): string;
    function AttrValue(I: Integer): string;
    function AttrNameEquals(I: Integer; const S: string): Boolean;
    function AttrValueEquals(I: Integer; const S: string): Boolean;
    function AttrAsInt64(I: Integer): Int64;
    function AttrAsUInt64(I: Integer): QWord;
    function AttrAsDouble(I: Integer): Double;
    function AttrAsBoolean(I: Integer): Boolean;
    function ParseTextInt64(const S: string): Int64;
    function ParseTextUInt64(const S: string): QWord;
    function ParseTextDouble(const S: string): Double;
    function ParseTextBoolean(const S: string): Boolean;
    function FindAttr(const AttrNameStr: string): Integer;
    function HasAttr(const AttrNameStr: string): Boolean;
    function Attr(const AttrNameStr: string): string;
    function AttrDef(const AttrNameStr, Default: string): string;
    function TryAttr(const AttrNameStr: string; out Value: string): Boolean;
    function AttrInt64(const AttrNameStr: string; Default: Int64 = 0): Int64;
    function AttrDouble(const AttrNameStr: string; Default: Double = 0.0): Double;
    function AttrBoolean(const AttrNameStr: string; Default: Boolean = False): Boolean;
    { XML declaration fields when xtDeclaration was seen }
    property Version: string read FDeclVersion;
    property Encoding: string read FDeclEncoding;
    property Standalone: string read FDeclStandalone;
    property TokenStart: Integer read FStart;
    property TokenStop: Integer read FStop;
    property TokenEscaped: Boolean read FEscaped;
    property NameOffset: Integer read FNameStart;
    property NameLength: Integer read FNameLen;
    property Position: Integer read FPos;
    property Depth: Integer read FDepth;
    property MaxDepth: Integer read FMaxDepth write FMaxDepth;
    property Text: string read FText;
    procedure Error(const Reason: string; At: Integer);
    procedure Expected(const What: string);
  end;

  { --- Arena DOM (TXmlDocument & TXmlNode) --- }

  TXmlKind = (xkElement, xkText, xkCData, xkComment, xkPI);

  TXmlDocument = class;
  TXmlWriter = class;

  PXmlRec = ^TXmlRec;

  TXmlDomAttr = record
    NameInSource: Boolean;
    NameStart, NameLen, NameColon: Integer;
    NameStr: string;
    ValInSource, ValEscaped: Boolean;
    ValStart, ValLen: Integer;
    ValStr: string;
  end;

  TXmlRec = record
    Kind: TXmlKind;
    Parent: PXmlRec;
    NameInSource: Boolean;
    NameStart, NameLen, NameColon: Integer;
    NameStr: string;
    ValInSource, ValEscaped: Boolean;
    ValStart, ValLen: Integer;
    ValStr: string;
    AttrCount: Integer;
    Attrs: array of TXmlDomAttr;
    Count: Integer;
    Children: array of PXmlRec;
    Slots: array of Integer;
    Indexed: Integer;
  end;

  { Index key for Node['book'], Node['@id'], Node[0] }
  TXmlKey = record
    Name: string;
    Index: Integer; { -1 for child/attr name; >= 0 for I-th child element }
    class operator :=(const S: string): TXmlKey;
    class operator :=(I: Integer): TXmlKey;
  end;

  TXmlAttr = record
    Name: string;
    Value: string;
  end;

  TXmlNode = record
  private
    FNode: PXmlRec;
    FDoc: TXmlDocument;
    FAttrIndex: Integer; { -1 for a node; >= 0 when representing Node['@attr'] }
    function GetItem(const K: TXmlKey): TXmlNode;
    procedure NeedElement(const Op: string);
  public
    function Exists: Boolean;
    function IsAttribute: Boolean;
    function Kind: TXmlKind;
    function IsElement: Boolean;
    function IsText: Boolean;
    function IsCData: Boolean;
    function IsComment: Boolean;
    function IsPI: Boolean;
    function Name: string;
    function Prefix: string;
    function LocalName: string;
    function NamespaceUri: string;
    procedure SetName(const NewName: string);
    { Concatenated text/CDATA inside an element, or the node/attribute text }
    function Text: string;
    function AsString: string;
    function AsInt64: Int64;
    function AsUInt64: QWord;
    function AsDouble: Double;
    function AsBoolean: Boolean;
    function AsStringDef(const Default: string): string;
    function AsInt64Def(Default: Int64): Int64;
    function AsDoubleDef(Default: Double): Double;
    function AsBooleanDef(Default: Boolean): Boolean;
    { Attributes }
    function AttrCount: Integer;
    function AttrName(I: Integer): string;
    function AttrValue(I: Integer): string;
    function HasAttr(const AttrNameStr: string): Boolean;
    function Attr(const AttrNameStr: string): string;
    function AttrDef(const AttrNameStr, Default: string): string;
    function TryAttr(const AttrNameStr: string; out Value: string): Boolean;
    procedure SetAttr(const AttrNameStr, Value: string); overload;
    procedure SetAttr(const AttrNameStr: string; Value: Int64); overload;
    procedure SetAttr(const AttrNameStr: string; Value: Double); overload;
    procedure SetAttr(const AttrNameStr: string; Value: Boolean); overload;
    function RemoveAttr(const AttrNameStr: string): Boolean;
    { Tree navigation }
    function Parent: TXmlNode;
    function Count: Integer;
    function At(I: Integer): TXmlNode;
    function ElementCount: Integer;
    function ChildAt(I: Integer): TXmlNode;
    function Child(const ChildName: string): TXmlNode;
    function HasChild(const ChildName: string): Boolean;
    property Items[const K: TXmlKey]: TXmlNode read GetItem; default;
    { Path query: '/catalog/book/0/title' or 'book[1]/@id' }
    function Path(const Query: string): TXmlNode;
    { Mutation }
    function AddElement(const ChildName: string): TXmlNode; overload;
    function AddElement(const ChildName, TextValue: string): TXmlNode; overload;
    function AddText(const S: string): TXmlNode;
    function AddCData(const S: string): TXmlNode;
    function AddComment(const S: string): TXmlNode;
    function AddPI(const Target, Data: string): TXmlNode;
    procedure SetText(const S: string);
    procedure RemoveChild(I: Integer);
    procedure ClearChildren;
    { Serialization }
    function ToXml(Pretty: Boolean = False): string;
    procedure WriteTo(W: TXmlWriter);
    property Document: TXmlDocument read FDoc;
  end;

  TXmlDocument = class
  private
    FSource: string;
    FBlocks: array of array of TXmlRec;
    FUsed: Integer;
    FRoot: PXmlRec;
    FNodes: array of PXmlRec;
    FNodeCount: Integer;
    FHasDeclaration: Boolean;
    FVersion, FEncoding, FStandalone: string;
    function NewNode(K: TXmlKind): PXmlRec;
    function Handle(N: PXmlRec; AttrIdx: Integer = -1): TXmlNode;
    function RecName(N: PXmlRec): string;
    function RecAttrName(const A: TXmlDomAttr): string;
    function RecAttrValue(const A: TXmlDomAttr): string;
    function RecValue(N: PXmlRec): string;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Load(const Text: string; Options: TXmlReaderOptions = []);
    function Root: TXmlNode;
    function SetRootElement(const RootName: string): TXmlNode;
    function AddComment(const S: string): TXmlNode;
    function AddPI(const Target, Data: string): TXmlNode;
    function TopCount: Integer;
    function TopAt(I: Integer): TXmlNode;
    property HasDeclaration: Boolean read FHasDeclaration write FHasDeclaration;
    property Version: string read FVersion write FVersion;
    property Encoding: string read FEncoding write FEncoding;
    property Standalone: string read FStandalone write FStandalone;
    function ToXml(Pretty: Boolean = False): string;
    procedure WriteTo(W: TXmlWriter);
  end;

  { --- Lazy zero-DOM queries (TXmlLazy) --- }

  TXmlLazy = record
  private
    FText: string;
    FStart, FLen: Integer;
    FIsAttr: Boolean;
    FAttrEscaped: Boolean;
  public
    function Exists: Boolean;
    function IsAttribute: Boolean;
    function Raw: string;
    function Name: string;
    function Attr(const AttrNameStr: string): string;
    function HasAttr(const AttrNameStr: string): Boolean;
    function Text: string;
    function AsString: string;
    function AsInt64: Int64;
    function AsUInt64: QWord;
    function AsDouble: Double;
    function AsBoolean: Boolean;
    function Get(const Steps: array of TXmlKey): TXmlLazy;
    function GetPath(const Query: string): TXmlLazy;
    function Parse: TXmlDocument;
    property Source: string read FText;
    property Start: Integer read FStart;
    property Len: Integer read FLen;
  end;

  { --- Writing (TXmlWriter) --- }

  TXmlCharBuf = array of Char;

  TXmlWriterFrame = record
    Name: string;
    TagOpen: Boolean;
    HasElementChild: Boolean;
    HasTextChild: Boolean;
  end;

  TXmlWriter = class
  private
    FBuf: TXmlCharBuf;
    FLen: Integer;
    FPretty: Boolean;
    FStack: array of TXmlWriterFrame;
    FDepth: Integer;
    FTopItems: Integer;
    procedure CloseOpenTag;
    procedure Indent(Level: Integer);
  public
    constructor Create(Pretty: Boolean = False);
    procedure Declaration(const Version: string = '1.0';
                          const Encoding: string = 'UTF-8';
                          const Standalone: string = '');
    procedure StartElement(const ElemName: string);
    procedure EndElement;
    procedure Attr(const AttrNameStr, Value: string); overload;
    procedure Attr(const AttrNameStr: string; Value: Int64); overload;
    procedure Attr(const AttrNameStr: string; Value: Double); overload;
    procedure Attr(const AttrNameStr: string; Value: Boolean); overload;
    procedure AttrUInt64(const AttrNameStr: string; Value: QWord);
    procedure Text(const S: string);
    procedure Value(I: Int64); overload;
    procedure Value(D: Double); overload;
    procedure Value(B: Boolean); overload;
    procedure ValueUInt64(Q: QWord);
    procedure Element(const ElemName, TextValue: string); overload;
    procedure Element(const ElemName: string; Value: Int64); overload;
    procedure Element(const ElemName: string; Value: Double); overload;
    procedure Element(const ElemName: string; Value: Boolean); overload;
    procedure CData(const S: string);
    procedure Comment(const S: string);
    procedure PI(const Target, Data: string);
    procedure Raw(const XmlText: string);
    procedure RawChars(const S: specialize TReadOnlySpan<Char>);
    function AsXml: string;
    procedure Clear;
  end;

{ Top-level helpers }
function XmlParse(const Text: string;
                  Options: TXmlReaderOptions = []): TXmlDocument;
function XmlValid(const Text: string): Boolean;
function XmlGet(const Text: string; const Steps: array of TXmlKey): TXmlLazy;
function XmlGetPath(const Text, Query: string): TXmlLazy;
function XmlLazy(const Text: string): TXmlLazy;
function XmlLazyElements(const Text: string;
                         const ChildName: string = ''): iterator TXmlLazy; overload;
function XmlLazyElements(const L: TXmlLazy;
                         const ChildName: string = ''): iterator TXmlLazy; overload;
function XmlChildren(const N: TXmlNode): iterator TXmlNode;
function XmlElements(const N: TXmlNode): iterator TXmlNode;
function XmlElementsNamed(const N: TXmlNode;
                          const ChildName: string): iterator TXmlNode;
function XmlAttrs(const N: TXmlNode): iterator TXmlAttr;

procedure XmlLineColumn(const Text: string; Offset: Integer;
                        out Line, Column: Integer);
function XmlEscape(const S: string; ForAttribute: Boolean = False): string;
procedure XmlEscapeTo(var Buf: TXmlCharBuf; var Len: Integer;
                      const S: string; ForAttribute: Boolean = False);
function XmlUnescape(const S: string; ForAttribute: Boolean = False): string;
function XmlValidUtf8(const S: string): Boolean;
function XmlHasNonSpace(const S: string): Boolean;

implementation

uses json;

{$R-}{$Q-}

type
  PQWord = ^QWord;
  TBytes16 = vector[16] of Byte;

const
  XML_NS_URI = 'http://www.w3.org/XML/1998/namespace';
  XMLNS_URI  = 'http://www.w3.org/2000/xmlns/';

  { Bit 1: ASCII NameStartChar (A..Z, a..z, _, :);
    Bit 2: ASCII NameChar (A..Z, a..z, 0..9, _, :, -, .) }
  NameFlags: array[0..255] of Byte = (
    0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0, 0,0,0,0,0,2,2,0, 2,2,2,2,2,2,2,2, 2,2,3,0,0,0,0,0,
    0,3,3,3,3,3,3,3, 3,3,3,3,3,3,3,3, 3,3,3,3,3,3,3,3, 3,3,3,0,0,0,0,3,
    0,3,3,3,3,3,3,3, 3,3,3,3,3,3,3,3, 3,3,3,3,3,3,3,3, 3,3,3,0,0,0,0,0,
    0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0
  );

{ ---- Line/Column, UTF-8, and Low-Level Buffer Helpers ---- }

procedure XmlLineColumn(const Text: string; Offset: Integer;
                        out Line, Column: Integer);
  requires Length(Text) < MaxInt;
  ensures (Line >= 1) and (Column >= 1);
  modifies nothing;
var
  I: Integer;
begin
  Line := 1;
  Column := 1;
  if Offset > Length(Text) then
    Offset := Length(Text);
  for I := 1 to Offset do
  begin
    invariant (Line >= 1) and (Line <= I) and (Column >= 1) and (Column <= I);
    if Text[I] = #10 then
    begin
      Inc(Line);
      Column := 1;
    end
    else
      Inc(Column);
  end;
end;

function RaiseXmlErrorAt(const Text, Reason: string; At: Integer): EXmlError;
  ensures Result <> nil;
  modifies nothing;
var
  L, C: Integer;
begin
  if At < 0 then
    At := 0;
  XmlLineColumn(Text, At, L, C);
  Result := EXmlError.Create(Reason + ' at line ' + IntToStr(L) +
                             ' column ' + IntToStr(C));
  Result.Offset := At;
  Result.Line := L;
  Result.Column := C;
  Result.Reason := Reason;
end;

function DecodeUtf8Scalar(const S: string; I, Len: Integer;
                          out CodePoint, ByteLen: Integer): Boolean;
  requires (I >= 0) and (Len <= Length(S));
  ensures Result implies ((ByteLen >= 1) and (ByteLen <= 4) and (ByteLen <= Len - I));
  ensures Result implies ((CodePoint >= 0) and (CodePoint <= $10FFFF) and
    ((CodePoint < $D800) or (CodePoint > $DFFF)));
  modifies nothing;
var
  B0, B1, B2, B3: Byte;
begin
  Result := False;
  CodePoint := 0;
  ByteLen := 0;
  if I >= Len then
    Exit;
  B0 := Ord(S[1 + I]);
  if B0 < $80 then
  begin
    CodePoint := B0;
    ByteLen := 1;
    Exit(True);
  end;
  if (B0 >= $C2) and (B0 <= $DF) then
  begin
    if I > Len - 2 then Exit;
    B1 := Ord(S[2 + I]);
    if (B1 < $80) or (B1 > $BF) then Exit;
    CodePoint := ((B0 and $1F) shl 6) or (B1 and $3F);
    ByteLen := 2;
    Exit(True);
  end;
  if (B0 >= $E0) and (B0 <= $EF) then
  begin
    if I > Len - 3 then Exit;
    B1 := Ord(S[2 + I]);
    B2 := Ord(S[3 + I]);
    if (B2 < $80) or (B2 > $BF) then Exit;
    case B0 of
      $E0: if (B1 < $A0) or (B1 > $BF) then Exit;
      $ED: if (B1 < $80) or (B1 > $9F) then Exit;
    else
      if (B1 < $80) or (B1 > $BF) then Exit;
    end;
    CodePoint := ((B0 and $0F) shl 12) or ((B1 and $3F) shl 6) or (B2 and $3F);
    ByteLen := 3;
    Exit(True);
  end;
  if (B0 >= $F0) and (B0 <= $F4) then
  begin
    if I > Len - 4 then Exit;
    B1 := Ord(S[2 + I]);
    B2 := Ord(S[3 + I]);
    B3 := Ord(S[4 + I]);
    if (B2 < $80) or (B2 > $BF) or (B3 < $80) or (B3 > $BF) then Exit;
    case B0 of
      $F0: if (B1 < $90) or (B1 > $BF) then Exit;
      $F4: if (B1 < $80) or (B1 > $8F) then Exit;
    else
      if (B1 < $80) or (B1 > $BF) then Exit;
    end;
    CodePoint := ((B0 and $07) shl 18) or ((B1 and $3F) shl 12) or
                 ((B2 and $3F) shl 6) or (B3 and $3F);
    ByteLen := 4;
    Exit(True);
  end;
end;

function IsValidXmlChar(CP: Integer): Boolean; inline;
  modifies nothing;
begin
  Result := (CP = $9) or (CP = $A) or (CP = $D) or
            ((CP >= $20) and (CP <= $D7FF)) or
            ((CP >= $E000) and (CP <= $FFFD)) or
            ((CP >= $10000) and (CP <= $10FFFF));
end;

function IsXmlNameStartScalar(CP: Integer): Boolean;
  modifies nothing;
begin
  Result := ((CP >= $C0) and (CP <= $D6)) or
            ((CP >= $D8) and (CP <= $F6)) or
            ((CP >= $F8) and (CP <= $2FF)) or
            ((CP >= $370) and (CP <= $37D)) or
            ((CP >= $37F) and (CP <= $1FFF)) or
            ((CP >= $200C) and (CP <= $200D)) or
            ((CP >= $2070) and (CP <= $218F)) or
            ((CP >= $2C00) and (CP <= $2FEF)) or
            ((CP >= $3001) and (CP <= $D7FF)) or
            ((CP >= $F900) and (CP <= $FDCF)) or
            ((CP >= $FDF0) and (CP <= $FFFD)) or
            ((CP >= $10000) and (CP <= $EFFFF));
end;

function IsXmlNameCharScalar(CP: Integer): Boolean;
  modifies nothing;
begin
  Result := IsXmlNameStartScalar(CP) or (CP = $B7) or
            ((CP >= $0300) and (CP <= $036F)) or
            ((CP >= $203F) and (CP <= $2040));
end;

function XmlValidUtf8(const S: string): Boolean;
begin
  Result := JsonValidUtf8(S);
end;

function XmlHasNonSpace(const S: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to Length(S) do
    if not ((S[I] = ' ') or (S[I] = #9) or (S[I] = #10) or (S[I] = #13)) then
      Exit(True);
  Result := False;
end;

function IsXmlSpace(C: Char): Boolean; inline;
begin
  Result := (C = ' ') or (C = #10) or (C = #9) or (C = #13);
end;

function BytesEqual(P, Q: PChar; N: Integer): Boolean; inline;
var
  I: Integer;
begin
  I := 0;
  unsafe
    while I <= N - 8 do
    begin
      if PQWord(P + I)^ <> PQWord(Q + I)^ then
        Exit(False);
      Inc(I, 8);
    end;
    while I < N do
    begin
      if P[I] <> Q[I] then
        Exit(False);
      Inc(I);
    end;
  end;
  Result := True;
end;

function SliceEqualsStr(const Src: string; Start, Len: Integer; const S: string): Boolean; inline;
  modifies nothing;
begin
  if Len <> Length(S) then
    Exit(False);
  if Len = 0 then
    Exit(True);
  unsafe
  Result := BytesEqual(PChar(Src) + Start, PChar(S), Len);
  end;
end;

function HashSlice(P: PChar; Len: Integer): Cardinal; inline;
var
  I: Integer;
  H: Cardinal;
begin
  H := 2166136261;
  unsafe
    for I := 0 to Len - 1 do
      H := (H xor Cardinal(Ord(P[I]))) * 16777619;
  end;
  if H = 0 then
    H := 1;
  Result := H;
end;

{ Room in Buf for N more bytes after the Len used: twice what there was, up to
  maxint. Nothing here may wrap (this unit does not check overflow): the write
  after it would be outside the buffer. Bytes past maxint: EIntOverflow. }
[NoInline]
procedure GrowBuf(var Buf: TXmlCharBuf; Len, N: Integer);
  requires (Len >= 0) and (N >= 0);
  ensures Length(Buf) - Len >= N;
  modifies nothing;
var
  Need, Cap: Integer;
begin
  {$push}{$Q+}
  Need := Len + N;
  {$pop}
  Cap := Length(Buf);
  if Cap <= MaxInt div 2 then
    Cap := Cap * 2
  else
    Cap := MaxInt;
  if Cap < Need then
    if Need <= MaxInt - 64 then
      Cap := Need + 64
    else
      Cap := MaxInt;
  SetLength(Buf, Cap);
end;

procedure AddChars(var Buf: TXmlCharBuf; var Len: Integer;
                   const S: specialize TReadOnlySpan<Char>);
  requires (Len >= 0) and (Len <= Length(Buf));
  ensures (Len >= old(Len)) and (Len <= Length(Buf));
  modifies nothing;
var
  N: Integer;
begin
  N := Length(S);
  if N <= 0 then
    Exit;
  if N > Length(Buf) - Len then
    GrowBuf(Buf, Len, N);
  SpanCopy(S, Buf[Len..Len + N - 1]);
  Inc(Len, N);
end;

procedure AddChar(var Buf: TXmlCharBuf; var Len: Integer; C: Char); inline;
  requires (Len >= 0) and (Len <= Length(Buf));
  ensures (Len >= 1) and (Len - 1 = old(Len)) and (Len <= Length(Buf));
  modifies nothing;
begin
  if Len >= Length(Buf) then
    GrowBuf(Buf, Len, 1);
  Buf[Len] := C;
  Inc(Len);
end;

procedure AddStr(var Buf: TXmlCharBuf; var Len: Integer; const S: string); inline;
  requires (Len >= 0) and (Len <= Length(Buf));
  ensures (Len >= old(Len)) and (Len <= Length(Buf));
  modifies nothing;
begin
  if S <> '' then
    AddChars(Buf, Len, S[1..Length(S)]);
end;

procedure AppendUtf8Scalar(var Buf: TXmlCharBuf; var Len: Integer; CP: Integer); inline;
  requires (CP >= 0) and (CP <= $10FFFF);
  requires (Len >= 0) and (Len <= Length(Buf));
  ensures (Len > old(Len)) and (Len <= Length(Buf));
  modifies nothing;
begin
  if CP < $80 then
    AddChar(Buf, Len, Chr(CP))
  else if CP < $800 then
  begin
    AddChar(Buf, Len, Chr($C0 or (CP shr 6)));
    AddChar(Buf, Len, Chr($80 or (CP and $3F)));
  end
  else if CP < $10000 then
  begin
    AddChar(Buf, Len, Chr($E0 or (CP shr 12)));
    AddChar(Buf, Len, Chr($80 or ((CP shr 6) and $3F)));
    AddChar(Buf, Len, Chr($80 or (CP and $3F)));
  end
  else
  begin
    AddChar(Buf, Len, Chr($F0 or (CP shr 18)));
    AddChar(Buf, Len, Chr($80 or ((CP shr 12) and $3F)));
    AddChar(Buf, Len, Chr($80 or ((CP shr 6) and $3F)));
    AddChar(Buf, Len, Chr($80 or (CP and $3F)));
  end;
end;

procedure AppendInt64ToBuf(var Buf: TXmlCharBuf; var Len: Integer; V: Int64);
var
  Digits: array[0..23] of Char;
  U: QWord;
  N: Integer;
begin
  if V < 0 then
  begin
    AddChar(Buf, Len, '-');
    if V = Low(Int64) then
      U := QWord(High(Int64)) + 1
    else
      U := QWord(-V);
  end
  else
    U := QWord(V);
  N := 0;
  repeat
    Digits[N] := Chr(Ord('0') + Integer(U mod 10));
    U := U div 10;
    Inc(N);
  until U = 0;
  while N > 0 do
  begin
    Dec(N);
    AddChar(Buf, Len, Digits[N]);
  end;
end;

procedure AppendUInt64ToBuf(var Buf: TXmlCharBuf; var Len: Integer; U: QWord);
  requires (Len >= 0) and (Len <= Length(Buf));
  ensures (Len >= old(Len)) and (Len <= Length(Buf));
  modifies nothing;
var
  Digits: array[0..23] of Char;
  N: Integer;
begin
  N := 0;
  repeat
    { (a digit less each time: no more than 20) }
    invariant (N >= 0) and (N <= 19) and ((N = 0) or (U > 0));
    invariant (N >= 1) implies (U <= 1844674407370955161);
    invariant (N >= 2) implies (U <= 184467440737095516);
    invariant (N >= 3) implies (U <= 18446744073709551);
    invariant (N >= 4) implies (U <= 1844674407370955);
    invariant (N >= 5) implies (U <= 184467440737095);
    invariant (N >= 6) implies (U <= 18446744073709);
    invariant (N >= 7) implies (U <= 1844674407370);
    invariant (N >= 8) implies (U <= 184467440737);
    invariant (N >= 9) implies (U <= 18446744073);
    invariant (N >= 10) implies (U <= 1844674407);
    invariant (N >= 11) implies (U <= 184467440);
    invariant (N >= 12) implies (U <= 18446744);
    invariant (N >= 13) implies (U <= 1844674);
    invariant (N >= 14) implies (U <= 184467);
    invariant (N >= 15) implies (U <= 18446);
    invariant (N >= 16) implies (U <= 1844);
    invariant (N >= 17) implies (U <= 184);
    invariant (N >= 18) implies (U <= 18);
    invariant (N >= 19) implies (U <= 1);
    Digits[N] := Chr(Ord('0') + Integer(U mod 10));
    U := U div 10;
    Inc(N);
  until U = 0;
  while N > 0 do
  begin
    invariant (N <= 20) and (Len >= old(Len)) and (Len >= 0) and (Len <= Length(Buf));
    Dec(N);
    AddChar(Buf, Len, Digits[N]);
  end;
end;

{ ---- SIMD Escaping & Entity Unescaping ---- }

procedure XmlEscapeTo(var Buf: TXmlCharBuf; var Len: Integer;
                      const S: string; ForAttribute: Boolean);
var
  I, Run, N: Integer;
  M: QWord;
  V: TBytes16;
  C: Char;
  NeedEsc: Boolean;
begin
  N := Length(S);
  I := 0;
  Run := 0;
  while I < N do
  begin
    if I <= N - 16 then
    begin
      V := VectorLoad(TBytes16, S, 1 + I);
      if ForAttribute then
        M := VectorMask((V = Ord('&')) or (V = Ord('<')) or (V = Ord('>')) or
                        (V = Ord('"')) or (V = 9) or (V = 10) or (V = 13))
      else
        M := VectorMask((V = Ord('&')) or (V = Ord('<')) or (V = Ord('>')) or
                        (V = 13));
      if M = 0 then
      begin
        Inc(I, 16);
        Continue;
      end;
      Inc(I, CountTrailingZeros(M));
    end;
    C := S[1 + I];
    if ForAttribute then
      NeedEsc := (C = '&') or (C = '<') or (C = '>') or (C = '"') or
                 (C = #9) or (C = #10) or (C = #13)
    else
      NeedEsc := (C = '&') or (C = '<') or (C = '>') or (C = #13);
    if NeedEsc then
    begin
      if I > Run then
        AddChars(Buf, Len, S[1 + Run..I]);
      case C of
        '&': AddStr(Buf, Len, '&amp;');
        '<': AddStr(Buf, Len, '&lt;');
        '>': AddStr(Buf, Len, '&gt;');
        '"': AddStr(Buf, Len, '&quot;');
        #9:  AddStr(Buf, Len, '&#x9;');
        #10: AddStr(Buf, Len, '&#xA;');
        #13: AddStr(Buf, Len, '&#xD;');
      end;
      Run := I + 1;
    end;
    Inc(I);
  end;
  if N > Run then
    AddChars(Buf, Len, S[1 + Run..N]);
end;

function XmlEscape(const S: string; ForAttribute: Boolean): string;
var
  Buf: TXmlCharBuf;
  Len: Integer;
begin
  if S = '' then
    Exit('');
  GrowBuf(Buf, 0, Length(S));
  Len := 0;
  XmlEscapeTo(Buf, Len, S, ForAttribute);
  if Len = 0 then
    Exit('');
  Result := SpanToString(Buf[0..Len - 1]);
end;

{ Parses the entity starting at Text[1 + AmpIdx] ('&') up to ';', returning
  CodePoint (>= 0) and advancing NextIdx past ';'. Raises EXmlError if invalid. }
function ParseEntityRef(const Text: string; AmpIdx, StopIdx: Integer;
                        out CodePoint, NextIdx: Integer): Boolean;
  requires (AmpIdx >= 0) and (AmpIdx < StopIdx) and (StopIdx <= Length(Text));
  requires Length(Text) < MaxInt;
  modifies nothing;
var
  Semi, I, Len, D: Integer;
  V: Int64;
  C: Char;
begin
  Result := False;
  CodePoint := 0;
  Semi := AmpIdx + 1;
  while (Semi < StopIdx) and (Semi - AmpIdx <= 14) and (Text[1 + Semi] <> ';') do
  begin
    invariant (Semi > AmpIdx) and (Semi <= StopIdx);
    decreases StopIdx - Semi;
    Inc(Semi);
  end;
  if (Semi >= StopIdx) or (Text[1 + Semi] <> ';') or (Semi = AmpIdx + 1) then
    raise RaiseXmlErrorAt(Text, 'unterminated or empty entity reference', AmpIdx);
  NextIdx := Semi + 1;
  Len := Semi - (AmpIdx + 1);

  if Text[2 + AmpIdx] = '#' then
  begin
    if Len < 2 then
      raise RaiseXmlErrorAt(Text, 'empty character reference', AmpIdx);
    V := 0;
    if (Text[3 + AmpIdx] = 'x') or (Text[3 + AmpIdx] = 'X') then
    begin
      if Len < 3 then
        raise RaiseXmlErrorAt(Text, 'empty hex character reference', AmpIdx);
      for I := AmpIdx + 3 to Semi - 1 do
      begin
        invariant (V >= 0) and (V <= $10FFFF);
        C := Text[1 + I];
        if (C >= '0') and (C <= '9') then D := Ord(C) - Ord('0')
        else if (C >= 'a') and (C <= 'f') then D := Ord(C) - Ord('a') + 10
        else if (C >= 'A') and (C <= 'F') then D := Ord(C) - Ord('A') + 10
        else raise RaiseXmlErrorAt(Text, 'invalid hex digit in character reference', I);
        V := (V shl 4) or D;
        if V > $10FFFF then
          raise RaiseXmlErrorAt(Text, 'character reference out of Unicode range', AmpIdx);
      end;
    end
    else
    begin
      for I := AmpIdx + 2 to Semi - 1 do
      begin
        invariant (V >= 0) and (V <= $10FFFF);
        C := Text[1 + I];
        if (C < '0') or (C > '9') then
          raise RaiseXmlErrorAt(Text, 'invalid decimal digit in character reference', I);
        V := V * 10 + (Ord(C) - Ord('0'));
        if V > $10FFFF then
          raise RaiseXmlErrorAt(Text, 'character reference out of Unicode range', AmpIdx);
      end;
    end;
    if not IsValidXmlChar(Integer(V)) then
      raise RaiseXmlErrorAt(Text, 'character reference names a disallowed XML character', AmpIdx);
    CodePoint := Integer(V);
    Exit(True);
  end;

  if (Len = 2) and (Text[2 + AmpIdx] = 'l') and (Text[3 + AmpIdx] = 't') then
  begin
    CodePoint := Ord('<');
    Exit(True);
  end;
  if (Len = 2) and (Text[2 + AmpIdx] = 'g') and (Text[3 + AmpIdx] = 't') then
  begin
    CodePoint := Ord('>');
    Exit(True);
  end;
  if (Len = 3) and (Text[2 + AmpIdx] = 'a') and (Text[3 + AmpIdx] = 'm') and
     (Text[4 + AmpIdx] = 'p') then
  begin
    CodePoint := Ord('&');
    Exit(True);
  end;
  if (Len = 4) and (Text[2 + AmpIdx] = 'q') and (Text[3 + AmpIdx] = 'u') and
     (Text[4 + AmpIdx] = 'o') and (Text[5 + AmpIdx] = 't') then
  begin
    CodePoint := Ord('"');
    Exit(True);
  end;
  if (Len = 4) and (Text[2 + AmpIdx] = 'a') and (Text[3 + AmpIdx] = 'p') and
     (Text[4 + AmpIdx] = 'o') and (Text[5 + AmpIdx] = 's') then
  begin
    CodePoint := Ord('''');
    Exit(True);
  end;

  raise RaiseXmlErrorAt(Text, 'unknown XML entity &' +
    Copy(Text, AmpIdx + 2, Len) + ';', AmpIdx);
end;

function XmlDecodeSlice(const Text: string; Start, Stop: Integer;
                        ForAttribute: Boolean): string;
var
  Buf: TXmlCharBuf;
  Len, I, Run, CP, NextIdx: Integer;
  V: TBytes16;
  M: QWord;
  C: Char;
begin
  if Stop <= Start then
    Exit('');
  SetLength(Buf, Stop - Start);
  Len := 0;
  I := Start;
  Run := Start;
  while I < Stop do
  begin
    if I <= Stop - 16 then
    begin
      V := VectorLoad(TBytes16, Text, 1 + I);
      if ForAttribute then
        M := VectorMask((V = Ord('&')) or (V = 13) or (V = 9) or (V = 10))
      else
        M := VectorMask((V = Ord('&')) or (V = 13));
      if M = 0 then
      begin
        Inc(I, 16);
        Continue;
      end;
      Inc(I, CountTrailingZeros(M));
    end;
    C := Text[1 + I];
    if C = '&' then
    begin
      if I > Run then
        AddChars(Buf, Len, Text[1 + Run..I]);
      ParseEntityRef(Text, I, Stop, CP, NextIdx);
      AppendUtf8Scalar(Buf, Len, CP);
      I := NextIdx;
      Run := I;
      Continue;
    end;
    if C = #13 then
    begin
      if I > Run then
        AddChars(Buf, Len, Text[1 + Run..I]);
      if (I + 1 < Stop) and (Text[2 + I] = #10) then
        Inc(I);
      if ForAttribute then
        AddChar(Buf, Len, ' ')
      else
        AddChar(Buf, Len, #10);
      Inc(I);
      Run := I;
      Continue;
    end;
    if ForAttribute and ((C = #9) or (C = #10)) then
    begin
      if I > Run then
        AddChars(Buf, Len, Text[1 + Run..I]);
      AddChar(Buf, Len, ' ');
      Inc(I);
      Run := I;
      Continue;
    end;
    Inc(I);
  end;
  if Stop > Run then
    AddChars(Buf, Len, Text[1 + Run..Stop]);
  if Len = 0 then
    Exit('');
  Result := SpanToString(Buf[0..Len - 1]);
end;

function XmlUnescape(const S: string; ForAttribute: Boolean): string;
begin
  Result := XmlDecodeSlice(S, 0, Length(S), ForAttribute);
end;

{ ---- Number & Boolean Conversions ---- }

function ParseXmlInt64(const Text, S: string; At: Integer): Int64;
var
  T: string;
  V: Int64;
begin
  T := Trim(S);
  V := 0;
  if (T = '') or not TryStrToInt64(T, V) then
  begin
    Result := 0;
    raise RaiseXmlErrorAt(Text, 'expected a 64-bit integer, found ''' + S + '''', At);
  end;
  Result := V;
end;

function ParseXmlUInt64(const Text, S: string; At: Integer): QWord;
var
  T: string;
  I: Integer;
  V, Next: QWord;
  D: Byte;
begin
  T := Trim(S);
  if (T = '') or (T[1] = '-') then
    raise RaiseXmlErrorAt(Text, 'expected an unsigned 64-bit integer, found ''' + S + '''', At);
  I := 1;
  if T[1] = '+' then
    Inc(I);
  if I > Length(T) then
    raise RaiseXmlErrorAt(Text, 'expected an unsigned 64-bit integer, found ''' + S + '''', At);
  V := 0;
  for I := I to Length(T) do
  begin
    if (T[I] < '0') or (T[I] > '9') then
      raise RaiseXmlErrorAt(Text, 'expected an unsigned 64-bit integer, found ''' + S + '''', At);
    D := Ord(T[I]) - Ord('0');
    if (V > QWord(1844674407370955161)) or
       ((V = QWord(1844674407370955161)) and (D > 5)) then
      raise RaiseXmlErrorAt(Text, 'unsigned integer overflow in ''' + S + '''', At);
    Next := V * 10 + D;
    V := Next;
  end;
  Result := V;
end;

function ParseXmlDouble(const Text, S: string; At: Integer): Double;
var
  T: string;
  V: Double;
begin
  T := Trim(S);
  V := 0.0;
  if (T = '') or not TryStrToFloat(T, V) then
  begin
    Result := 0.0;
    raise RaiseXmlErrorAt(Text, 'expected a floating-point number, found ''' + S + '''', At);
  end;
  Result := V;
end;

function ParseXmlBoolean(const Text, S: string; At: Integer): Boolean;
var
  T: string;
begin
  T := LowerCase(Trim(S));
  if (T = 'true') or (T = '1') then
    Exit(True);
  if (T = 'false') or (T = '0') then
    Exit(False);
  raise RaiseXmlErrorAt(Text, 'expected a boolean (true/false/1/0), found ''' + S + '''', At);
end;

{ ---- TXmlReader ---- }

const
  TokenNames: array[TXmlToken] of string = (
    'nothing', 'XML declaration', 'DOCTYPE', 'processing instruction',
    'comment', 'start tag', 'end tag', 'text', 'CDATA', 'end of XML'
  );

constructor TXmlReader.Create(const Text: string; Options: TXmlReaderOptions);
begin
  CreateRange(Text, 0, Length(Text), Options);
end;

constructor TXmlReader.CreateRange(const Text: string; Start, Len: Integer;
                                   Options: TXmlReaderOptions);
begin
  inherited Create;
  FText := Text;
  FP := PChar(FText);
  if Start < 0 then Start := 0;
  if Start > Length(Text) then Start := Length(Text);
  if Len < 0 then Len := 0;
  if Len > Length(Text) - Start then
    Len := Length(Text) - Start;
  FBase := Start;
  FPos := Start;
  FLen := Start + Len;
  FOptions := Options;
  FToken := xtNone;
  FMaxDepth := 512;
  FPendingNsPop := -1;
  { Skip optional UTF-8 BOM ($EF $BB $BF) at start }
  if (FPos <= FLen - 3) and
     (Ord(FText[1 + FPos]) = $EF) and
     (Ord(FText[2 + FPos]) = $BB) and
     (Ord(FText[3 + FPos]) = $BF) then
    Inc(FPos, 3);
end;

procedure TXmlReader.Fail(const Reason: string; At: Integer);
  ensures False;   { (it always raises) }
  modifies nothing;
begin
  raise RaiseXmlErrorAt(FText, Reason, At);
end;

procedure TXmlReader.Error(const Reason: string; At: Integer);
begin
  Fail(Reason, At);
end;

procedure TXmlReader.Expected(const What: string);
begin
  Fail('expected ' + What + ', found ' + TokenNames[FToken], FStart);
end;

procedure TXmlReader.CheckUtf8Range(Start, Stop: Integer);
var
  I, CP, N: Integer;
begin
  if xroNoUtf8Check in FOptions then
    Exit;
  I := Start;
  while I < Stop do
  begin
    if (I <= Stop - 16) and
       (VectorMask(VectorLoad(TBytes16, FText, 1 + I) >= 128) = 0) then
    begin
      Inc(I, 16);
      Continue;
    end;
    if not DecodeUtf8Scalar(FText, I, Stop, CP, N) or not IsValidXmlChar(CP) then
      Fail('invalid UTF-8 or disallowed XML character', I);
    Inc(I, N);
  end;
end;

procedure TXmlReader.ValidateEntityAt(var PosIdx: Integer; StopIdx: Integer);
  requires (PosIdx >= 0) and (PosIdx < StopIdx) and (StopIdx <= Length(FText));
  requires Length(FText) < MaxInt;
  modifies nothing;
var
  CP, NextIdx: Integer;
begin
  ParseEntityRef(FText, PosIdx, StopIdx, CP, NextIdx);
  PosIdx := NextIdx;
end;

function TXmlReader.ScanName(out Start, Len, Colon: Integer): Boolean;
  requires (FPos >= 0) and (FLen <= Length(FText));
  ensures Result implies ((Start = old(FPos)) and (Len >= 1) and (FPos = Start + Len));
  ensures Result implies ((FPos > Start) and (FPos <= FLen) and (Colon < Len));
  modifies FPos;
var
  I, CP, Step: Integer;
  B: Byte;
begin
  Result := False;
  Start := FPos;
  Len := 0;
  Colon := -1;
  if FPos >= FLen then
    Exit;
  B := Ord(FText[1 + FPos]);
  if B < $80 then
  begin
    if (NameFlags[B] and 1) = 0 then
      Exit;
    if B = Ord(':') then
      Fail('XML name cannot begin with '':''', FPos);
    I := FPos + 1;
  end
  else
  begin
    if not DecodeUtf8Scalar(FText, FPos, FLen, CP, Step) or
       not IsXmlNameStartScalar(CP) then
      Exit;
    I := FPos + Step;
  end;

  while I < FLen do
  begin
    invariant (I > Start) and (I <= FLen) and (Colon < I - Start);
    decreases FLen - I;
    B := Ord(FText[1 + I]);
    if B < $80 then
    begin
      if (NameFlags[B] and 2) = 0 then
        Break;
      if B = Ord(':') then
      begin
        if Colon >= 0 then
          Fail('XML qualified name cannot contain multiple '':''', I);
        Colon := I - Start;
      end;
      Inc(I);
    end
    else
    begin
      if not DecodeUtf8Scalar(FText, I, FLen, CP, Step) or
         not IsXmlNameCharScalar(CP) then
        Break;
      Inc(I, Step);
    end;
  end;
  Len := I - Start;
  if (Colon >= 0) and (Colon = Len - 1) then
    Fail('XML qualified name cannot end with '':''', I - 1);
  FPos := I;
  Result := True;
end;

procedure TXmlReader.PushElement(NameStart, NameLen, NameColon, NsMark: Integer);
begin
  if FDepth >= FMaxDepth then
    Fail('maximum XML nesting depth (' + IntToStr(FMaxDepth) + ') exceeded', NameStart);
  if FDepth >= Length(FStack) then
    SetLength(FStack, Length(FStack) * 2 + 16);
  FStack[FDepth].NameStart := NameStart;
  FStack[FDepth].NameLen := NameLen;
  FStack[FDepth].NameColon := NameColon;
  FStack[FDepth].NsMark := NsMark;
  Inc(FDepth);
end;

procedure TXmlReader.PopElement;
begin
  if FDepth > 0 then
  begin
    Dec(FDepth);
    FPendingNsPop := FStack[FDepth].NsMark;
    if (FDepth = 0) and not (xroFragment in FOptions) then
      FRootClosed := True;
  end;
end;

procedure TXmlReader.ParseAttributes(AllowXmlDecl: Boolean);
var
  AStart, ALen, AColon, VStart, VStop, I, J, CP, Step: Integer;
  Quote: Char;
  QByte: Byte;
  Esc: Boolean;
  V: TBytes16;
  M: QWord;
  C: Char;
begin
  FAttrCount := 0;
  while FPos < FLen do
  begin
    { Require whitespace before an attribute (unless at tag close) }
    if IsXmlSpace(FText[1 + FPos]) then
    begin
      repeat
        Inc(FPos);
      until (FPos >= FLen) or not IsXmlSpace(FText[1 + FPos]);
    end
    else
      Break;

    if FPos >= FLen then
      Break;
    C := FText[1 + FPos];
    if (C = '>') or (C = '/') or (AllowXmlDecl and (C = '?')) then
      Break;

    if not ScanName(AStart, ALen, AColon) then
      Fail('expected attribute name', FPos);

    while (FPos < FLen) and IsXmlSpace(FText[1 + FPos]) do
      Inc(FPos);
    if (FPos >= FLen) or (FText[1 + FPos] <> '=') then
      Fail('expected ''='' after attribute name', FPos);
    Inc(FPos);
    while (FPos < FLen) and IsXmlSpace(FText[1 + FPos]) do
      Inc(FPos);
    if FPos >= FLen then
      Fail('expected quoted attribute value', FPos);
    Quote := FText[1 + FPos];
    if (Quote <> '"') and (Quote <> '''') then
      Fail('attribute value must be enclosed in quotes', FPos);
    QByte := Ord(Quote);
    Inc(FPos);
    VStart := FPos;
    Esc := False;

    while FPos < FLen do
    begin
      if FPos <= FLen - 16 then
      begin
        V := VectorLoad(TBytes16, FText, 1 + FPos);
        if xroNoUtf8Check in FOptions then
          M := VectorMask((V = QByte) or (V = Ord('"')) or (V = Ord('&')) or (V = Ord('<')) or (V < 32))
        else
          M := VectorMask((V = QByte) or (V = Ord('"')) or (V = Ord('&')) or (V = Ord('<')) or (V < 32) or (V >= 128));
        if M = 0 then
        begin
          Inc(FPos, 16);
          Continue;
        end;
        Inc(FPos, CountTrailingZeros(M));
      end;
      C := FText[1 + FPos];
      if C = Quote then
        Break;
      if (C = '"') and (Quote = '''') then
      begin
        Esc := True;
        Inc(FPos);
        Continue;
      end;
      if C = '<' then
        Fail('''<'' is not allowed inside an XML attribute value', FPos);
      if C = '&' then
      begin
        if AllowXmlDecl then
          Fail('entity reference is not allowed in XML declaration', FPos);
        Esc := True;
        ValidateEntityAt(FPos, FLen);
        Continue;
      end;
      if Ord(C) < 32 then
      begin
        if (C = #9) or (C = #10) or (C = #13) then
        begin
          Esc := True;
          Inc(FPos);
          Continue;
        end;
        Fail('invalid control character in attribute value', FPos);
      end;
      if Ord(C) >= 128 then
      begin
        if not (xroNoUtf8Check in FOptions) then
        begin
          if not DecodeUtf8Scalar(FText, FPos, FLen, CP, Step) or not IsValidXmlChar(CP) then
            Fail('invalid UTF-8 character in attribute value', FPos);
          Inc(FPos, Step);
          Continue;
        end;
      end;
      Inc(FPos);
    end;

    if (FPos >= FLen) or (FText[1 + FPos] <> Quote) then
      Fail('unterminated attribute value', VStart - 1);
    VStop := FPos;
    Inc(FPos);

    { Duplicate attribute check }
    unsafe
    for J := 0 to FAttrCount - 1 do
      if (FAttrs[J].NameLen = ALen) and
         BytesEqual(FP + FAttrs[J].NameStart, FP + AStart, ALen) then
        Fail('duplicate attribute ''' + Copy(FText, AStart + 1, ALen) + '''', AStart);
    end;

    if FAttrCount >= Length(FAttrs) then
      SetLength(FAttrs, Length(FAttrs) * 2 + 8);
    FAttrs[FAttrCount].NameStart := AStart;
    FAttrs[FAttrCount].NameLen := ALen;
    FAttrs[FAttrCount].NameColon := AColon;
    FAttrs[FAttrCount].ValStart := VStart;
    FAttrs[FAttrCount].ValLen := VStop - VStart;
    FAttrs[FAttrCount].Escaped := Esc;
    Inc(FAttrCount);

    { Track xmlns and xmlns:prefix bindings on elements }
    if not AllowXmlDecl then
    begin
      if (AColon < 0) and (ALen = 5) and SliceEqualsStr(FText, AStart, 5, 'xmlns') then
      begin
        if FNsCount >= Length(FNs) then
          SetLength(FNs, Length(FNs) * 2 + 8);
        FNs[FNsCount].Depth := FDepth + 1;
        FNs[FNsCount].PrefixStart := 0;
        FNs[FNsCount].PrefixLen := 0;
        FNs[FNsCount].Uri := AttrValue(FAttrCount - 1);
        Inc(FNsCount);
      end
      else if (AColon = 5) and SliceEqualsStr(FText, AStart, 5, 'xmlns') then
      begin
        if FNsCount >= Length(FNs) then
          SetLength(FNs, Length(FNs) * 2 + 8);
        FNs[FNsCount].Depth := FDepth + 1;
        FNs[FNsCount].PrefixStart := AStart + 6;
        FNs[FNsCount].PrefixLen := ALen - 6;
        FNs[FNsCount].Uri := AttrValue(FAttrCount - 1);
        Inc(FNsCount);
      end;
    end;

    { If next character is neither whitespace nor a tag terminator, fail per XML 1.0 }
    if FPos < FLen then
    begin
      C := FText[1 + FPos];
      if not IsXmlSpace(C) and (C <> '>') and (C <> '/') and
         not (AllowXmlDecl and (C = '?')) then
        Fail('whitespace required between attributes', FPos);
    end;
  end;
  if AllowXmlDecl then
    for I := 0 to FAttrCount - 1 do
      ;
end;

procedure TXmlReader.ReadDeclarationOrPI(TagAt: Integer);
var
  TStart, TLen, TColon, DStart, I: Integer;
  IsXmlTarget: Boolean;
  V: TBytes16;
  M: QWord;
  Ver: string;
begin
  Inc(FPos, 2); { past '<?' }
  if not ScanName(TStart, TLen, TColon) then
    Fail('expected processing instruction target', FPos);
  if TColon >= 0 then
    Fail('processing instruction target cannot contain '':''', TStart + TColon);

  IsXmlTarget := (TLen = 3) and
    ((FText[1 + TStart] = 'x') or (FText[1 + TStart] = 'X')) and
    ((FText[2 + TStart] = 'm') or (FText[2 + TStart] = 'M')) and
    ((FText[3 + TStart] = 'l') or (FText[3 + TStart] = 'L'));

  if IsXmlTarget then
  begin
    if not SliceEqualsStr(FText, TStart, 3, 'xml') then
      Fail('''<?xml'' declaration target must be lowercase', TStart);
    if FSeenDecl or FSeenDoctype or FSeenRoot or (TagAt <> FBase) and
       not ((TagAt = FBase + 3) and (Ord(FText[1 + FBase]) = $EF)) then
      Fail('XML declaration is only allowed at the very start of the document', TagAt);
    ParseAttributes(True);
    while (FPos < FLen) and IsXmlSpace(FText[1 + FPos]) do
      Inc(FPos);
    if (FPos > FLen - 2) or (FText[1 + FPos] <> '?') or (FText[2 + FPos] <> '>') then
      Fail('expected ''?>'' at end of XML declaration', FPos);
    Inc(FPos, 2);
    Ver := Attr('version');
    if Ver = '' then
      Fail('XML declaration requires a ''version'' attribute', TagAt);
    if (Ver <> '1.0') and (Ver <> '1.1') then
      Fail('unsupported XML version ''' + Ver + '''', TagAt);
    FDeclVersion := Ver;
    FDeclEncoding := Attr('encoding');
    if (FDeclEncoding <> '') and not SameText(FDeclEncoding, 'UTF-8') and
       not SameText(FDeclEncoding, 'US-ASCII') then
      Fail('unsupported XML encoding ''' + FDeclEncoding + ''' (UTF-8 expected)', TagAt);
    FDeclStandalone := Attr('standalone');
    if (FDeclStandalone <> '') and (FDeclStandalone <> 'yes') and (FDeclStandalone <> 'no') then
      Fail('XML standalone attribute must be ''yes'' or ''no''', TagAt);
    for I := 0 to FAttrCount - 1 do
      if not AttrNameEquals(I, 'version') and
         not AttrNameEquals(I, 'encoding') and
         not AttrNameEquals(I, 'standalone') then
        Fail('unexpected attribute in XML declaration', FAttrs[I].NameStart);
    FSeenDecl := True;
    FNameStart := TStart;
    FNameLen := TLen;
    FNameColon := -1;
    FStart := TagAt;
    FStop := FPos;
    FEscaped := False;
    FIsEmpty := False;
    FToken := xtDeclaration;
    Exit;
  end;

  FAttrCount := 0;
  if (FPos < FLen) and not IsXmlSpace(FText[1 + FPos]) and
     not ((FPos <= FLen - 2) and (FText[1 + FPos] = '?') and (FText[2 + FPos] = '>')) then
    Fail('whitespace required after processing instruction target', FPos);
  while (FPos < FLen) and IsXmlSpace(FText[1 + FPos]) do
    Inc(FPos);
  DStart := FPos;
  while FPos < FLen do
  begin
    if FPos <= FLen - 16 then
    begin
      V := VectorLoad(TBytes16, FText, 1 + FPos);
      M := VectorMask((V = Ord('?')) or (V < 32));
      if M = 0 then
      begin
        Inc(FPos, 16);
        Continue;
      end;
      Inc(FPos, CountTrailingZeros(M));
    end;
    if (FText[1 + FPos] = '?') and (FPos + 1 < FLen) and (FText[2 + FPos] = '>') then
    begin
      CheckUtf8Range(DStart, FPos);
      FNameStart := TStart;
      FNameLen := TLen;
      FNameColon := -1;
      FStart := DStart;
      FStop := FPos;
      FEscaped := False;
      Inc(FPos, 2);
      FToken := xtPI;
      Exit;
    end;
    if (Ord(FText[1 + FPos]) < 32) and not IsXmlSpace(FText[1 + FPos]) then
      Fail('invalid control character in processing instruction', FPos);
    Inc(FPos);
  end;
  Fail('unterminated processing instruction', TagAt);
end;

procedure TXmlReader.ReadComment(TagAt: Integer);
  requires (FPos >= 0) and (FLen >= 4) and (FPos <= FLen - 4);
  requires FLen <= Length(FText);
  ensures (FPos >= 0) and (FPos <= FLen);
  modifies FPos, FAttrCount, FNameStart, FNameLen, FNameColon, FStart, FStop,
           FEscaped, FToken;
var
  CStart: Integer;
  V: TBytes16;
  M: QWord;
  HasCR: Boolean;
begin
  Inc(FPos, 4); { past '<!--' }
  CStart := FPos;
  HasCR := False;
  while FPos < FLen do
  begin
    if FPos <= FLen - 16 then
    begin
      V := VectorLoad(TBytes16, FText, 1 + FPos);
      M := VectorMask((V = Ord('-')) or (V < 32));
      if M = 0 then
      begin
        Inc(FPos, 16);
        Continue;
      end;
      Inc(FPos, CountTrailingZeros(M));
    end;
    if FText[1 + FPos] = '-' then
    begin
      if (FPos + 1 < FLen) and (FText[2 + FPos] = '-') then
      begin
        if (FPos < FLen - 2) and (FText[3 + FPos] = '>') then
        begin
          CheckUtf8Range(CStart, FPos);
          FAttrCount := 0;
          FNameStart := 0;
          FNameLen := 0;
          FNameColon := -1;
          FStart := CStart;
          FStop := FPos;
          FEscaped := HasCR;
          Inc(FPos, 3);
          FToken := xtComment;
          Exit;
        end;
        Fail('''--'' is not allowed inside an XML comment', FPos);
      end;
      Inc(FPos);
      Continue;
    end;
    if FText[1 + FPos] = #13 then
      HasCR := True
    else if (Ord(FText[1 + FPos]) < 32) and not IsXmlSpace(FText[1 + FPos]) then
      Fail('invalid control character in XML comment', FPos);
    Inc(FPos);
  end;
  Fail('unterminated XML comment', TagAt);
end;

procedure TXmlReader.ReadCData(TagAt: Integer);
var
  CStart: Integer;
  V: TBytes16;
  M: QWord;
  HasCR: Boolean;
begin
  if (FDepth = 0) and not (xroFragment in FOptions) then
    Fail('CDATA section is not allowed outside the root element', TagAt);
  Inc(FPos, 9); { past '<![CDATA[' }
  CStart := FPos;
  HasCR := False;
  while FPos < FLen do
  begin
    if FPos <= FLen - 16 then
    begin
      V := VectorLoad(TBytes16, FText, 1 + FPos);
      M := VectorMask((V = Ord(']')) or (V < 32));
      if M = 0 then
      begin
        Inc(FPos, 16);
        Continue;
      end;
      Inc(FPos, CountTrailingZeros(M));
    end;
    if (FText[1 + FPos] = ']') and (FPos < FLen - 2) and
       (FText[2 + FPos] = ']') and (FText[3 + FPos] = '>') then
    begin
      CheckUtf8Range(CStart, FPos);
      FAttrCount := 0;
      FNameStart := 0;
      FNameLen := 0;
      FNameColon := -1;
      FStart := CStart;
      FStop := FPos;
      FEscaped := HasCR;
      FIsWhitespace := False;
      Inc(FPos, 3);
      FToken := xtCData;
      Exit;
    end;
    if FText[1 + FPos] = #13 then
      HasCR := True
    else if (Ord(FText[1 + FPos]) < 32) and not IsXmlSpace(FText[1 + FPos]) then
      Fail('invalid control character in CDATA section', FPos);
    Inc(FPos);
  end;
  Fail('unterminated CDATA section', TagAt);
end;

procedure TXmlReader.ReadDoctype(TagAt: Integer);
  requires (FPos >= 0) and (FLen >= 9) and (FPos <= FLen - 9);
  requires FLen <= Length(FText);
var
  NStart, NLen, NColon, SubDepth: Integer;
  Quote, C: Char;
begin
  if FSeenDoctype or FSeenRoot or (FDepth > 0) then
    Fail('misplaced or duplicate <!DOCTYPE>', TagAt);
  Inc(FPos, 9); { past '<!DOCTYPE' }
  if (FPos >= FLen) or not IsXmlSpace(FText[1 + FPos]) then
    Fail('whitespace required after <!DOCTYPE', FPos);
  while (FPos < FLen) and IsXmlSpace(FText[1 + FPos]) do
  begin
    invariant (FPos >= 0) and (FPos <= FLen);
    decreases FLen - FPos;
    Inc(FPos);
  end;
  if not ScanName(NStart, NLen, NColon) then
    Fail('expected root name in <!DOCTYPE>', FPos);

  SubDepth := 0;
  Quote := #0;
  while FPos < FLen do
  begin
    invariant (FPos >= 0) and (FPos <= FLen);
    C := FText[1 + FPos];
    if Quote <> #0 then
    begin
      if C = Quote then
        Quote := #0;
      Inc(FPos);
      Continue;
    end;
    if (C = '"') or (C = '''') then
    begin
      Quote := C;
      Inc(FPos);
      Continue;
    end;
    if (C = '<') and (FPos <= FLen - 4) and SliceEqualsStr(FText, FPos, 4, '<!--') then
    begin
      ReadComment(FPos);
      Continue;
    end;
    if (C = '<') and (FPos <= FLen - 9) and SliceEqualsStr(FText, FPos, 8, '<!ENTITY') then
      Fail('DTD <!ENTITY> declarations are refused for security', FPos);
    if C = '[' then
    begin
      Inc(SubDepth);
      Inc(FPos);
      Continue;
    end;
    if C = ']' then
    begin
      if SubDepth = 0 then
        Fail('unexpected '']'' in <!DOCTYPE>', FPos);
      Dec(SubDepth);
      Inc(FPos);
      Continue;
    end;
    if (C = '>') and (SubDepth = 0) then
    begin
      Inc(FPos);
      FSeenDoctype := True;
      FAttrCount := 0;
      FNameStart := NStart;
      FNameLen := NLen;
      FNameColon := NColon;
      FStart := TagAt;
      FStop := FPos;
      FEscaped := False;
      FToken := xtDoctype;
      Exit;
    end;
    Inc(FPos);
  end;
  Fail('unterminated <!DOCTYPE>', TagAt);
end;

procedure TXmlReader.ReadStartOrEmptyTag(TagAt: Integer);
var
  NStart, NLen, NColon, NsMark: Integer;
begin
  if FRootClosed and not (xroFragment in FOptions) then
    Fail('only one root element is allowed in an XML document', TagAt);
  Inc(FPos); { past '<' }
  if not ScanName(NStart, NLen, NColon) then
    Fail('expected element name after ''<''', FPos);
  NsMark := FNsCount;
  ParseAttributes(False);
  while (FPos < FLen) and IsXmlSpace(FText[1 + FPos]) do
    Inc(FPos);
  if FPos >= FLen then
    Fail('unterminated start tag', TagAt);

  FSeenRoot := True;
  FIsEmpty := False;
  if FText[1 + FPos] = '/' then
  begin
    Inc(FPos);
    if (FPos >= FLen) or (FText[1 + FPos] <> '>') then
      Fail('expected ''>'' after ''/'' in empty-element tag', FPos);
    Inc(FPos);
    FIsEmpty := True;
    FPendingEmptyEnd := True;
  end
  else if FText[1 + FPos] = '>' then
    Inc(FPos)
  else
    Fail('expected ''>'' or ''/>'' at end of start tag', FPos);

  PushElement(NStart, NLen, NColon, NsMark);
  FNameStart := NStart;
  FNameLen := NLen;
  FNameColon := NColon;
  FStart := TagAt;
  FStop := FPos;
  FEscaped := False;
  FToken := xtStartElement;
end;

procedure TXmlReader.ReadEndTag(TagAt: Integer);
var
  NStart, NLen, NColon: Integer;
  OpenElem: TXmlOpenElem;
begin
  Inc(FPos, 2); { past '</' }
  if not ScanName(NStart, NLen, NColon) then
    Fail('expected element name in closing tag', FPos);
  while (FPos < FLen) and IsXmlSpace(FText[1 + FPos]) do
    Inc(FPos);
  if (FPos >= FLen) or (FText[1 + FPos] <> '>') then
    Fail('expected ''>'' in closing tag', FPos);
  Inc(FPos);

  if FDepth = 0 then
    Fail('unexpected closing tag ''</' + Copy(FText, NStart + 1, NLen) + '>''', TagAt);
  OpenElem := FStack[FDepth - 1];
  unsafe
  if (OpenElem.NameLen <> NLen) or
     not BytesEqual(FP + OpenElem.NameStart, FP + NStart, NLen) then
    Fail('closing tag ''' + Copy(FText, NStart + 1, NLen) +
         ''' does not match ''' +
         Copy(FText, OpenElem.NameStart + 1, OpenElem.NameLen) + '''', TagAt);
  end;

  PopElement;
  FAttrCount := 0;
  FNameStart := NStart;
  FNameLen := NLen;
  FNameColon := NColon;
  FStart := TagAt;
  FStop := FPos;
  FEscaped := False;
  FIsEmpty := False;
  FToken := xtEndElement;
end;

procedure TXmlReader.ReadTextRun;
var
  TStart, CP, Step: Integer;
  Esc, AllWs: Boolean;
  V: TBytes16;
  M, WsM: QWord;
  C: Char;
begin
  TStart := FPos;
  Esc := False;
  AllWs := True;

  while FPos < FLen do
  begin
    if FPos <= FLen - 16 then
    begin
      V := VectorLoad(TBytes16, FText, 1 + FPos);
      if xroNoUtf8Check in FOptions then
        M := VectorMask((V = Ord('<')) or (V = Ord('&')) or (V = Ord(']')) or (V < 32))
      else
        M := VectorMask((V = Ord('<')) or (V = Ord('&')) or (V = Ord(']')) or (V < 32) or (V >= 128));
      if M = 0 then
      begin
        if AllWs then
        begin
          WsM := VectorMask(V <> 32);
          if WsM <> 0 then
            AllWs := False;
        end;
        Inc(FPos, 16);
        Continue;
      end;
      Step := CountTrailingZeros(M);
      if AllWs and (Step > 0) then
      begin
        WsM := VectorMask(V <> 32) and ((QWord(1) shl Step) - 1);
        if WsM <> 0 then
          AllWs := False;
      end;
      Inc(FPos, Step);
    end;

    C := FText[1 + FPos];
    if C = '<' then
      Break;
    if C = '&' then
    begin
      if (FDepth = 0) and not (xroFragment in FOptions) then
        Fail('entity reference is not allowed outside the root element', FPos);
      Esc := True;
      AllWs := False;
      ValidateEntityAt(FPos, FLen);
      Continue;
    end;
    if C = ']' then
    begin
      if (FPos < FLen - 2) and (FText[2 + FPos] = ']') and (FText[3 + FPos] = '>') then
        Fail(''']]>'' is not allowed in XML character data', FPos);
      AllWs := False;
      Inc(FPos);
      Continue;
    end;
    if Ord(C) < 32 then
    begin
      if C = #13 then
      begin
        Esc := True;
        Inc(FPos);
        Continue;
      end;
      if (C = #9) or (C = #10) then
      begin
        Inc(FPos);
        Continue;
      end;
      Fail('invalid control character in XML text', FPos);
    end;
    if Ord(C) >= 128 then
    begin
      AllWs := False;
      if not (xroNoUtf8Check in FOptions) then
      begin
        if not DecodeUtf8Scalar(FText, FPos, FLen, CP, Step) or not IsValidXmlChar(CP) then
          Fail('invalid UTF-8 character in XML text', FPos);
        Inc(FPos, Step);
        Continue;
      end;
    end;
    if not IsXmlSpace(C) then
      AllWs := False;
    Inc(FPos);
  end;

  if (FDepth = 0) and not AllWs and not (xroFragment in FOptions) then
    Fail('character data is not allowed outside the root element', TStart);

  FAttrCount := 0;
  FNameStart := 0;
  FNameLen := 0;
  FNameColon := -1;
  FStart := TStart;
  FStop := FPos;
  FEscaped := Esc;
  FIsEmpty := False;
  FIsWhitespace := AllWs;
  FToken := xtText;
end;

function TXmlReader.Read: Boolean;
var
  TagAt: Integer;
begin
  if FPendingNsPop >= 0 then
  begin
    FNsCount := FPendingNsPop;
    FPendingNsPop := -1;
  end;
  if FPendingEmptyEnd then
  begin
    FPendingEmptyEnd := False;
    FAttrCount := 0;
    FNameStart := FStack[FDepth - 1].NameStart;
    FNameLen := FStack[FDepth - 1].NameLen;
    FNameColon := FStack[FDepth - 1].NameColon;
    FStart := FPos;
    FStop := FPos;
    FEscaped := False;
    FIsEmpty := True;
    PopElement;
    FToken := xtEndElement;
    Exit(True);
  end;

  while True do
  begin
    if FPos >= FLen then
    begin
      if FDepth > 0 then
        Fail('unclosed element ''<' +
          Copy(FText, FStack[FDepth - 1].NameStart + 1, FStack[FDepth - 1].NameLen) +
          '>'' at end of input', FLen);
      if not FSeenRoot and not (xroFragment in FOptions) then
        Fail('XML document has no root element', FLen);
      FAttrCount := 0;
      FNameLen := 0;
      FStart := FPos;
      FStop := FPos;
      FToken := xtEnd;
      Exit(False);
    end;

    if FText[1 + FPos] <> '<' then
    begin
      ReadTextRun;
      if FIsWhitespace and ((FDepth = 0) or (xroIgnoreWhitespace in FOptions)) then
        Continue;
      Exit(True);
    end;

    TagAt := FPos;
    if FPos + 1 >= FLen then
      Fail('unexpected ''<'' at end of input', TagAt);

    case FText[2 + FPos] of
      '/':
        begin
          ReadEndTag(TagAt);
          Exit(True);
        end;
      '?':
        begin
          ReadDeclarationOrPI(TagAt);
          Exit(True);
        end;
      '!':
        begin
          if (FPos <= FLen - 4) and SliceEqualsStr(FText, FPos, 4, '<!--') then
          begin
            ReadComment(TagAt);
            if xroIgnoreComments in FOptions then
              Continue;
            Exit(True);
          end
          else if (FPos <= FLen - 9) and SliceEqualsStr(FText, FPos, 9, '<![CDATA[') then
          begin
            ReadCData(TagAt);
            Exit(True);
          end
          else if (FPos <= FLen - 9) and SliceEqualsStr(FText, FPos, 9, '<!DOCTYPE') then
          begin
            ReadDoctype(TagAt);
            Exit(True);
          end
          else
            Fail('unrecognized ''<!'' markup declaration', TagAt);
        end;
    else
      begin
        ReadStartOrEmptyTag(TagAt);
        Exit(True);
      end;
    end;
  end;
end;

{ Fast vectorized subtree skip: jumps from '<' to '<' 16 bytes at a time }
procedure TXmlReader.SkipElementSubtree;
var
  SubDepth, TagAt, NStart, NLen, OpenStart, OpenLen: Integer;
  V: TBytes16;
  M: QWord;
  Quote, C, LastNonSpace: Char;
begin
  if FPendingEmptyEnd then
  begin
    Read;
    Exit;
  end;
  OpenStart := FStack[FDepth - 1].NameStart;
  OpenLen := FStack[FDepth - 1].NameLen;
  SubDepth := 1;

  while FPos < FLen do
  begin
    { Scan 16 bytes at a time directly to the next '<' }
    while FPos <= FLen - 16 do
    begin
      V := VectorLoad(TBytes16, FText, 1 + FPos);
      M := VectorMask(V = Ord('<'));
      if M <> 0 then
      begin
        Inc(FPos, CountTrailingZeros(M));
        Break;
      end;
      Inc(FPos, 16);
    end;
    while (FPos < FLen) and (FText[1 + FPos] <> '<') do
      Inc(FPos);
    if FPos >= FLen then
      Break;

    TagAt := FPos;
    if FPos + 1 >= FLen then
      Fail('unterminated tag while skipping element', TagAt);

    C := FText[2 + FPos];
    if C = '/' then
    begin
      Inc(FPos, 2);
      NStart := FPos;
      while (FPos < FLen) and not IsXmlSpace(FText[1 + FPos]) and (FText[1 + FPos] <> '>') do
        Inc(FPos);
      NLen := FPos - NStart;
      while (FPos < FLen) and IsXmlSpace(FText[1 + FPos]) do
        Inc(FPos);
      if (FPos >= FLen) or (FText[1 + FPos] <> '>') or (NLen = 0) then
        Fail('malformed closing tag while skipping element', TagAt);
      Inc(FPos);
      Dec(SubDepth);
      if SubDepth = 0 then
      begin
        unsafe
        if (NLen <> OpenLen) or not BytesEqual(FP + OpenStart, FP + NStart, OpenLen) then
          Fail('closing tag ''' + Copy(FText, NStart + 1, NLen) +
               ''' does not match ''' + Copy(FText, OpenStart + 1, OpenLen) + '''', TagAt);
        end;
        PopElement;
        FAttrCount := 0;
        FNameStart := NStart;
        FNameLen := NLen;
        FNameColon := -1;
        FStart := TagAt;
        FStop := FPos;
        FIsEmpty := False;
        FToken := xtEndElement;
        Exit;
      end;
    end
    else if C = '!' then
    begin
      if (FPos <= FLen - 4) and SliceEqualsStr(FText, FPos, 4, '<!--') then
        ReadComment(TagAt)
      else if (FPos <= FLen - 9) and SliceEqualsStr(FText, FPos, 9, '<![CDATA[') then
        ReadCData(TagAt)
      else
        Fail('unexpected ''<!'' construct inside element', TagAt);
    end
    else if C = '?' then
      ReadDeclarationOrPI(TagAt)
    else
    begin
      Inc(FPos);
      Quote := #0;
      LastNonSpace := #0;
      while FPos < FLen do
      begin
        C := FText[1 + FPos];
        if Quote <> #0 then
        begin
          if C = Quote then
            Quote := #0
          else if C = '<' then
            Fail('''<'' is not allowed inside an XML attribute value', FPos);
        end
        else
        begin
          if (C = '"') or (C = '''') then
            Quote := C
          else if C = '>' then
          begin
            Inc(FPos);
            if LastNonSpace <> '/' then
              Inc(SubDepth);
            Break;
          end
          else if C = '<' then
            Fail('unexpected ''<'' inside start tag', FPos)
          else if not IsXmlSpace(C) then
            LastNonSpace := C;
        end;
        Inc(FPos);
      end;
      if Quote <> #0 then
        Fail('unterminated attribute quote while skipping element', TagAt);
    end;
  end;
  Fail('unclosed element ''<' + Copy(FText, OpenStart + 1, OpenLen) +
       '>'' at end of input', FLen);
end;

procedure TXmlReader.Skip;
begin
  if FToken = xtStartElement then
    SkipElementSubtree;
end;

function TXmlReader.ReadElementText: string;
var
  ElemAt: Integer;
  Piece: string;
begin
  if FToken <> xtStartElement then
    Expected('a start tag');
  ElemAt := FStart;
  Result := '';
  if FPendingEmptyEnd then
  begin
    Read;
    Exit('');
  end;
  while Read do
  begin
    case FToken of
      xtEndElement:
        Exit;
      xtText, xtCData:
        begin
          Piece := AsString;
          if Result = '' then
            Result := Piece
          else
            Result := Result + Piece;
        end;
      xtComment, xtPI:
        ;
      xtStartElement:
        Fail('expected text content, found child element ''<' + Name + '>''', FStart);
    else
      Fail('unexpected token inside element text', ElemAt);
    end;
  end;
end;

function TXmlReader.Name: string;
begin
  if FNameLen <= 0 then
    Exit('');
  Result := Copy(FText, FNameStart + 1, FNameLen);
end;

function TXmlReader.Prefix: string;
begin
  if (FNameLen <= 0) or (FNameColon <= 0) then
    Exit('');
  Result := Copy(FText, FNameStart + 1, FNameColon);
end;

function TXmlReader.LocalName: string;
begin
  if FNameLen <= 0 then
    Exit('');
  if FNameColon < 0 then
    Exit(Copy(FText, FNameStart + 1, FNameLen));
  Result := Copy(FText, FNameStart + FNameColon + 2, FNameLen - FNameColon - 1);
end;

function TXmlReader.LookupNamespace(PrefixStart, PrefixLen: Integer): string;
var
  I: Integer;
begin
  if (PrefixLen = 3) and SliceEqualsStr(FText, PrefixStart, 3, 'xml') then
    Exit(XML_NS_URI);
  if (PrefixLen = 5) and SliceEqualsStr(FText, PrefixStart, 5, 'xmlns') then
    Exit(XMLNS_URI);
  unsafe
  for I := FNsCount - 1 downto 0 do
    if FNs[I].PrefixLen = PrefixLen then
    begin
      if (PrefixLen = 0) or BytesEqual(FP + FNs[I].PrefixStart, FP + PrefixStart, PrefixLen) then
        Exit(FNs[I].Uri);
    end;
  end;
  Result := '';
end;

function TXmlReader.NamespaceUri: string;
begin
  if not (FToken in [xtStartElement, xtEndElement]) or (FNameLen <= 0) then
    Exit('');
  if FNameColon < 0 then
    Result := LookupNamespace(0, 0)
  else
    Result := LookupNamespace(FNameStart, FNameColon);
end;

function TXmlReader.NameEquals(const S: string): Boolean;
begin
  Result := SliceEqualsStr(FText, FNameStart, FNameLen, S);
end;

function TXmlReader.LocalNameEquals(const S: string): Boolean;
begin
  if FNameColon < 0 then
    Result := SliceEqualsStr(FText, FNameStart, FNameLen, S)
  else
    Result := SliceEqualsStr(FText, FNameStart + FNameColon + 1,
                             FNameLen - FNameColon - 1, S);
end;

function TXmlReader.RawText: string;
begin
  Result := Copy(FText, FStart + 1, FStop - FStart);
end;

function TXmlReader.AsString: string;
begin
  if not (FToken in [xtText, xtCData, xtComment, xtPI]) then
    Expected('text');
  if not FEscaped then
    Exit(Copy(FText, FStart + 1, FStop - FStart));
  if FToken = xtText then
    Result := XmlDecodeSlice(FText, FStart, FStop, False)
  else
    Result := StringReplace(StringReplace(Copy(FText, FStart + 1, FStop - FStart),
              #13#10, #10, [rfReplaceAll]), #13, #10, [rfReplaceAll]);
end;

function TXmlReader.AsInt64: Int64;
begin
  if FToken = xtStartElement then
    Result := ParseXmlInt64(FText, ReadElementText, FStart)
  else
    Result := ParseXmlInt64(FText, AsString, FStart);
end;

function TXmlReader.AsUInt64: QWord;
begin
  if FToken = xtStartElement then
    Result := ParseXmlUInt64(FText, ReadElementText, FStart)
  else
    Result := ParseXmlUInt64(FText, AsString, FStart);
end;

function TXmlReader.AsDouble: Double;
begin
  if FToken = xtStartElement then
    Result := ParseXmlDouble(FText, ReadElementText, FStart)
  else
    Result := ParseXmlDouble(FText, AsString, FStart);
end;

function TXmlReader.AsBoolean: Boolean;
begin
  if FToken = xtStartElement then
    Result := ParseXmlBoolean(FText, ReadElementText, FStart)
  else
    Result := ParseXmlBoolean(FText, AsString, FStart);
end;

function TXmlReader.IsEmptyElement: Boolean;
begin
  Result := FIsEmpty;
end;

function TXmlReader.IsWhitespace: Boolean;
begin
  Result := (FToken = xtText) and FIsWhitespace;
end;

function TXmlReader.AttrName(I: Integer): string;
begin
  if (I < 0) or (I >= FAttrCount) then
    Exit('');
  Result := Copy(FText, FAttrs[I].NameStart + 1, FAttrs[I].NameLen);
end;

function TXmlReader.AttrPrefix(I: Integer): string;
begin
  if (I < 0) or (I >= FAttrCount) or (FAttrs[I].NameColon <= 0) then
    Exit('');
  Result := Copy(FText, FAttrs[I].NameStart + 1, FAttrs[I].NameColon);
end;

function TXmlReader.AttrLocalName(I: Integer): string;
var
  C: Integer;
begin
  if (I < 0) or (I >= FAttrCount) then
    Exit('');
  C := FAttrs[I].NameColon;
  if C < 0 then
    Exit(Copy(FText, FAttrs[I].NameStart + 1, FAttrs[I].NameLen));
  Result := Copy(FText, FAttrs[I].NameStart + C + 2, FAttrs[I].NameLen - C - 1);
end;

function TXmlReader.AttrNamespaceUri(I: Integer): string;
var
  C: Integer;
begin
  if (I < 0) or (I >= FAttrCount) then
    Exit('');
  C := FAttrs[I].NameColon;
  if C < 0 then
  begin
    { Per XML Namespaces 1.0 section 6.2, unprefixed attributes have no namespace
      (except xmlns itself) }
    if SliceEqualsStr(FText, FAttrs[I].NameStart, FAttrs[I].NameLen, 'xmlns') then
      Exit(XMLNS_URI);
    Exit('');
  end;
  Result := LookupNamespace(FAttrs[I].NameStart, C);
end;

function TXmlReader.AttrValue(I: Integer): string;
begin
  if (I < 0) or (I >= FAttrCount) then
    Exit('');
  if not FAttrs[I].Escaped then
    Exit(Copy(FText, FAttrs[I].ValStart + 1, FAttrs[I].ValLen));
  Result := XmlDecodeSlice(FText, FAttrs[I].ValStart,
                           FAttrs[I].ValStart + FAttrs[I].ValLen, True);
end;

function TXmlReader.AttrNameEquals(I: Integer; const S: string): Boolean;
begin
  if (I < 0) or (I >= FAttrCount) then
    Exit(False);
  Result := SliceEqualsStr(FText, FAttrs[I].NameStart, FAttrs[I].NameLen, S);
end;

function TXmlReader.AttrValueEquals(I: Integer; const S: string): Boolean;
begin
  if (I < 0) or (I >= FAttrCount) then
    Exit(False);
  if not FAttrs[I].Escaped then
    Exit(SliceEqualsStr(FText, FAttrs[I].ValStart, FAttrs[I].ValLen, S));
  Result := AttrValue(I) = S;
end;

function TXmlReader.AttrAsInt64(I: Integer): Int64;
begin
  Result := ParseXmlInt64(FText, AttrValue(I), FAttrs[I].ValStart);
end;

function TXmlReader.AttrAsUInt64(I: Integer): QWord;
begin
  Result := ParseXmlUInt64(FText, AttrValue(I), FAttrs[I].ValStart);
end;

function TXmlReader.AttrAsDouble(I: Integer): Double;
begin
  Result := ParseXmlDouble(FText, AttrValue(I), FAttrs[I].ValStart);
end;

function TXmlReader.AttrAsBoolean(I: Integer): Boolean;
begin
  Result := ParseXmlBoolean(FText, AttrValue(I), FAttrs[I].ValStart);
end;

function TXmlReader.ParseTextInt64(const S: string): Int64;
begin
  Result := ParseXmlInt64(FText, S, FStart);
end;

function TXmlReader.ParseTextUInt64(const S: string): QWord;
begin
  Result := ParseXmlUInt64(FText, S, FStart);
end;

function TXmlReader.ParseTextDouble(const S: string): Double;
begin
  Result := ParseXmlDouble(FText, S, FStart);
end;

function TXmlReader.ParseTextBoolean(const S: string): Boolean;
begin
  Result := ParseXmlBoolean(FText, S, FStart);
end;

function TXmlReader.FindAttr(const AttrNameStr: string): Integer;
var
  I, N: Integer;
  Q: PChar;
begin
  N := Length(AttrNameStr);
  Q := PChar(AttrNameStr);
  unsafe
    for I := 0 to FAttrCount - 1 do
      if (FAttrs[I].NameLen = N) and
         ((N = 0) or BytesEqual(FP + FAttrs[I].NameStart, Q, N)) then
        Exit(I)
  end;
  Result := -1;
end;

function TXmlReader.HasAttr(const AttrNameStr: string): Boolean;
begin
  Result := FindAttr(AttrNameStr) >= 0;
end;

function TXmlReader.Attr(const AttrNameStr: string): string;
var
  I: Integer;
begin
  I := FindAttr(AttrNameStr);
  if I < 0 then
    Result := ''
  else
    Result := AttrValue(I);
end;

function TXmlReader.AttrDef(const AttrNameStr, Default: string): string;
var
  I: Integer;
begin
  I := FindAttr(AttrNameStr);
  if I < 0 then
    Result := Default
  else
    Result := AttrValue(I);
end;

function TXmlReader.TryAttr(const AttrNameStr: string; out Value: string): Boolean;
var
  I: Integer;
begin
  I := FindAttr(AttrNameStr);
  Result := I >= 0;
  if Result then
    Value := AttrValue(I)
  else
    Value := '';
end;

function TXmlReader.AttrInt64(const AttrNameStr: string; Default: Int64): Int64;
var
  I: Integer;
begin
  I := FindAttr(AttrNameStr);
  if I < 0 then
    Result := Default
  else
    Result := ParseXmlInt64(FText, AttrValue(I), FAttrs[I].ValStart);
end;

function TXmlReader.AttrDouble(const AttrNameStr: string; Default: Double): Double;
var
  I: Integer;
begin
  I := FindAttr(AttrNameStr);
  if I < 0 then
    Result := Default
  else
    Result := ParseXmlDouble(FText, AttrValue(I), FAttrs[I].ValStart);
end;

function TXmlReader.AttrBoolean(const AttrNameStr: string; Default: Boolean): Boolean;
var
  I: Integer;
begin
  I := FindAttr(AttrNameStr);
  if I < 0 then
    Result := Default
  else
    Result := ParseXmlBoolean(FText, AttrValue(I), FAttrs[I].ValStart);
end;

{ ---- TXmlKey ---- }

class operator TXmlKey.:=(const S: string): TXmlKey;
begin
  Result.Name := S;
  Result.Index := -1;
end;

class operator TXmlKey.:=(I: Integer): TXmlKey;
begin
  Result.Name := '';
  Result.Index := I;
end;

{ ---- TXmlDocument & TXmlNode ---- }

const
  DOM_BLOCK_SIZE = 256;

constructor TXmlDocument.Create;
begin
  inherited Create;
  FVersion := '1.0';
  FEncoding := 'UTF-8';
end;

destructor TXmlDocument.Destroy;
begin
  inherited Destroy;
end;

function TXmlDocument.NewNode(K: TXmlKind): PXmlRec;
var
  B, Idx: Integer;
begin
  B := FUsed div DOM_BLOCK_SIZE;
  Idx := FUsed mod DOM_BLOCK_SIZE;
  if B >= Length(FBlocks) then
  begin
    SetLength(FBlocks, B + 1);
    SetLength(FBlocks[B], DOM_BLOCK_SIZE);
  end;
  Inc(FUsed);
  Result := @FBlocks[B][Idx];
  Result^.Kind := K;
  Result^.Parent := nil;
  Result^.NameInSource := False;
  Result^.NameColon := -1;
  Result^.ValInSource := False;
  Result^.ValEscaped := False;
  Result^.AttrCount := 0;
  Result^.Count := 0;
  Result^.Indexed := 0;
end;

function TXmlDocument.Handle(N: PXmlRec; AttrIdx: Integer): TXmlNode;
begin
  Result.FNode := N;
  Result.FDoc := Self;
  Result.FAttrIndex := AttrIdx;
end;

function TXmlDocument.RecName(N: PXmlRec): string;
begin
  if N = nil then
    Exit('');
  if N^.NameInSource then
    Result := Copy(FSource, N^.NameStart + 1, N^.NameLen)
  else
    Result := N^.NameStr;
end;

function TXmlDocument.RecAttrName(const A: TXmlDomAttr): string;
begin
  if A.NameInSource then
    Result := Copy(FSource, A.NameStart + 1, A.NameLen)
  else
    Result := A.NameStr;
end;

function TXmlDocument.RecAttrValue(const A: TXmlDomAttr): string;
begin
  if not A.ValInSource then
    Exit(A.ValStr);
  if not A.ValEscaped then
    Exit(Copy(FSource, A.ValStart + 1, A.ValLen));
  Result := XmlDecodeSlice(FSource, A.ValStart, A.ValStart + A.ValLen, True);
end;

function TXmlDocument.RecValue(N: PXmlRec): string;
begin
  if N = nil then
    Exit('');
  if not N^.ValInSource then
    Exit(N^.ValStr);
  if not N^.ValEscaped then
    Exit(Copy(FSource, N^.ValStart + 1, N^.ValLen));
  if N^.Kind = xkText then
    Result := XmlDecodeSlice(FSource, N^.ValStart, N^.ValStart + N^.ValLen, False)
  else
    Result := StringReplace(StringReplace(
      Copy(FSource, N^.ValStart + 1, N^.ValLen),
      #13#10, #10, [rfReplaceAll]), #13, #10, [rfReplaceAll]);
end;

procedure TXmlDocument.Load(const Text: string; Options: TXmlReaderOptions);
var
  R: TXmlReader;
  Frames: array of PXmlRec;
  Bases: array of Integer;
  Kids: array of PXmlRec;
  Depth, Top, I, B: Integer;
  N, CurParent: PXmlRec;

  procedure Attach(X: PXmlRec);
  begin
    if Depth = 0 then
    begin
      X^.Parent := nil;
      if FNodeCount >= Length(FNodes) then
        SetLength(FNodes, Length(FNodes) * 2 + 4);
      FNodes[FNodeCount] := X;
      Inc(FNodeCount);
      if X^.Kind = xkElement then
        FRoot := X;
      Exit;
    end;
    X^.Parent := Frames[Depth - 1];
    if Top >= Length(Kids) then
      SetLength(Kids, Length(Kids) * 2 + 64);
    Kids[Top] := X;
    Inc(Top);
  end;

begin
  FBlocks := nil;
  FUsed := 0;
  FRoot := nil;
  FNodes := nil;
  FNodeCount := 0;
  FHasDeclaration := False;
  FVersion := '1.0';
  FEncoding := 'UTF-8';
  FStandalone := '';
  FSource := Text;

  R := TXmlReader.Create(FSource, Options);
  Depth := 0;
  Top := 0;
  try
    while R.Read do
    begin
      case R.Token of
        xtDeclaration:
          begin
            FHasDeclaration := True;
            FVersion := R.Version;
            if R.Encoding <> '' then
              FEncoding := R.Encoding;
            FStandalone := R.Standalone;
          end;
        xtStartElement:
          begin
            N := NewNode(xkElement);
            N^.NameInSource := True;
            N^.NameStart := R.FNameStart;
            N^.NameLen := R.FNameLen;
            N^.NameColon := R.FNameColon;
            N^.AttrCount := R.FAttrCount;
            if R.FAttrCount > 0 then
            begin
              SetLength(N^.Attrs, R.FAttrCount);
              for I := 0 to R.FAttrCount - 1 do
              begin
                N^.Attrs[I].NameInSource := True;
                N^.Attrs[I].NameStart := R.FAttrs[I].NameStart;
                N^.Attrs[I].NameLen := R.FAttrs[I].NameLen;
                N^.Attrs[I].NameColon := R.FAttrs[I].NameColon;
                N^.Attrs[I].ValInSource := True;
                N^.Attrs[I].ValStart := R.FAttrs[I].ValStart;
                N^.Attrs[I].ValLen := R.FAttrs[I].ValLen;
                N^.Attrs[I].ValEscaped := R.FAttrs[I].Escaped;
              end;
            end;
            Attach(N);
            if Depth >= Length(Frames) then
            begin
              SetLength(Frames, Length(Frames) * 2 + 16);
              SetLength(Bases, Length(Frames));
            end;
            Frames[Depth] := N;
            Bases[Depth] := Top;
            Inc(Depth);
          end;
        xtEndElement:
          begin
            Dec(Depth);
            CurParent := Frames[Depth];
            B := Bases[Depth];
            CurParent^.Count := Top - B;
            if CurParent^.Count > 0 then
            begin
              SetLength(CurParent^.Children, CurParent^.Count);
              for I := 0 to CurParent^.Count - 1 do
                CurParent^.Children[I] := Kids[B + I];
            end;
            Top := B;
          end;
        xtText:
          begin
            N := NewNode(xkText);
            N^.ValInSource := True;
            N^.ValStart := R.FStart;
            N^.ValLen := R.FStop - R.FStart;
            N^.ValEscaped := R.FEscaped;
            Attach(N);
          end;
        xtCData:
          begin
            N := NewNode(xkCData);
            N^.ValInSource := True;
            N^.ValStart := R.FStart;
            N^.ValLen := R.FStop - R.FStart;
            N^.ValEscaped := R.FEscaped;
            Attach(N);
          end;
        xtComment:
          begin
            N := NewNode(xkComment);
            N^.ValInSource := True;
            N^.ValStart := R.FStart;
            N^.ValLen := R.FStop - R.FStart;
            N^.ValEscaped := R.FEscaped;
            Attach(N);
          end;
        xtPI:
          begin
            N := NewNode(xkPI);
            N^.NameInSource := True;
            N^.NameStart := R.FNameStart;
            N^.NameLen := R.FNameLen;
            N^.ValInSource := True;
            N^.ValStart := R.FStart;
            N^.ValLen := R.FStop - R.FStart;
            Attach(N);
          end;
      end;
    end;
  finally
    R.Free;
  end;
end;

function TXmlDocument.Root: TXmlNode;
begin
  Result := Handle(FRoot);
end;

function TXmlDocument.SetRootElement(const RootName: string): TXmlNode;
var
  N: PXmlRec;
  I: Integer;
begin
  N := NewNode(xkElement);
  N^.NameStr := RootName;
  N^.NameColon := Pos(':', RootName) - 1;
  if FRoot <> nil then
  begin
    for I := 0 to FNodeCount - 1 do
      if FNodes[I] = FRoot then
        FNodes[I] := N;
  end
  else
  begin
    if FNodeCount >= Length(FNodes) then
      SetLength(FNodes, Length(FNodes) * 2 + 4);
    FNodes[FNodeCount] := N;
    Inc(FNodeCount);
  end;
  FRoot := N;
  Result := Handle(N);
end;

function TXmlDocument.AddComment(const S: string): TXmlNode;
var
  N: PXmlRec;
begin
  N := NewNode(xkComment);
  N^.ValStr := S;
  if FNodeCount >= Length(FNodes) then
    SetLength(FNodes, Length(FNodes) * 2 + 4);
  FNodes[FNodeCount] := N;
  Inc(FNodeCount);
  Result := Handle(N);
end;

function TXmlDocument.AddPI(const Target, Data: string): TXmlNode;
var
  N: PXmlRec;
begin
  N := NewNode(xkPI);
  N^.NameStr := Target;
  N^.ValStr := Data;
  if FNodeCount >= Length(FNodes) then
    SetLength(FNodes, Length(FNodes) * 2 + 4);
  FNodes[FNodeCount] := N;
  Inc(FNodeCount);
  Result := Handle(N);
end;

function TXmlDocument.TopCount: Integer;
begin
  Result := FNodeCount;
end;

function TXmlDocument.TopAt(I: Integer): TXmlNode;
begin
  if (I < 0) or (I >= FNodeCount) then
    Result := Handle(nil)
  else
    Result := Handle(FNodes[I]);
end;

{ ---- Child Lookup Table on TXmlRec (matching json.pas Tier B3) ---- }

function RecNameEquals(Doc: TXmlDocument; N: PXmlRec; Q: PChar; QLen: Integer): Boolean; inline;
begin
  unsafe
  if N^.NameInSource then
    Result := (N^.NameLen = QLen) and
              ((QLen = 0) or BytesEqual(PChar(Doc.FSource) + N^.NameStart, Q, QLen))
  else
    Result := (Length(N^.NameStr) = QLen) and
              ((QLen = 0) or BytesEqual(PChar(N^.NameStr), Q, QLen));
  end;
end;

function RecNameHash(Doc: TXmlDocument; N: PXmlRec): Cardinal; inline;
begin
  unsafe
  if N^.NameInSource then
    Result := HashSlice(PChar(Doc.FSource) + N^.NameStart, N^.NameLen)
  else
    Result := HashSlice(PChar(N^.NameStr), Length(N^.NameStr));
  end;
end;

procedure BuildChildSlots(Doc: TXmlDocument; N: PXmlRec);
var
  Cap, Mask, I, Slot: Integer;
  C: PXmlRec;
begin
  Cap := 32;
  while Cap < N^.Count * 2 do
    Cap := Cap * 2;
  SetLength(N^.Slots, Cap);
  for I := 0 to Cap - 1 do
    N^.Slots[I] := 0;
  Mask := Cap - 1;
  for I := 0 to N^.Count - 1 do
  begin
    C := N^.Children[I];
    if C^.Kind <> xkElement then
      Continue;
    Slot := Integer(RecNameHash(Doc, C)) and Mask;
    while N^.Slots[Slot] <> 0 do
    begin
      if RecNameEquals(Doc, N^.Children[N^.Slots[Slot] - 1],
                       nil, -1) then ;
      { Keep only the first child element of each name in the fast lookup table }
      if N^.NameInSource or True then
      begin
        unsafe
        if C^.NameInSource then
        begin
          if RecNameEquals(Doc, N^.Children[N^.Slots[Slot] - 1],
                           PChar(Doc.FSource) + C^.NameStart, C^.NameLen) then
            Break;
        end
        else if RecNameEquals(Doc, N^.Children[N^.Slots[Slot] - 1],
                              PChar(C^.NameStr), Length(C^.NameStr)) then
          Break;
        end;
      end;
      Slot := (Slot + 1) and Mask;
    end;
    if N^.Slots[Slot] = 0 then
      N^.Slots[Slot] := I + 1;
  end;
  N^.Indexed := N^.Count;
end;

function FindChildElement(Doc: TXmlDocument; N: PXmlRec; const ChildName: string): PXmlRec;
var
  I, QLen, Mask, Slot, Idx: Integer;
  Q: PChar;
  C: PXmlRec;
begin
  Result := nil;
  if (N = nil) or (N^.Kind <> xkElement) or (N^.Count = 0) then
    Exit;
  QLen := Length(ChildName);
  Q := PChar(ChildName);
  if N^.Count < 16 then
  begin
    for I := 0 to N^.Count - 1 do
    begin
      C := N^.Children[I];
      if (C^.Kind = xkElement) and RecNameEquals(Doc, C, Q, QLen) then
        Exit(C);
    end;
    Exit;
  end;
  if (Length(N^.Slots) = 0) or (N^.Indexed <> N^.Count) then
    BuildChildSlots(Doc, N);
  Mask := Length(N^.Slots) - 1;
  Slot := Integer(HashSlice(Q, QLen)) and Mask;
  while True do
  begin
    Idx := N^.Slots[Slot];
    if Idx = 0 then
      Exit(nil);
    C := N^.Children[Idx - 1];
    if RecNameEquals(Doc, C, Q, QLen) then
      Exit(C);
    Slot := (Slot + 1) and Mask;
  end;
end;

function FindDomAttr(Doc: TXmlDocument; N: PXmlRec; const AttrNameStr: string): Integer;
var
  I, QLen: Integer;
  Q: PChar;
begin
  Result := -1;
  if (N = nil) or (N^.Kind <> xkElement) or (N^.AttrCount = 0) then
    Exit;
  QLen := Length(AttrNameStr);
  Q := PChar(AttrNameStr);
  unsafe
    for I := 0 to N^.AttrCount - 1 do
      if N^.Attrs[I].NameInSource then
      begin
        if (N^.Attrs[I].NameLen = QLen) and
           ((QLen = 0) or BytesEqual(PChar(Doc.FSource) + N^.Attrs[I].NameStart, Q, QLen)) then
          Exit(I);
      end
      else
      begin
        if (Length(N^.Attrs[I].NameStr) = QLen) and
           ((QLen = 0) or BytesEqual(PChar(N^.Attrs[I].NameStr), Q, QLen)) then
          Exit(I);
      end
  end;
end;

{ ---- TXmlNode methods ---- }

function MissingNode: TXmlNode; inline;
begin
  Result.FNode := nil;
  Result.FDoc := nil;
  Result.FAttrIndex := -1;
end;

procedure TXmlNode.NeedElement(const Op: string);
begin
  if (FNode = nil) or (FAttrIndex >= 0) or (FNode^.Kind <> xkElement) then
    raise EXmlError.Create(Op + ': XML node is not an element');
end;

function TXmlNode.Exists: Boolean;
begin
  Result := FNode <> nil;
end;

function TXmlNode.IsAttribute: Boolean;
begin
  Result := (FNode <> nil) and (FAttrIndex >= 0);
end;

function TXmlNode.Kind: TXmlKind;
begin
  if FNode = nil then
    raise EXmlError.Create('the XML node is not there');
  if FAttrIndex >= 0 then
    Result := xkText
  else
    Result := FNode^.Kind;
end;

function TXmlNode.IsElement: Boolean;
begin
  Result := (FNode <> nil) and (FAttrIndex < 0) and (FNode^.Kind = xkElement);
end;

function TXmlNode.IsText: Boolean;
begin
  Result := (FNode <> nil) and ((FAttrIndex >= 0) or (FNode^.Kind = xkText));
end;

function TXmlNode.IsCData: Boolean;
begin
  Result := (FNode <> nil) and (FAttrIndex < 0) and (FNode^.Kind = xkCData);
end;

function TXmlNode.IsComment: Boolean;
begin
  Result := (FNode <> nil) and (FAttrIndex < 0) and (FNode^.Kind = xkComment);
end;

function TXmlNode.IsPI: Boolean;
begin
  Result := (FNode <> nil) and (FAttrIndex < 0) and (FNode^.Kind = xkPI);
end;

function TXmlNode.Name: string;
begin
  if FNode = nil then
    Exit('');
  if FAttrIndex >= 0 then
    Exit(FDoc.RecAttrName(FNode^.Attrs[FAttrIndex]));
  Result := FDoc.RecName(FNode);
end;

function TXmlNode.Prefix: string;
var
  S: string;
  P: Integer;
begin
  S := Name;
  P := Pos(':', S);
  if P <= 1 then
    Result := ''
  else
    Result := Copy(S, 1, P - 1);
end;

function TXmlNode.LocalName: string;
var
  S: string;
  P: Integer;
begin
  S := Name;
  P := Pos(':', S);
  if P = 0 then
    Result := S
  else
    Result := Copy(S, P + 1, MaxInt);
end;

function TXmlNode.NamespaceUri: string;
var
  Pfx, AttrKey: string;
  Cur: PXmlRec;
  Idx: Integer;
begin
  if FNode = nil then
    Exit('');
  Pfx := Prefix;
  if Pfx = 'xml' then
    Exit(XML_NS_URI);
  if Pfx = 'xmlns' then
    Exit(XMLNS_URI);
  if (FAttrIndex >= 0) and (Pfx = '') then
  begin
    if Name = 'xmlns' then
      Exit(XMLNS_URI);
    Exit('');
  end;
  if (FAttrIndex < 0) and (FNode^.Kind <> xkElement) then
    Exit('');
  if Pfx = '' then
    AttrKey := 'xmlns'
  else
    AttrKey := 'xmlns:' + Pfx;
  Cur := FNode;
  while Cur <> nil do
  begin
    Idx := FindDomAttr(FDoc, Cur, AttrKey);
    if Idx >= 0 then
      Exit(FDoc.RecAttrValue(Cur^.Attrs[Idx]));
    Cur := Cur^.Parent;
  end;
  Result := '';
end;

procedure TXmlNode.SetName(const NewName: string);
begin
  NeedElement('SetName');
  FNode^.NameInSource := False;
  FNode^.NameStr := NewName;
  FNode^.NameColon := Pos(':', NewName) - 1;
  if FNode^.Parent <> nil then
    FNode^.Parent^.Indexed := 0;
end;

procedure CollectElementText(Doc: TXmlDocument; N: PXmlRec;
                             var Buf: TXmlCharBuf; var Len: Integer);
var
  I: Integer;
  C: PXmlRec;
begin
  for I := 0 to N^.Count - 1 do
  begin
    C := N^.Children[I];
    case C^.Kind of
      xkText, xkCData:
        AddStr(Buf, Len, Doc.RecValue(C));
      xkElement:
        CollectElementText(Doc, C, Buf, Len);
    end;
  end;
end;

function TXmlNode.Text: string;
var
  Buf: TXmlCharBuf;
  Len: Integer;
  C: PXmlRec;
begin
  if FNode = nil then
    Exit('');
  if FAttrIndex >= 0 then
    Exit(FDoc.RecAttrValue(FNode^.Attrs[FAttrIndex]));
  if FNode^.Kind <> xkElement then
    Exit(FDoc.RecValue(FNode));
  if FNode^.Count = 0 then
    Exit('');
  if (FNode^.Count = 1) and (FNode^.Children[0]^.Kind in [xkText, xkCData]) then
  begin
    C := FNode^.Children[0];
    Exit(FDoc.RecValue(C));
  end;
  SetLength(Buf, 64);
  Len := 0;
  CollectElementText(FDoc, FNode, Buf, Len);
  if Len = 0 then
    Result := ''
  else
    Result := SpanToString(Buf[0..Len - 1]);
end;

function TXmlNode.AsString: string;
begin
  if FNode = nil then
    raise EXmlError.Create('the XML node is not there');
  Result := Text;
end;

function TXmlNode.AsInt64: Int64;
begin
  Result := ParseXmlInt64('', AsString, 0);
end;

function TXmlNode.AsUInt64: QWord;
begin
  Result := ParseXmlUInt64('', AsString, 0);
end;

function TXmlNode.AsDouble: Double;
begin
  Result := ParseXmlDouble('', AsString, 0);
end;

function TXmlNode.AsBoolean: Boolean;
begin
  Result := ParseXmlBoolean('', AsString, 0);
end;

function TXmlNode.AsStringDef(const Default: string): string;
begin
  if FNode = nil then
    Result := Default
  else
    Result := Text;
end;

function TXmlNode.AsInt64Def(Default: Int64): Int64;
var
  V: Int64;
begin
  if (FNode = nil) or not TryStrToInt64(Trim(Text), V) then
    Result := Default
  else
    Result := V;
end;

function TXmlNode.AsDoubleDef(Default: Double): Double;
begin
  if (FNode = nil) or not TryStrToFloat(Trim(Text), Result) then
    Result := Default;
end;

function TXmlNode.AsBooleanDef(Default: Boolean): Boolean;
var
  T: string;
begin
  if FNode = nil then
    Exit(Default);
  T := LowerCase(Trim(Text));
  if (T = 'true') or (T = '1') then
    Result := True
  else if (T = 'false') or (T = '0') then
    Result := False
  else
    Result := Default;
end;

function TXmlNode.AttrCount: Integer;
begin
  if not IsElement then
    Result := 0
  else
    Result := FNode^.AttrCount;
end;

function TXmlNode.AttrName(I: Integer): string;
begin
  if not IsElement or (I < 0) or (I >= FNode^.AttrCount) then
    Result := ''
  else
    Result := FDoc.RecAttrName(FNode^.Attrs[I]);
end;

function TXmlNode.AttrValue(I: Integer): string;
begin
  if not IsElement or (I < 0) or (I >= FNode^.AttrCount) then
    Result := ''
  else
    Result := FDoc.RecAttrValue(FNode^.Attrs[I]);
end;

function TXmlNode.HasAttr(const AttrNameStr: string): Boolean;
begin
  Result := IsElement and (FindDomAttr(FDoc, FNode, AttrNameStr) >= 0);
end;

function TXmlNode.Attr(const AttrNameStr: string): string;
var
  I: Integer;
begin
  if not IsElement then
    Exit('');
  I := FindDomAttr(FDoc, FNode, AttrNameStr);
  if I < 0 then
    Result := ''
  else
    Result := FDoc.RecAttrValue(FNode^.Attrs[I]);
end;

function TXmlNode.AttrDef(const AttrNameStr, Default: string): string;
var
  I: Integer;
begin
  if not IsElement then
    Exit(Default);
  I := FindDomAttr(FDoc, FNode, AttrNameStr);
  if I < 0 then
    Result := Default
  else
    Result := FDoc.RecAttrValue(FNode^.Attrs[I]);
end;

function TXmlNode.TryAttr(const AttrNameStr: string; out Value: string): Boolean;
var
  I: Integer;
begin
  if not IsElement then
  begin
    Value := '';
    Exit(False);
  end;
  I := FindDomAttr(FDoc, FNode, AttrNameStr);
  Result := I >= 0;
  if Result then
    Value := FDoc.RecAttrValue(FNode^.Attrs[I])
  else
    Value := '';
end;

procedure TXmlNode.SetAttr(const AttrNameStr, Value: string);
var
  I: Integer;
begin
  NeedElement('SetAttr');
  I := FindDomAttr(FDoc, FNode, AttrNameStr);
  if I < 0 then
  begin
    I := FNode^.AttrCount;
    if I >= Length(FNode^.Attrs) then
      SetLength(FNode^.Attrs, Length(FNode^.Attrs) * 2 + 4);
    FNode^.Attrs[I].NameInSource := False;
    FNode^.Attrs[I].NameStr := AttrNameStr;
    FNode^.Attrs[I].NameColon := Pos(':', AttrNameStr) - 1;
    Inc(FNode^.AttrCount);
  end;
  FNode^.Attrs[I].ValInSource := False;
  FNode^.Attrs[I].ValEscaped := False;
  FNode^.Attrs[I].ValStr := Value;
end;

procedure TXmlNode.SetAttr(const AttrNameStr: string; Value: Int64);
begin
  SetAttr(AttrNameStr, IntToStr(Value));
end;

procedure TXmlNode.SetAttr(const AttrNameStr: string; Value: Double);
begin
  SetAttr(AttrNameStr, JsonFloat(Value));
end;

procedure TXmlNode.SetAttr(const AttrNameStr: string; Value: Boolean);
begin
  if Value then
    SetAttr(AttrNameStr, 'true')
  else
    SetAttr(AttrNameStr, 'false');
end;

function TXmlNode.RemoveAttr(const AttrNameStr: string): Boolean;
var
  I, J: Integer;
begin
  NeedElement('RemoveAttr');
  I := FindDomAttr(FDoc, FNode, AttrNameStr);
  Result := I >= 0;
  if not Result then
    Exit;
  for J := I to FNode^.AttrCount - 2 do
    FNode^.Attrs[J] := FNode^.Attrs[J + 1];
  Dec(FNode^.AttrCount);
end;

function TXmlNode.Parent: TXmlNode;
begin
  if FNode = nil then
    Exit(MissingNode);
  if FAttrIndex >= 0 then
    Exit(FDoc.Handle(FNode));
  Result := FDoc.Handle(FNode^.Parent);
end;

function TXmlNode.Count: Integer;
begin
  if not IsElement then
    Result := 0
  else
    Result := FNode^.Count;
end;

function TXmlNode.At(I: Integer): TXmlNode;
begin
  if not IsElement or (I < 0) or (I >= FNode^.Count) then
    Result := MissingNode
  else
    Result := FDoc.Handle(FNode^.Children[I]);
end;

function TXmlNode.ElementCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  if not IsElement then
    Exit;
  for I := 0 to FNode^.Count - 1 do
    if FNode^.Children[I]^.Kind = xkElement then
      Inc(Result);
end;

function TXmlNode.ChildAt(I: Integer): TXmlNode;
var
  J, Seen: Integer;
begin
  if not IsElement or (I < 0) then
    Exit(MissingNode);
  Seen := 0;
  for J := 0 to FNode^.Count - 1 do
    if FNode^.Children[J]^.Kind = xkElement then
    begin
      if Seen = I then
        Exit(FDoc.Handle(FNode^.Children[J]));
      Inc(Seen);
    end;
  Result := MissingNode;
end;

function TXmlNode.Child(const ChildName: string): TXmlNode;
var
  C: PXmlRec;
begin
  if not IsElement then
    Exit(MissingNode);
  C := FindChildElement(FDoc, FNode, ChildName);
  Result := FDoc.Handle(C);
end;

function TXmlNode.HasChild(const ChildName: string): Boolean;
begin
  Result := Child(ChildName).Exists;
end;

function TXmlNode.GetItem(const K: TXmlKey): TXmlNode;
var
  AIdx: Integer;
begin
  if not IsElement then
    Exit(MissingNode);
  if K.Index >= 0 then
    Exit(ChildAt(K.Index));
  if (K.Name <> '') and (K.Name[1] = '@') then
  begin
    AIdx := FindDomAttr(FDoc, FNode, Copy(K.Name, 2, MaxInt));
    if AIdx < 0 then
      Exit(MissingNode);
    Exit(FDoc.Handle(FNode, AIdx));
  end;
  Result := Child(K.Name);
end;

type
  TXmlKeyArray = array of TXmlKey;

{ Parses path queries such as '/catalog/book[1]/@id' or 'catalog/book/0/title' }
function ParseQuerySteps(const Query: string): TXmlKeyArray;
var
  P, N, SegStart, BrOpen, BrClose, Idx, Count: Integer;
  Seg, NamePart, IdxPart: string;

  procedure PushKey(const K: TXmlKey);
  begin
    if Count >= Length(Result) then
      SetLength(Result, Length(Result) * 2 + 8);
    Result[Count] := K;
    Inc(Count);
  end;

var
  K: TXmlKey;
begin
  Result := nil;
  Count := 0;
  N := Length(Query);
  P := 1;
  while P <= N do
  begin
    while (P <= N) and (Query[P] = '/') do
      Inc(P);
    if P > N then
      Break;
    SegStart := P;
    while (P <= N) and (Query[P] <> '/') do
      Inc(P);
    Seg := Copy(Query, SegStart, P - SegStart);
    if Seg = '' then
      Continue;
    if TryStrToInt(Seg, Idx) and (Idx >= 0) then
    begin
      K := Idx;
      PushKey(K);
      Continue;
    end;
    BrOpen := Pos('[', Seg);
    if (BrOpen > 1) and (Seg[Length(Seg)] = ']') then
    begin
      BrClose := Length(Seg);
      NamePart := Copy(Seg, 1, BrOpen - 1);
      IdxPart := Copy(Seg, BrOpen + 1, BrClose - BrOpen - 1);
      if TryStrToInt(IdxPart, Idx) and (Idx >= 0) then
      begin
        K := NamePart + '[' + IntToStr(Idx) + ']';
        PushKey(K);
        Continue;
      end;
    end;
    K := Seg;
    PushKey(K);
  end;
  SetLength(Result, Count);
end;

function SplitNameBracket(const S: string; out ElemName: string; out Nth: Integer): Boolean;
var
  B: Integer;
begin
  Result := False;
  ElemName := S;
  Nth := 0;
  B := Pos('[', S);
  if (B > 1) and (S[Length(S)] = ']') then
  begin
    if TryStrToInt(Copy(S, B + 1, Length(S) - B - 1), Nth) and (Nth >= 0) then
    begin
      ElemName := Copy(S, 1, B - 1);
      Result := True;
    end;
  end;
end;

function NthNamedChild(Doc: TXmlDocument; N: PXmlRec;
                       const ElemName: string; Nth: Integer): PXmlRec;
var
  I, Seen, QLen: Integer;
  Q: PChar;
  C: PXmlRec;
begin
  Result := nil;
  if (N = nil) or (N^.Kind <> xkElement) then
    Exit;
  if Nth = 0 then
    Exit(FindChildElement(Doc, N, ElemName));
  QLen := Length(ElemName);
  Seen := 0;
  Q := PChar(ElemName);
  for I := 0 to N^.Count - 1 do
  begin
    C := N^.Children[I];
    if (C^.Kind = xkElement) and RecNameEquals(Doc, C, Q, QLen) then
    begin
      if Seen = Nth then
        Exit(C);
      Inc(Seen);
    end;
  end;
end;

function TXmlNode.Path(const Query: string): TXmlNode;
var
  Steps: array of TXmlKey;
  Cur: TXmlNode;
  I, Nth: Integer;
  EName: string;
begin
  if Query = '' then
    Exit(Self);
  Steps := ParseQuerySteps(Query);
  Cur := Self;
  for I := 0 to High(Steps) do
  begin
    if not Cur.Exists then
      Exit(MissingNode);
    if (I = 0) and (Query[1] = '/') and (Steps[0].Index < 0) and
       (Cur.FNode = Cur.FDoc.FRoot) and (Cur.Name = Steps[0].Name) then
      Continue;
    if (Steps[I].Index < 0) and SplitNameBracket(Steps[I].Name, EName, Nth) then
      Cur := Cur.FDoc.Handle(NthNamedChild(Cur.FDoc, Cur.FNode, EName, Nth))
    else
      Cur := Cur[Steps[I]];
  end;
  Result := Cur;
end;

procedure AppendDomChild(Parent, Child: PXmlRec);
begin
  Child^.Parent := Parent;
  if Parent^.Count >= Length(Parent^.Children) then
    SetLength(Parent^.Children, Length(Parent^.Children) * 2 + 4);
  Parent^.Children[Parent^.Count] := Child;
  Inc(Parent^.Count);
  Parent^.Indexed := 0;
end;

function TXmlNode.AddElement(const ChildName: string): TXmlNode;
var
  C: PXmlRec;
begin
  NeedElement('AddElement');
  C := FDoc.NewNode(xkElement);
  C^.NameStr := ChildName;
  C^.NameColon := Pos(':', ChildName) - 1;
  AppendDomChild(FNode, C);
  Result := FDoc.Handle(C);
end;

function TXmlNode.AddElement(const ChildName, TextValue: string): TXmlNode;
begin
  Result := AddElement(ChildName);
  if TextValue <> '' then
    Result.AddText(TextValue);
end;

function TXmlNode.AddText(const S: string): TXmlNode;
var
  C: PXmlRec;
begin
  NeedElement('AddText');
  C := FDoc.NewNode(xkText);
  C^.ValStr := S;
  AppendDomChild(FNode, C);
  Result := FDoc.Handle(C);
end;

function TXmlNode.AddCData(const S: string): TXmlNode;
var
  C: PXmlRec;
begin
  NeedElement('AddCData');
  C := FDoc.NewNode(xkCData);
  C^.ValStr := S;
  AppendDomChild(FNode, C);
  Result := FDoc.Handle(C);
end;

function TXmlNode.AddComment(const S: string): TXmlNode;
var
  C: PXmlRec;
begin
  NeedElement('AddComment');
  C := FDoc.NewNode(xkComment);
  C^.ValStr := S;
  AppendDomChild(FNode, C);
  Result := FDoc.Handle(C);
end;

function TXmlNode.AddPI(const Target, Data: string): TXmlNode;
var
  C: PXmlRec;
begin
  NeedElement('AddPI');
  C := FDoc.NewNode(xkPI);
  C^.NameStr := Target;
  C^.ValStr := Data;
  AppendDomChild(FNode, C);
  Result := FDoc.Handle(C);
end;

procedure TXmlNode.SetText(const S: string);
begin
  if FNode = nil then
    raise EXmlError.Create('SetText: the XML node is not there');
  if FAttrIndex >= 0 then
  begin
    SetAttr(Name, S);
    Exit;
  end;
  if FNode^.Kind = xkElement then
  begin
    ClearChildren;
    if S <> '' then
      AddText(S);
  end
  else
  begin
    FNode^.ValInSource := False;
    FNode^.ValEscaped := False;
    FNode^.ValStr := S;
  end;
end;

procedure TXmlNode.RemoveChild(I: Integer);
var
  J: Integer;
begin
  NeedElement('RemoveChild');
  if (I < 0) or (I >= FNode^.Count) then
    raise EXmlError.Create('no child ' + IntToStr(I));
  FNode^.Children[I]^.Parent := nil;
  for J := I to FNode^.Count - 2 do
    FNode^.Children[J] := FNode^.Children[J + 1];
  Dec(FNode^.Count);
  FNode^.Indexed := 0;
end;

procedure TXmlNode.ClearChildren;
begin
  NeedElement('ClearChildren');
  FNode^.Count := 0;
  FNode^.Indexed := 0;
  FNode^.Slots := nil;
end;

{ ---- TXmlWriter ---- }

constructor TXmlWriter.Create(Pretty: Boolean);
begin
  inherited Create;
  FPretty := Pretty;
  SetLength(FBuf, 256);
end;

procedure TXmlWriter.Indent(Level: Integer);
  requires (FLen >= 0) and (FLen <= Length(FBuf));
  ensures (FLen >= 0) and (FLen <= Length(FBuf));
  modifies FBuf, FLen;
var
  I: Integer;
begin
  AddChar(FBuf, FLen, #10);
  for I := 1 to Level do
  begin
    invariant (FLen >= 0) and (FLen <= Length(FBuf));
    AddChar(FBuf, FLen, ' ');
    AddChar(FBuf, FLen, ' ');
  end;
end;

procedure TXmlWriter.CloseOpenTag;
  requires (FLen >= 0) and (FLen <= Length(FBuf));
  ensures (FLen >= 0) and (FLen <= Length(FBuf));
begin
  if (FDepth > 0) and FStack[FDepth - 1].TagOpen then
  begin
    AddChar(FBuf, FLen, '>');
    FStack[FDepth - 1].TagOpen := False;
  end;
end;

procedure TXmlWriter.Declaration(const Version, Encoding, Standalone: string);
  requires (FLen >= 0) and (FLen <= Length(FBuf));
  ensures (FLen >= 0) and (FLen <= Length(FBuf));
begin
  if (FLen > 0) or (FDepth > 0) then
    raise EXmlError.Create('XML declaration must come at the start of TXmlWriter');
  AddStr(FBuf, FLen, '<?xml version="');
  AddStr(FBuf, FLen, Version);
  AddChar(FBuf, FLen, '"');
  if Encoding <> '' then
  begin
    AddStr(FBuf, FLen, ' encoding="');
    AddStr(FBuf, FLen, Encoding);
    AddChar(FBuf, FLen, '"');
  end;
  if Standalone <> '' then
  begin
    AddStr(FBuf, FLen, ' standalone="');
    AddStr(FBuf, FLen, Standalone);
    AddChar(FBuf, FLen, '"');
  end;
  AddStr(FBuf, FLen, '?>');
  Inc(FTopItems);
end;

procedure TXmlWriter.StartElement(const ElemName: string);
begin
  if FDepth > 0 then
  begin
    CloseOpenTag;
    if FPretty and not FStack[FDepth - 1].HasTextChild then
      Indent(FDepth);
    FStack[FDepth - 1].HasElementChild := True;
  end
  else if FPretty and (FTopItems > 0) then
    AddChar(FBuf, FLen, #10);

  if FDepth >= Length(FStack) then
    SetLength(FStack, Length(FStack) * 2 + 16);
  FStack[FDepth].Name := ElemName;
  FStack[FDepth].TagOpen := True;
  FStack[FDepth].HasElementChild := False;
  FStack[FDepth].HasTextChild := False;
  Inc(FDepth);
  if FDepth = 1 then
    Inc(FTopItems);

  AddChar(FBuf, FLen, '<');
  AddStr(FBuf, FLen, ElemName);
end;

procedure TXmlWriter.EndElement;
var
  F: TXmlWriterFrame;
begin
  if FDepth <= 0 then
    raise EXmlError.Create('EndElement with no matching StartElement');
  Dec(FDepth);
  F := FStack[FDepth];
  if F.TagOpen then
  begin
    AddStr(FBuf, FLen, '/>');
    Exit;
  end;
  if FPretty and F.HasElementChild and not F.HasTextChild then
    Indent(FDepth);
  AddStr(FBuf, FLen, '</');
  AddStr(FBuf, FLen, F.Name);
  AddChar(FBuf, FLen, '>');
end;

procedure TXmlWriter.Attr(const AttrNameStr, Value: string);
begin
  if (FDepth <= 0) or not FStack[FDepth - 1].TagOpen then
    raise EXmlError.Create('Attr can only be written while a start tag is open');
  AddChar(FBuf, FLen, ' ');
  AddStr(FBuf, FLen, AttrNameStr);
  AddStr(FBuf, FLen, '="');
  XmlEscapeTo(FBuf, FLen, Value, True);
  AddChar(FBuf, FLen, '"');
end;

procedure TXmlWriter.Attr(const AttrNameStr: string; Value: Int64);
begin
  if (FDepth <= 0) or not FStack[FDepth - 1].TagOpen then
    raise EXmlError.Create('Attr can only be written while a start tag is open');
  AddChar(FBuf, FLen, ' ');
  AddStr(FBuf, FLen, AttrNameStr);
  AddStr(FBuf, FLen, '="');
  AppendInt64ToBuf(FBuf, FLen, Value);
  AddChar(FBuf, FLen, '"');
end;

procedure TXmlWriter.AttrUInt64(const AttrNameStr: string; Value: QWord);
begin
  if (FDepth <= 0) or not FStack[FDepth - 1].TagOpen then
    raise EXmlError.Create('AttrUInt64 can only be written while a start tag is open');
  AddChar(FBuf, FLen, ' ');
  AddStr(FBuf, FLen, AttrNameStr);
  AddStr(FBuf, FLen, '="');
  AppendUInt64ToBuf(FBuf, FLen, Value);
  AddChar(FBuf, FLen, '"');
end;

procedure TXmlWriter.Attr(const AttrNameStr: string; Value: Double);
begin
  Attr(AttrNameStr, JsonFloat(Value));
end;

procedure TXmlWriter.Attr(const AttrNameStr: string; Value: Boolean);
begin
  if Value then
    Attr(AttrNameStr, 'true')
  else
    Attr(AttrNameStr, 'false');
end;

procedure TXmlWriter.Text(const S: string);
begin
  if FDepth <= 0 then
    raise EXmlError.Create('Text cannot be written outside an element');
  if S = '' then
    Exit;
  CloseOpenTag;
  FStack[FDepth - 1].HasTextChild := True;
  XmlEscapeTo(FBuf, FLen, S, False);
end;

procedure TXmlWriter.Value(I: Int64);
begin
  if FDepth <= 0 then
    raise EXmlError.Create('Value cannot be written outside an element');
  CloseOpenTag;
  FStack[FDepth - 1].HasTextChild := True;
  AppendInt64ToBuf(FBuf, FLen, I);
end;

procedure TXmlWriter.ValueUInt64(Q: QWord);
begin
  if FDepth <= 0 then
    raise EXmlError.Create('ValueUInt64 cannot be written outside an element');
  CloseOpenTag;
  FStack[FDepth - 1].HasTextChild := True;
  AppendUInt64ToBuf(FBuf, FLen, Q);
end;

procedure TXmlWriter.Value(D: Double);
begin
  Text(JsonFloat(D));
end;

procedure TXmlWriter.Value(B: Boolean);
begin
  if B then
    Text('true')
  else
    Text('false');
end;

procedure TXmlWriter.Element(const ElemName, TextValue: string);
begin
  StartElement(ElemName);
  if TextValue <> '' then
    Text(TextValue);
  EndElement;
end;

procedure TXmlWriter.Element(const ElemName: string; Value: Int64);
begin
  StartElement(ElemName);
  Self.Value(Value);
  EndElement;
end;

procedure TXmlWriter.Element(const ElemName: string; Value: Double);
begin
  StartElement(ElemName);
  Self.Value(Value);
  EndElement;
end;

procedure TXmlWriter.Element(const ElemName: string; Value: Boolean);
begin
  StartElement(ElemName);
  Self.Value(Value);
  EndElement;
end;

procedure TXmlWriter.CData(const S: string);
begin
  if FDepth <= 0 then
    raise EXmlError.Create('CData cannot be written outside an element');
  if Pos(']]>', S) > 0 then
    raise EXmlError.Create('CDATA section cannot contain '']]>''');
  CloseOpenTag;
  FStack[FDepth - 1].HasTextChild := True;
  AddStr(FBuf, FLen, '<![CDATA[');
  AddStr(FBuf, FLen, S);
  AddStr(FBuf, FLen, ']]>');
end;

procedure TXmlWriter.Comment(const S: string);
begin
  if (Pos('--', S) > 0) or ((S <> '') and (S[Length(S)] = '-')) then
    raise EXmlError.Create('XML comment cannot contain ''--'' or end with ''-''');
  if FDepth > 0 then
  begin
    CloseOpenTag;
    if FPretty and not FStack[FDepth - 1].HasTextChild then
      Indent(FDepth);
    FStack[FDepth - 1].HasElementChild := True;
  end
  else
  begin
    if FPretty and (FTopItems > 0) then
      AddChar(FBuf, FLen, #10);
    Inc(FTopItems);
  end;
  AddStr(FBuf, FLen, '<!--');
  AddStr(FBuf, FLen, S);
  AddStr(FBuf, FLen, '-->');
end;

procedure TXmlWriter.PI(const Target, Data: string);
begin
  if FDepth > 0 then
  begin
    CloseOpenTag;
    if FPretty and not FStack[FDepth - 1].HasTextChild then
      Indent(FDepth);
    FStack[FDepth - 1].HasElementChild := True;
  end
  else
  begin
    if FPretty and (FTopItems > 0) then
      AddChar(FBuf, FLen, #10);
    Inc(FTopItems);
  end;
  AddStr(FBuf, FLen, '<?');
  AddStr(FBuf, FLen, Target);
  if Data <> '' then
  begin
    AddChar(FBuf, FLen, ' ');
    AddStr(FBuf, FLen, Data);
  end;
  AddStr(FBuf, FLen, '?>');
end;

procedure TXmlWriter.Raw(const XmlText: string);
  requires (FLen >= 0) and (FLen <= Length(FBuf));
  ensures (FLen >= 0) and (FLen <= Length(FBuf));
begin
  if FDepth > 0 then
    CloseOpenTag;
  AddStr(FBuf, FLen, XmlText);
end;

procedure TXmlWriter.RawChars(const S: specialize TReadOnlySpan<Char>);
begin
  if FDepth > 0 then
    CloseOpenTag;
  AddChars(FBuf, FLen, S);
end;

function TXmlWriter.AsXml: string;
begin
  if FLen = 0 then
    Result := ''
  else
    Result := SpanToString(FBuf[0..FLen - 1]);
end;

procedure TXmlWriter.Clear;
begin
  FLen := 0;
  FDepth := 0;
  FTopItems := 0;
end;

{ ---- DOM Serialization (fast zero-copy writeback from FSource when unmutated) ---- }

procedure WriteDomRec(W: TXmlWriter; Doc: TXmlDocument; N: PXmlRec);
var
  I: Integer;
  A: TXmlDomAttr;
begin
  case N^.Kind of
    xkElement:
      begin
        if W.FDepth > 0 then
        begin
          W.CloseOpenTag;
          if W.FPretty and not W.FStack[W.FDepth - 1].HasTextChild then
            W.Indent(W.FDepth);
          W.FStack[W.FDepth - 1].HasElementChild := True;
        end
        else if W.FPretty and (W.FTopItems > 0) then
          AddChar(W.FBuf, W.FLen, #10);

        if W.FDepth >= Length(W.FStack) then
          SetLength(W.FStack, Length(W.FStack) * 2 + 16);
        W.FStack[W.FDepth].Name := '';
        W.FStack[W.FDepth].TagOpen := True;
        W.FStack[W.FDepth].HasElementChild := False;
        W.FStack[W.FDepth].HasTextChild := False;
        Inc(W.FDepth);
        if W.FDepth = 1 then
          Inc(W.FTopItems);

        AddChar(W.FBuf, W.FLen, '<');
        if N^.NameInSource then
          AddChars(W.FBuf, W.FLen, Doc.FSource[1 + N^.NameStart..N^.NameStart + N^.NameLen])
        else
          AddStr(W.FBuf, W.FLen, N^.NameStr);

        for I := 0 to N^.AttrCount - 1 do
        begin
          A := N^.Attrs[I];
          AddChar(W.FBuf, W.FLen, ' ');
          if A.NameInSource then
            AddChars(W.FBuf, W.FLen, Doc.FSource[1 + A.NameStart..A.NameStart + A.NameLen])
          else
            AddStr(W.FBuf, W.FLen, A.NameStr);
          AddStr(W.FBuf, W.FLen, '="');
          if A.ValInSource and not A.ValEscaped then
          begin
            if A.ValLen > 0 then
              AddChars(W.FBuf, W.FLen,
                       Doc.FSource[1 + A.ValStart..A.ValStart + A.ValLen]);
          end
          else if A.ValInSource then
            XmlEscapeTo(W.FBuf, W.FLen, Doc.RecAttrValue(A), True)
          else
            XmlEscapeTo(W.FBuf, W.FLen, A.ValStr, True);
          AddChar(W.FBuf, W.FLen, '"');
        end;

        for I := 0 to N^.Count - 1 do
        begin
          if W.FPretty and (N^.Children[I]^.Kind = xkText) then
          begin
            { Drop formatting-only whitespace text nodes when pretty-printing }
            if Trim(Doc.RecValue(N^.Children[I])) = '' then
              Continue;
          end;
          WriteDomRec(W, Doc, N^.Children[I]);
        end;

        Dec(W.FDepth);
        if W.FStack[W.FDepth].TagOpen then
          AddStr(W.FBuf, W.FLen, '/>')
        else
        begin
          if W.FPretty and W.FStack[W.FDepth].HasElementChild and
             not W.FStack[W.FDepth].HasTextChild then
            W.Indent(W.FDepth);
          AddStr(W.FBuf, W.FLen, '</');
          if N^.NameInSource then
            AddChars(W.FBuf, W.FLen, Doc.FSource[1 + N^.NameStart..N^.NameStart + N^.NameLen])
          else
            AddStr(W.FBuf, W.FLen, N^.NameStr);
          AddChar(W.FBuf, W.FLen, '>');
        end;
      end;
    xkText:
      if N^.ValInSource and not N^.ValEscaped then
      begin
        if N^.ValLen > 0 then
        begin
          W.CloseOpenTag;
          W.FStack[W.FDepth - 1].HasTextChild := True;
          AddChars(W.FBuf, W.FLen,
                   Doc.FSource[1 + N^.ValStart..N^.ValStart + N^.ValLen]);
        end;
      end
      else
        W.Text(Doc.RecValue(N));
    xkCData:
      W.CData(Doc.RecValue(N));
    xkComment:
      W.Comment(Doc.RecValue(N));
    xkPI:
      W.PI(Doc.RecName(N), Doc.RecValue(N));
  end;
end;

procedure TXmlNode.WriteTo(W: TXmlWriter);
begin
  if FNode = nil then
    raise EXmlError.Create('the XML node is not there');
  if FAttrIndex >= 0 then
    W.Text(Text)
  else
    WriteDomRec(W, FDoc, FNode);
end;

function TXmlNode.ToXml(Pretty: Boolean): string;
var
  W: TXmlWriter;
begin
  W := TXmlWriter.Create(Pretty);
  try
    WriteTo(W);
    Result := W.AsXml;
  finally
    W.Free;
  end;
end;

procedure TXmlDocument.WriteTo(W: TXmlWriter);
var
  I: Integer;
begin
  if FHasDeclaration then
    W.Declaration(FVersion, FEncoding, FStandalone);
  for I := 0 to FNodeCount - 1 do
    WriteDomRec(W, Self, FNodes[I]);
end;

function TXmlDocument.ToXml(Pretty: Boolean): string;
var
  W: TXmlWriter;
begin
  W := TXmlWriter.Create(Pretty);
  try
    WriteTo(W);
    Result := W.AsXml;
  finally
    W.Free;
  end;
end;

{ ---- Top-level Parse, Valid, and DOM Iterators ---- }

function XmlParse(const Text: string; Options: TXmlReaderOptions): TXmlDocument;
begin
  Result := TXmlDocument.Create;
  try
    Result.Load(Text, Options);
  except
    Result.Free;
    raise;
  end;
end;

function XmlValid(const Text: string): Boolean;
var
  R: TXmlReader;
begin
  R := TXmlReader.Create(Text);
  try
    try
      while R.Read do
        ;
      Result := True;
    except
      on EXmlError do
        Result := False;
    end;
  finally
    R.Free;
  end;
end;

function XmlChildren(const N: TXmlNode): iterator TXmlNode;
var
  I: Integer;
begin
  for I := 0 to N.Count - 1 do
    yield N.At(I);
end;

function XmlElements(const N: TXmlNode): iterator TXmlNode;
var
  I: Integer;
  C: TXmlNode;
begin
  for I := 0 to N.Count - 1 do
  begin
    C := N.At(I);
    if C.IsElement then
      yield C;
  end;
end;

function XmlElementsNamed(const N: TXmlNode; const ChildName: string): iterator TXmlNode;
var
  I: Integer;
  C: TXmlNode;
begin
  for I := 0 to N.Count - 1 do
  begin
    C := N.At(I);
    if C.IsElement and (C.Name = ChildName) then
      yield C;
  end;
end;

function XmlAttrs(const N: TXmlNode): iterator TXmlAttr;
var
  I: Integer;
  A: TXmlAttr;
begin
  for I := 0 to N.AttrCount - 1 do
  begin
    A.Name := N.AttrName(I);
    A.Value := N.AttrValue(I);
    yield A;
  end;
end;

{ ---- TXmlLazy & Lazy Zero-DOM Queries ---- }

function MissingLazy: TXmlLazy; inline;
begin
  Result.FText := '';
  Result.FStart := 0;
  Result.FLen := -1;
  Result.FIsAttr := False;
  Result.FAttrEscaped := False;
end;

function MakeElemLazy(const Text: string; Start, Stop: Integer): TXmlLazy; inline;
begin
  Result.FText := Text;
  Result.FStart := Start;
  Result.FLen := Stop - Start;
  Result.FIsAttr := False;
  Result.FAttrEscaped := False;
end;

function MakeAttrLazy(const Text: string; Start, Len: Integer; Escaped: Boolean): TXmlLazy; inline;
begin
  Result.FText := Text;
  Result.FStart := Start;
  Result.FLen := Len;
  Result.FIsAttr := True;
  Result.FAttrEscaped := Escaped;
end;

function LazyWalk(const Text: string; RangeStart, RangeLen: Integer;
                  const Steps: array of TXmlKey; AllowRootSkip: Boolean): TXmlLazy;
var
  R: TXmlReader;
  StepIdx, Nth, Seen, ElemIdx, AIdx, ElemStart: Integer;
  StepName, TargetName: string;
  HasBracket, Matched: Boolean;
begin
  if RangeLen < 0 then
    Exit(MissingLazy);
  R := TXmlReader.CreateRange(Text, RangeStart, RangeLen, [xroFragment]);
  try
    { Position on the enclosing root element of this range }
    while R.Read and (R.Token <> xtStartElement) do
      ;
    if R.Token <> xtStartElement then
      Exit(MissingLazy);
    ElemStart := R.TokenStart;

    StepIdx := 0;
    if AllowRootSkip and (Length(Steps) > 0) and (Steps[0].Index < 0) and
       (Steps[0].Name <> '') and (Steps[0].Name[1] <> '@') and
       R.NameEquals(Steps[0].Name) then
      Inc(StepIdx);

    while StepIdx <= High(Steps) do
    begin
      StepName := Steps[StepIdx].Name;
      { Attribute step '@attr' must be the final step }
      if (Steps[StepIdx].Index < 0) and (StepName <> '') and (StepName[1] = '@') then
      begin
        if StepIdx < High(Steps) then
          Exit(MissingLazy);
        AIdx := R.FindAttr(Copy(StepName, 2, MaxInt));
        if AIdx < 0 then
          Exit(MissingLazy);
        Exit(MakeAttrLazy(Text, R.FAttrs[AIdx].ValStart, R.FAttrs[AIdx].ValLen,
                          R.FAttrs[AIdx].Escaped));
      end;

      { Step into child elements of the current xtStartElement }
      if R.FPendingEmptyEnd then
        Exit(MissingLazy);

      HasBracket := False;
      TargetName := StepName;
      Nth := 0;
      if Steps[StepIdx].Index < 0 then
        HasBracket := SplitNameBracket(StepName, TargetName, Nth);

      Seen := 0;
      ElemIdx := 0;
      Matched := False;
      while R.Read do
      begin
        if R.Token = xtEndElement then
          Exit(MissingLazy);
        if R.Token <> xtStartElement then
          Continue;

        if Steps[StepIdx].Index >= 0 then
        begin
          if ElemIdx = Steps[StepIdx].Index then
          begin
            ElemStart := R.TokenStart;
            Matched := True;
            Break;
          end;
          Inc(ElemIdx);
          R.Skip;
        end
        else if R.NameEquals(TargetName) then
        begin
          if not HasBracket or (Seen = Nth) then
          begin
            ElemStart := R.TokenStart;
            Matched := True;
            Break;
          end;
          Inc(Seen);
          R.Skip;
        end
        else
          R.Skip;
      end;

      if not Matched then
        Exit(MissingLazy);
      Inc(StepIdx);
    end;

    R.Skip;
    Result := MakeElemLazy(Text, ElemStart, R.Position);
  finally
    R.Free;
  end;
end;

function XmlLazy(const Text: string): TXmlLazy;
var
  Empty: array of TXmlKey;
begin
  Empty := nil;
  Result := LazyWalk(Text, 0, Length(Text), Empty, False);
end;

function XmlGet(const Text: string; const Steps: array of TXmlKey): TXmlLazy;
begin
  Result := LazyWalk(Text, 0, Length(Text), Steps, True);
end;

function XmlGetPath(const Text, Query: string): TXmlLazy;
begin
  Result := LazyWalk(Text, 0, Length(Text), ParseQuerySteps(Query), True);
end;

function TXmlLazy.Exists: Boolean;
begin
  Result := FLen >= 0;
end;

function TXmlLazy.IsAttribute: Boolean;
begin
  Result := (FLen >= 0) and FIsAttr;
end;

function TXmlLazy.Raw: string;
begin
  if FLen < 0 then
    Result := ''
  else
    Result := Copy(FText, FStart + 1, FLen);
end;

function TXmlLazy.Name: string;
var
  R: TXmlReader;
begin
  if (FLen < 0) or FIsAttr then
    Exit('');
  R := TXmlReader.CreateRange(FText, FStart, FLen, [xroFragment]);
  try
    if R.Read and (R.Token = xtStartElement) then
      Result := R.Name
    else
      Result := '';
  finally
    R.Free;
  end;
end;

function TXmlLazy.Attr(const AttrNameStr: string): string;
var
  R: TXmlReader;
begin
  if (FLen < 0) or FIsAttr then
    Exit('');
  R := TXmlReader.CreateRange(FText, FStart, FLen, [xroFragment]);
  try
    if R.Read and (R.Token = xtStartElement) then
      Result := R.Attr(AttrNameStr)
    else
      Result := '';
  finally
    R.Free;
  end;
end;

function TXmlLazy.HasAttr(const AttrNameStr: string): Boolean;
var
  R: TXmlReader;
begin
  if (FLen < 0) or FIsAttr then
    Exit(False);
  R := TXmlReader.CreateRange(FText, FStart, FLen, [xroFragment]);
  try
    Result := R.Read and (R.Token = xtStartElement) and R.HasAttr(AttrNameStr);
  finally
    R.Free;
  end;
end;

function TXmlLazy.Text: string;
var
  R: TXmlReader;
  Buf: TXmlCharBuf;
  Len: Integer;
begin
  if FLen < 0 then
    Exit('');
  if FIsAttr then
  begin
    if not FAttrEscaped then
      Exit(Copy(FText, FStart + 1, FLen));
    Exit(XmlDecodeSlice(FText, FStart, FStart + FLen, True));
  end;
  R := TXmlReader.CreateRange(FText, FStart, FLen, [xroFragment]);
  try
    SetLength(Buf, 64);
    Len := 0;
    while R.Read do
      if R.Token in [xtText, xtCData] then
        AddStr(Buf, Len, R.AsString);
    if Len = 0 then
      Result := ''
    else
      Result := SpanToString(Buf[0..Len - 1]);
  finally
    R.Free;
  end;
end;

function TXmlLazy.AsString: string;
begin
  if FLen < 0 then
    raise EXmlError.Create('the XML value is not there');
  Result := Text;
end;

function TXmlLazy.AsInt64: Int64;
begin
  Result := ParseXmlInt64(FText, AsString, FStart);
end;

function TXmlLazy.AsUInt64: QWord;
begin
  Result := ParseXmlUInt64(FText, AsString, FStart);
end;

function TXmlLazy.AsDouble: Double;
begin
  Result := ParseXmlDouble(FText, AsString, FStart);
end;

function TXmlLazy.AsBoolean: Boolean;
begin
  Result := ParseXmlBoolean(FText, AsString, FStart);
end;

function TXmlLazy.Get(const Steps: array of TXmlKey): TXmlLazy;
begin
  if (FLen < 0) or FIsAttr then
    Exit(MissingLazy);
  Result := LazyWalk(FText, FStart, FLen, Steps, False);
end;

function TXmlLazy.GetPath(const Query: string): TXmlLazy;
begin
  if (FLen < 0) or FIsAttr then
    Exit(MissingLazy);
  Result := LazyWalk(FText, FStart, FLen, ParseQuerySteps(Query), False);
end;

function TXmlLazy.Parse: TXmlDocument;
begin
  if (FLen < 0) or FIsAttr then
    raise EXmlError.Create('the XML element is not there');
  Result := XmlParse(Raw);
end;

function XmlLazyElements(const L: TXmlLazy; const ChildName: string): iterator TXmlLazy;
var
  R: TXmlReader;
  A: Integer;
begin
  if (L.FLen < 0) or L.FIsAttr then
    Exit;
  R := TXmlReader.CreateRange(L.FText, L.FStart, L.FLen, [xroFragment]);
  try
    while R.Read and (R.Token <> xtStartElement) do
      ;
    if (R.Token <> xtStartElement) or R.FPendingEmptyEnd then
      Exit;
    while R.Read do
    begin
      if R.Token = xtEndElement then
        Break;
      if R.Token = xtStartElement then
      begin
        A := R.TokenStart;
        if (ChildName = '') or R.NameEquals(ChildName) then
        begin
          R.Skip;
          yield MakeElemLazy(L.FText, A, R.Position);
        end
        else
          R.Skip;
      end;
    end;
  finally
    R.Free;
  end;
end;

function XmlLazyElements(const Text: string; const ChildName: string): iterator TXmlLazy;
begin
  yield from XmlLazyElements(XmlLazy(Text), ChildName);
end;

end.
