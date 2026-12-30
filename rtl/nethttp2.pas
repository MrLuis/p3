{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* nethttp2 - the header compression of HTTP/2, HPACK (RFC 7541); the
   protocol itself is still to come. Needs --mode=objfpc.

   One THpackEncoder and one THpackDecoder per direction of a
   connection: both keep a table of the headers seen before, so blocks are
   encoded and decoded in the order they are sent.

     Block := Enc.Encode(Headers);
     case Dec.Decode(Block, Headers) of
       hrOk: ...
       hrTooLarge: ...  { more than Dec.MaxListSize: refuse the request; the
                          connection can go on }
       hrBad: ...       { Dec.Error; the connection cannot go on }
     end;

   A header is a name (lower case in HTTP/2), a value, and Sensitive: true
   for one that no table may keep, here or in a proxy (RFC 7541, 7.1.3).
   authorization, proxy-authorization and short cookies are treated so
   whatever it says. *)
unit nethttp2;

{$H+}
{$modeswitch advancedrecords}

interface

{$IFNDEF P3_OBJFPC}
uses nethttp2_needs_mode_objfpc;
{$ELSE}

uses sysutils;

const
  { the size of a header table before any SETTINGS says otherwise }
  HpackDefaultTableSize = 4096;

type
  THttp2Header = record
    Name, Value: string;
    Sensitive: Boolean;        { in no table (decoded: it was sent so) }
  end;
  THttp2Headers = array of THttp2Header;

  { bytes put together: a string grown by doubling }
  THttp2Buffer = record
  private
    FData: string;
    FLen: Integer;
  public
    procedure Clear;
    procedure AddByte(B: Integer);
    procedure Add(const S: string);
    { the bytes so far, and the buffer is empty again }
    function Take: string;
    property Count: Integer read FLen;
  end;

  THpackResult = (hrOk, hrTooLarge, hrBad);

  { The dynamic table: the last headers sent, the newest first, as many as
    fit in MaxSize (each counts its bytes and 32 more). }
  THpackTable = class
  private
    FNames, FValues: array of string;   { a ring }
    FNewest: Integer;                   { the newest one's place in it }
    FCount, FSize, FMaxSize: Integer;
    procedure Evict(Limit: Integer);
    function Place(I: Integer): Integer;
  public
    constructor Create(AMaxSize: Integer);
    procedure SetMaxSize(N: Integer);
    procedure Add(const Name, Value: string);
    { the I-th newest, from 1; False past the end }
    function Get(I: Integer; out Name, Value: string): Boolean;
    { the newest entry with this name and value (Exact), or else with this
      name; 0 if none }
    function Find(const Name, Value: string; out Exact: Boolean): Integer;
    property Count: Integer read FCount;
    property Size: Integer read FSize;
    property MaxSize: Integer read FMaxSize;
  end;

  THpackEncoder = class
  private
    FTable: THpackTable;
    FPending: Boolean;                  { a new table size to announce }
    FPendingLow, FPendingSize: Integer; { the smallest since, and the last }
  public
    constructor Create;
    destructor Destroy; override;
    { the peer's SETTINGS_HEADER_TABLE_SIZE (we use HpackDefaultTableSize of
      it at most) }
    procedure SetPeerTableSize(N: Int64);
    function Encode(const Headers: array of THttp2Header): string;
    property Table: THpackTable read FTable;
  end;

  THpackDecoder = class
  private
    FTable: THpackTable;
    FLimit: Integer;                    { the size we allow (our SETTINGS) }
    FMustShrink: Boolean;               { the peer has to say it does }
    FError: string;
    function Bad(const Why: string): THpackResult;
  public
    { the most a list may take decoded (its bytes, and 32 a header) }
    MaxListSize: Integer;
    constructor Create(AMaxListSize: Integer = 65536);
    destructor Destroy; override;
    { our SETTINGS_HEADER_TABLE_SIZE, once the peer has acknowledged it }
    procedure SetTableSize(N: Integer);
    { one whole header block. A list over MaxListSize is not kept, but the
      table is right for the next block. }
    function Decode(const Block: string; out Headers: THttp2Headers): THpackResult;
    property Error: string read FError;
    property Table: THpackTable read FTable;
  end;

function Http2Header(const Name, Value: string; Sensitive: Boolean = false): THttp2Header;

{ The integer at S[P] whose first byte gives it Bits bits (RFC 7541, 5.1);
  P moves past it. False if it does not end in S or has more than four bytes
  after the first (it could pass 2^28, more than anything here may be). }
function HpackReadInt(const S: string; var P: Integer; Bits: Integer;
                      out V: Integer): Boolean;
{ First: the bits of the first byte above the integer's }
procedure HpackWriteInt(var B: THttp2Buffer; First, Bits, V: Integer);
{ S in HPACK's Huffman code; Len bytes at S[From] decoded, False if they are
  not valid }
function HpackHuffmanEncode(const S: string): string;
function HpackHuffmanDecode(const S: string; From, Len: Integer; out R: string): Boolean;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

function Http2Header(const Name, Value: string; Sensitive: Boolean): THttp2Header;
begin
  Result.Name := Name;
  Result.Value := Value;
  Result.Sensitive := Sensitive;
end;

{ ---- THttp2Buffer ---- }

procedure THttp2Buffer.Clear;
begin
  FData := '';
  FLen := 0;
end;

{ Room for N more bytes. Past 2 GB: EIntOverflow (nothing may wrap here). }
procedure GrowTo(var Data: string; Len, N: Integer);
  requires (Len >= 0) and (N >= 0);
  ensures Length(Data) - Len >= N;
  modifies nothing;
var
  need, cap: Integer;
begin
  {$push}{$Q+}
  need := Len + N;
  {$pop}
  cap := Length(Data);
  if need <= cap then
    exit;
  if cap <= MaxInt div 2 then
    cap := cap * 2
  else
    cap := MaxInt;
  if cap < 64 then
    cap := 64;
  if cap < need then
    cap := need;
  SetLength(Data, cap);
end;

procedure THttp2Buffer.AddByte(B: Integer);
begin
  if FLen >= Length(FData) then
    GrowTo(FData, FLen, 1);
  FLen := FLen + 1;
  FData[FLen] := Chr(B and 255);
end;

procedure THttp2Buffer.Add(const S: string);
var
  n: Integer;
begin
  n := Length(S);
  if n = 0 then
    exit;
  GrowTo(FData, FLen, n);
  Move(S[1], FData[FLen + 1], n);
  FLen := FLen + n;
end;

function THttp2Buffer.Take: string;
begin
  SetLength(FData, FLen);
  Result := FData;
  FData := '';
  FLen := 0;
end;

{ ---- the static table (RFC 7541, appendix A) ---- }

const
  StaticCount = 61;

type
  TStaticEntry = record
    Name, Value: string;
  end;

const
  StaticTable: array[1..StaticCount] of TStaticEntry = (
    (Name: ':authority'; Value: ''),
    (Name: ':method'; Value: 'GET'),
    (Name: ':method'; Value: 'POST'),
    (Name: ':path'; Value: '/'),
    (Name: ':path'; Value: '/index.html'),
    (Name: ':scheme'; Value: 'http'),
    (Name: ':scheme'; Value: 'https'),
    (Name: ':status'; Value: '200'),
    (Name: ':status'; Value: '204'),
    (Name: ':status'; Value: '206'),
    (Name: ':status'; Value: '304'),
    (Name: ':status'; Value: '400'),
    (Name: ':status'; Value: '404'),
    (Name: ':status'; Value: '500'),
    (Name: 'accept-charset'; Value: ''),
    (Name: 'accept-encoding'; Value: 'gzip, deflate'),
    (Name: 'accept-language'; Value: ''),
    (Name: 'accept-ranges'; Value: ''),
    (Name: 'accept'; Value: ''),
    (Name: 'access-control-allow-origin'; Value: ''),
    (Name: 'age'; Value: ''),
    (Name: 'allow'; Value: ''),
    (Name: 'authorization'; Value: ''),
    (Name: 'cache-control'; Value: ''),
    (Name: 'content-disposition'; Value: ''),
    (Name: 'content-encoding'; Value: ''),
    (Name: 'content-language'; Value: ''),
    (Name: 'content-length'; Value: ''),
    (Name: 'content-location'; Value: ''),
    (Name: 'content-range'; Value: ''),
    (Name: 'content-type'; Value: ''),
    (Name: 'cookie'; Value: ''),
    (Name: 'date'; Value: ''),
    (Name: 'etag'; Value: ''),
    (Name: 'expect'; Value: ''),
    (Name: 'expires'; Value: ''),
    (Name: 'from'; Value: ''),
    (Name: 'host'; Value: ''),
    (Name: 'if-match'; Value: ''),
    (Name: 'if-modified-since'; Value: ''),
    (Name: 'if-none-match'; Value: ''),
    (Name: 'if-range'; Value: ''),
    (Name: 'if-unmodified-since'; Value: ''),
    (Name: 'last-modified'; Value: ''),
    (Name: 'link'; Value: ''),
    (Name: 'location'; Value: ''),
    (Name: 'max-forwards'; Value: ''),
    (Name: 'proxy-authenticate'; Value: ''),
    (Name: 'proxy-authorization'; Value: ''),
    (Name: 'range'; Value: ''),
    (Name: 'referer'; Value: ''),
    (Name: 'refresh'; Value: ''),
    (Name: 'retry-after'; Value: ''),
    (Name: 'server'; Value: ''),
    (Name: 'set-cookie'; Value: ''),
    (Name: 'strict-transport-security'; Value: ''),
    (Name: 'transfer-encoding'; Value: ''),
    (Name: 'user-agent'; Value: ''),
    (Name: 'vary'; Value: ''),
    (Name: 'via'; Value: ''),
    (Name: 'www-authenticate'; Value: '')
  );

{ the first static entry with this name and value (Exact), or this name }
function FindStatic(const Name, Value: string; out Exact: Boolean): Integer;
var
  i: Integer;
begin
  Result := 0;
  Exact := false;
  for i := 1 to StaticCount do
    if StaticTable[i].Name = Name then
    begin
      if StaticTable[i].Value = Value then
      begin
        Exact := true;
        exit(i);
      end;
      if Result = 0 then
        Result := i;
    end
    else if Result <> 0 then
      exit;                    { (entries of one name are together) }
end;

{ ---- the dynamic table ---- }

const
  EntryOverhead = 32;

constructor THpackTable.Create(AMaxSize: Integer);
begin
  inherited Create;
  FMaxSize := AMaxSize;
end;

function THpackTable.Place(I: Integer): Integer;
begin
  Result := FNewest - (I - 1);
  if Result < 0 then
    Result := Result + Length(FNames);
end;

{ drops the oldest entries until they take Limit at most }
procedure THpackTable.Evict(Limit: Integer);
var
  k: Integer;
begin
  while (FSize > Limit) and (FCount > 0) do
  begin
    k := Place(FCount);
    FSize := FSize - Length(FNames[k]) - Length(FValues[k]) - EntryOverhead;
    FNames[k] := '';
    FValues[k] := '';
    FCount := FCount - 1;
  end;
end;

procedure THpackTable.SetMaxSize(N: Integer);
begin
  FMaxSize := N;
  Evict(N);
end;

procedure THpackTable.Add(const Name, Value: string);
var
  need: Int64;
  names, values: array of string;
  i, k, cap: Integer;
begin
  need := Int64(Length(Name)) + Length(Value) + EntryOverhead;
  if need > FMaxSize then
  begin
    Evict(0);                  { (RFC 7541, 4.4: not an error) }
    exit;
  end;
  Evict(FMaxSize - Integer(need));
  if FCount = Length(FNames) then
  begin
    cap := FCount * 2;
    if cap = 0 then
      cap := 8;
    SetLength(names, cap);
    SetLength(values, cap);
    for i := 1 to FCount do    { the oldest at 0 }
    begin
      k := Place(FCount + 1 - i);
      names[i - 1] := FNames[k];
      values[i - 1] := FValues[k];
    end;
    FNames := names;
    FValues := values;
    FNewest := FCount - 1;
  end;
  FNewest := FNewest + 1;
  if FNewest >= Length(FNames) then
    FNewest := 0;
  FNames[FNewest] := Name;
  FValues[FNewest] := Value;
  FCount := FCount + 1;
  FSize := FSize + Integer(need);
end;

function THpackTable.Get(I: Integer; out Name, Value: string): Boolean;
var
  k: Integer;
begin
  if (I < 1) or (I > FCount) then
    exit(false);
  k := Place(I);
  Name := FNames[k];
  Value := FValues[k];
  Result := true;
end;

function THpackTable.Find(const Name, Value: string; out Exact: Boolean): Integer;
var
  i, k: Integer;
begin
  Result := 0;
  Exact := false;
  for i := 1 to FCount do
  begin
    k := Place(i);
    if FNames[k] = Name then
    begin
      if FValues[k] = Value then
      begin
        Exact := true;
        exit(i);
      end;
      if Result = 0 then
        Result := i;
    end;
  end;
end;

{ ---- integers ---- }

function HpackReadInt(const S: string; var P: Integer; Bits: Integer;
                      out V: Integer): Boolean;
  requires (P >= 1) and (Bits >= 1) and (Bits <= 8) and (Length(S) < MaxInt);
  ensures (V >= 0) and (P >= old(P));
  ensures Result implies ((P > old(P)) and (P <= Length(S) + 1));
  modifies nothing;
var
  top, b, k, scale: Integer;
begin
  Result := false;
  V := 0;
  if P > Length(S) then
    exit;
  case Bits of
    1: top := 1;
    2: top := 3;
    3: top := 7;
    4: top := 15;
    5: top := 31;
    6: top := 63;
    7: top := 127;
  else
    top := 255;
  end;
  V := Ord(S[P]) mod (top + 1);
  P := P + 1;
  if V < top then
    exit(true);
  scale := 1;
  for k := 1 to 4 do
  begin
    invariant (P >= 2) and (P > old(P)) and (P <= Length(S) + 1);
    invariant ((k = 1) implies ((scale = 1) and (V >= 0) and (V <= 255))) and
      ((k = 2) implies ((scale = 128) and (V >= 0) and (V <= 255 + 127))) and
      ((k = 3) implies ((scale = 16384) and (V >= 0) and (V <= 255 + 16383))) and
      ((k = 4) implies ((scale = 2097152) and (V >= 0) and (V <= 255 + 2097151)));
    if P > Length(S) then
      exit;
    b := Ord(S[P]);
    P := P + 1;
    V := V + (b mod 128) * scale;
    if b < 128 then
      exit(true);
    if k < 4 then
      scale := scale * 128;
  end;
end;

procedure HpackWriteInt(var B: THttp2Buffer; First, Bits, V: Integer);
var
  top: Integer;
begin
  top := (1 shl Bits) - 1;
  if V < top then
  begin
    B.AddByte(First or V);
    exit;
  end;
  B.AddByte(First or top);
  V := V - top;
  while V >= 128 do
  begin
    B.AddByte((V and 127) or 128);
    V := V shr 7;
  end;
  B.AddByte(V);
end;

{ ---- Huffman (RFC 7541, appendix B) ----

  The code is canonical: codes of one length follow each other in the order
  of their symbols, and a longer one starts where the shorter ones end. So
  the lengths say it all; the other tables were made from them. }

const
  Eos = 256;
  MaxCode = 30;
  HuffLen: array[0..Eos] of Byte = (
    13, 23, 28, 28, 28, 28, 28, 28, 28, 24, 30, 28, 28, 30, 28, 28,
    28, 28, 28, 28, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 28,
     6, 10, 10, 12, 13,  6,  8, 11, 10, 10,  8, 11,  8,  6,  6,  6,
     5,  5,  5,  6,  6,  6,  6,  6,  6,  6,  7,  8, 15,  6, 12, 10,
    13,  6,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,  7,
     7,  7,  7,  7,  7,  7,  7,  7,  8,  7,  8, 13, 19, 13, 14,  6,
    15,  5,  6,  5,  6,  5,  6,  6,  6,  5,  7,  7,  6,  6,  6,  5,
     6,  7,  6,  5,  5,  6,  7,  7,  7,  7,  7, 15, 11, 14, 13, 28,
    20, 22, 20, 20, 22, 22, 22, 23, 22, 23, 23, 23, 23, 23, 24, 23,
    24, 24, 22, 23, 24, 23, 23, 23, 23, 21, 22, 23, 22, 23, 23, 24,
    22, 21, 20, 22, 22, 23, 23, 21, 23, 22, 22, 24, 21, 22, 23, 23,
    21, 21, 22, 21, 23, 22, 23, 23, 20, 22, 22, 22, 23, 22, 22, 23,
    26, 26, 20, 19, 22, 23, 22, 25, 26, 26, 26, 27, 27, 26, 24, 25,
    19, 21, 26, 27, 27, 26, 27, 24, 21, 21, 26, 26, 28, 27, 27, 27,
    20, 24, 20, 21, 22, 21, 21, 23, 22, 22, 25, 25, 24, 24, 26, 23,
    26, 27, 26, 26, 27, 27, 27, 27, 27, 28, 27, 27, 27, 27, 27, 26,
    30
  );
  { the codes, which follow from the lengths: }
  HuffCode: array[0..Eos] of Cardinal = (
        $1ff8,   $7fffd8,  $fffffe2,  $fffffe3,  $fffffe4,  $fffffe5,  $fffffe6,  $fffffe7,
     $fffffe8,   $ffffea, $3ffffffc,  $fffffe9,  $fffffea, $3ffffffd,  $fffffeb,  $fffffec,
     $fffffed,  $fffffee,  $fffffef,  $ffffff0,  $ffffff1,  $ffffff2, $3ffffffe,  $ffffff3,
     $ffffff4,  $ffffff5,  $ffffff6,  $ffffff7,  $ffffff8,  $ffffff9,  $ffffffa,  $ffffffb,
          $14,      $3f8,      $3f9,      $ffa,     $1ff9,       $15,       $f8,      $7fa,
         $3fa,      $3fb,       $f9,      $7fb,       $fa,       $16,       $17,       $18,
           $0,        $1,        $2,       $19,       $1a,       $1b,       $1c,       $1d,
          $1e,       $1f,       $5c,       $fb,     $7ffc,       $20,      $ffb,      $3fc,
        $1ffa,       $21,       $5d,       $5e,       $5f,       $60,       $61,       $62,
          $63,       $64,       $65,       $66,       $67,       $68,       $69,       $6a,
          $6b,       $6c,       $6d,       $6e,       $6f,       $70,       $71,       $72,
          $fc,       $73,       $fd,     $1ffb,    $7fff0,     $1ffc,     $3ffc,       $22,
        $7ffd,        $3,       $23,        $4,       $24,        $5,       $25,       $26,
          $27,        $6,       $74,       $75,       $28,       $29,       $2a,        $7,
          $2b,       $76,       $2c,        $8,        $9,       $2d,       $77,       $78,
          $79,       $7a,       $7b,     $7ffe,      $7fc,     $3ffd,     $1ffd,  $ffffffc,
       $fffe6,   $3fffd2,    $fffe7,    $fffe8,   $3fffd3,   $3fffd4,   $3fffd5,   $7fffd9,
      $3fffd6,   $7fffda,   $7fffdb,   $7fffdc,   $7fffdd,   $7fffde,   $ffffeb,   $7fffdf,
      $ffffec,   $ffffed,   $3fffd7,   $7fffe0,   $ffffee,   $7fffe1,   $7fffe2,   $7fffe3,
      $7fffe4,   $1fffdc,   $3fffd8,   $7fffe5,   $3fffd9,   $7fffe6,   $7fffe7,   $ffffef,
      $3fffda,   $1fffdd,    $fffe9,   $3fffdb,   $3fffdc,   $7fffe8,   $7fffe9,   $1fffde,
      $7fffea,   $3fffdd,   $3fffde,   $fffff0,   $1fffdf,   $3fffdf,   $7fffeb,   $7fffec,
      $1fffe0,   $1fffe1,   $3fffe0,   $1fffe2,   $7fffed,   $3fffe1,   $7fffee,   $7fffef,
       $fffea,   $3fffe2,   $3fffe3,   $3fffe4,   $7ffff0,   $3fffe5,   $3fffe6,   $7ffff1,
     $3ffffe0,  $3ffffe1,    $fffeb,    $7fff1,   $3fffe7,   $7ffff2,   $3fffe8,  $1ffffec,
     $3ffffe2,  $3ffffe3,  $3ffffe4,  $7ffffde,  $7ffffdf,  $3ffffe5,   $fffff1,  $1ffffed,
       $7fff2,   $1fffe3,  $3ffffe6,  $7ffffe0,  $7ffffe1,  $3ffffe7,  $7ffffe2,   $fffff2,
      $1fffe4,   $1fffe5,  $3ffffe8,  $3ffffe9,  $ffffffd,  $7ffffe3,  $7ffffe4,  $7ffffe5,
       $fffec,   $fffff3,    $fffed,   $1fffe6,   $3fffe9,   $1fffe7,   $1fffe8,   $7ffff3,
      $3fffea,   $3fffeb,  $1ffffee,  $1ffffef,   $fffff4,   $fffff5,  $3ffffea,   $7ffff4,
     $3ffffeb,  $7ffffe6,  $3ffffec,  $3ffffed,  $7ffffe7,  $7ffffe8,  $7ffffe9,  $7ffffea,
     $7ffffeb,  $ffffffe,  $7ffffec,  $7ffffed,  $7ffffee,  $7ffffef,  $7fffff0,  $3ffffee,
    $3fffffff
  );
  { by length: its first code; how many codes; the place of the first one's
    symbol in HuffSym }
  FirstCode: array[1..MaxCode] of Cardinal = (
           $0,        $0,        $0,        $0,        $0,       $14,       $5c,       $f8,
         $1fc,      $3f8,      $7fa,      $ffa,     $1ff8,     $3ffc,     $7ffc,     $fffe,
       $1fffc,    $3fff8,    $7fff0,    $fffe6,   $1fffdc,   $3fffd2,   $7fffd8,   $ffffea,
     $1ffffec,  $3ffffe0,  $7ffffde,  $fffffe2, $1ffffffe, $3ffffffc
  );
  CodeCount: array[1..MaxCode] of Integer = (
     0,  0,  0,  0, 10, 26, 32,  6,  0,  5,  3,  2,  6,  2,  3,  0,  0,  0,  3,  8, 13, 26,
    29, 12,  4, 15, 19, 29,  0,  4
  );
  SymStart: array[1..MaxCode] of Integer = (
      0,   0,   0,   0,   0,  10,  36,  68,  74,  74,  79,  82,  84,  90,  92,  95,  95,
     95,  95,  98, 106, 119, 145, 174, 186, 190, 205, 224, 253, 253
  );
  HuffSym: array[0..Eos] of Word = (
     48,  49,  50,  97,  99, 101, 105, 111, 115, 116,  32,  37,  45,  46,  47,  51,  52,
     53,  54,  55,  56,  57,  61,  65,  95,  98, 100, 102, 103, 104, 108, 109, 110, 112,
    114, 117,  58,  66,  67,  68,  69,  70,  71,  72,  73,  74,  75,  76,  77,  78,  79,
     80,  81,  82,  83,  84,  85,  86,  87,  89, 106, 107, 113, 118, 119, 120, 121, 122,
     38,  42,  44,  59,  88,  90,  33,  34,  40,  41,  63,  39,  43, 124,  35,  62,   0,
     36,  64,  91,  93, 126,  94, 125,  60,  96, 123,  92, 195, 208, 128, 130, 131, 162,
    184, 194, 224, 226, 153, 161, 167, 172, 176, 177, 179, 209, 216, 217, 227, 229, 230,
    129, 132, 133, 134, 136, 146, 154, 156, 160, 163, 164, 169, 170, 173, 178, 181, 185,
    186, 187, 189, 190, 196, 198, 228, 232, 233,   1, 135, 137, 138, 139, 140, 141, 143,
    147, 149, 150, 151, 152, 155, 157, 158, 165, 166, 168, 174, 175, 180, 182, 183, 188,
    191, 197, 231, 239,   9, 142, 144, 145, 148, 159, 171, 206, 215, 225, 236, 237, 199,
    207, 234, 235, 192, 193, 200, 201, 202, 205, 210, 213, 218, 219, 238, 240, 242, 243,
    255, 203, 204, 211, 212, 214, 221, 222, 223, 241, 244, 245, 246, 247, 248, 250, 251,
    252, 253, 254,   2,   3,   4,   5,   6,   7,   8,  11,  12,  14,  15,  16,  17,  18,
     19,  20,  21,  23,  24,  25,  26,  27,  28,  29,  30,  31, 127, 220, 249,  10,  13,
     22, 256
  );
  { the code that starts these 8 bits, if it has 8 or fewer: its length *
    256 + its symbol; 0 for a longer one }
  Quick: array[0..255] of Word = (
    1328, 1328, 1328, 1328, 1328, 1328, 1328, 1328, 1329, 1329, 1329, 1329, 1329, 1329,
    1329, 1329, 1330, 1330, 1330, 1330, 1330, 1330, 1330, 1330, 1377, 1377, 1377, 1377,
    1377, 1377, 1377, 1377, 1379, 1379, 1379, 1379, 1379, 1379, 1379, 1379, 1381, 1381,
    1381, 1381, 1381, 1381, 1381, 1381, 1385, 1385, 1385, 1385, 1385, 1385, 1385, 1385,
    1391, 1391, 1391, 1391, 1391, 1391, 1391, 1391, 1395, 1395, 1395, 1395, 1395, 1395,
    1395, 1395, 1396, 1396, 1396, 1396, 1396, 1396, 1396, 1396, 1568, 1568, 1568, 1568,
    1573, 1573, 1573, 1573, 1581, 1581, 1581, 1581, 1582, 1582, 1582, 1582, 1583, 1583,
    1583, 1583, 1587, 1587, 1587, 1587, 1588, 1588, 1588, 1588, 1589, 1589, 1589, 1589,
    1590, 1590, 1590, 1590, 1591, 1591, 1591, 1591, 1592, 1592, 1592, 1592, 1593, 1593,
    1593, 1593, 1597, 1597, 1597, 1597, 1601, 1601, 1601, 1601, 1631, 1631, 1631, 1631,
    1634, 1634, 1634, 1634, 1636, 1636, 1636, 1636, 1638, 1638, 1638, 1638, 1639, 1639,
    1639, 1639, 1640, 1640, 1640, 1640, 1644, 1644, 1644, 1644, 1645, 1645, 1645, 1645,
    1646, 1646, 1646, 1646, 1648, 1648, 1648, 1648, 1650, 1650, 1650, 1650, 1653, 1653,
    1653, 1653, 1850, 1850, 1858, 1858, 1859, 1859, 1860, 1860, 1861, 1861, 1862, 1862,
    1863, 1863, 1864, 1864, 1865, 1865, 1866, 1866, 1867, 1867, 1868, 1868, 1869, 1869,
    1870, 1870, 1871, 1871, 1872, 1872, 1873, 1873, 1874, 1874, 1875, 1875, 1876, 1876,
    1877, 1877, 1878, 1878, 1879, 1879, 1881, 1881, 1898, 1898, 1899, 1899, 1905, 1905,
    1910, 1910, 1911, 1911, 1912, 1912, 1913, 1913, 1914, 1914, 2086, 2090, 2092, 2107,
    2136, 2138,    0,    0
  );

{ how many bytes S takes in the code }
function HuffmanSize(const S: string): Int64;
  ensures Result >= 0;
  modifies nothing;
var
  i: Integer;
begin
  Result := 7;
  for i := 1 to Length(S) do
  begin
    invariant (Result >= 7) and (Result <= 7 + (Int64(i) - 1) * 255);
    Result := Result + HuffLen[Ord(S[i])];
  end;
  Result := Result div 8;
end;

procedure HuffmanAdd(var B: THttp2Buffer; const S: string);
var
  i, have, c: Integer;
  acc: QWord;
begin
  acc := 0;                    { its low `have` bits are to be written }
  have := 0;
  for i := 1 to Length(S) do
  begin
    c := Ord(S[i]);
    acc := (acc shl HuffLen[c]) or HuffCode[c];
    have := have + HuffLen[c];
    while have >= 8 do
    begin
      have := have - 8;
      B.AddByte(Integer((acc shr have) and 255));
    end;
    acc := acc and ((QWord(1) shl have) - 1);
  end;
  if have > 0 then             { padded with ones, the start of EOS }
    B.AddByte(Integer(((acc shl (8 - have)) or ((QWord(1) shl (8 - have)) - 1)) and 255));
end;

function HpackHuffmanEncode(const S: string): string;
var
  b: THttp2Buffer;
begin
  b.Clear;
  HuffmanAdd(b, S);
  Result := b.Take;
end;

function HpackHuffmanDecode(const S: string; From, Len: Integer; out R: string): Boolean;
  modifies nothing;
var
  p, stop, have, n, q, bits, at: Integer;
  acc: QWord;                  { its low `have` bits are not decoded yet }
  window: Cardinal;            { the next 32 bits, ones past the end }
begin
  Result := false;
  R := '';
  if (Len < 0) or (From < 1) or (From - 1 > Length(S) - Len) then
    exit;
  if Len = 0 then
    exit(true);
  { (no code has fewer than 5 bits) }
  if Len > MaxInt div 8 then
    exit;
  SetLength(R, Len * 8 div 5);
  n := 0;
  p := From;
  stop := From + Len;
  acc := 0;
  have := 0;
  while true do
  begin
    while (have < 32) and (p < stop) do
    begin
      acc := (acc shl 8) or Ord(S[p]);
      have := have + 8;
      p := p + 1;
    end;
    if have = 0 then
      break;
    if have >= 32 then
      window := Cardinal((acc shr (have - 32)) and $FFFFFFFF)
    else
      window := Cardinal(((acc shl (32 - have)) or ((QWord(1) shl (32 - have)) - 1)) and $FFFFFFFF);
    q := Quick[window shr 24];
    if q <> 0 then
    begin
      bits := q shr 8;
      at := q and 255;
    end
    else
    begin
      bits := 9;
      while (bits < MaxCode) and
            (Int64(window shr (32 - bits)) - FirstCode[bits] >= CodeCount[bits]) do
        bits := bits + 1;
      { (the code is complete: at MaxCode, what is left is one of its codes) }
      at := HuffSym[SymStart[bits] + Integer(Int64(window shr (32 - bits)) - FirstCode[bits])];
    end;
    if bits > have then
    begin
      { the end: at most 7 bits of padding, all ones }
      if (have > 7) or (acc <> (QWord(1) shl have) - 1) then
      begin
        R := '';
        exit;
      end;
      break;
    end;
    if at = Eos then
    begin
      R := '';
      exit;
    end;
    n := n + 1;
    R[n] := Chr(at);
    have := have - bits;
    acc := acc and ((QWord(1) shl have) - 1);
  end;
  SetLength(R, n);
  Result := true;
end;

{ ---- the encoder ---- }

constructor THpackEncoder.Create;
begin
  inherited Create;
  FTable := THpackTable.Create(HpackDefaultTableSize);
  FPendingSize := HpackDefaultTableSize;
end;

destructor THpackEncoder.Destroy;
begin
  FTable.Free;
  inherited Destroy;
end;

procedure THpackEncoder.SetPeerTableSize(N: Int64);
var
  size: Integer;
begin
  if N > HpackDefaultTableSize then
    size := HpackDefaultTableSize
  else if N < 0 then
    size := 0
  else
    size := Integer(N);
  if size = FPendingSize then
    exit;
  { the smallest size since the last block is announced too: the peer has
    thrown entries away at it (RFC 7541, 4.2) }
  if not FPending or (size < FPendingLow) then
    FPendingLow := size;
  FPending := true;
  FPendingSize := size;
end;

procedure AddString(var B: THttp2Buffer; const S: string);
var
  n: Int64;
begin
  n := HuffmanSize(S);
  if n < Length(S) then
  begin
    HpackWriteInt(B, $80, 7, Integer(n));
    HuffmanAdd(B, S);
  end
  else
  begin
    HpackWriteInt(B, 0, 7, Length(S));
    B.Add(S);
  end;
end;

{ a header that must not be guessed from the size of later blocks: a short
  cookie can be }
function IsSecret(const H: THttp2Header): Boolean;
begin
  Result := H.Sensitive or (H.Name = 'authorization') or
            (H.Name = 'proxy-authorization') or
            ((H.Name = 'cookie') and (Length(H.Value) < 20));
end;

{ a value that is seldom the same twice: it would push others out }
function Changes(const Name: string): Boolean;
begin
  case Name of
    'content-length', 'content-range', 'etag', 'if-modified-since',
    'if-none-match', 'last-modified', 'location', 'set-cookie', 'age',
    'grpc-timeout': Result := true;
  else
    Result := false;
  end;
end;

function THpackEncoder.Encode(const Headers: array of THttp2Header): string;
var
  b: THttp2Buffer;
  i, at, dyn: Integer;
  exact, dynExact: Boolean;
begin
  b.Clear;
  if FPending then
  begin
    if FPendingLow < FPendingSize then
      HpackWriteInt(b, $20, 5, FPendingLow);
    HpackWriteInt(b, $20, 5, FPendingSize);
    FTable.SetMaxSize(FPendingLow);
    FTable.SetMaxSize(FPendingSize);
    FPending := false;
  end;
  for i := 0 to High(Headers) do
  begin
    at := FindStatic(Headers[i].Name, Headers[i].Value, exact);
    if not exact then
    begin
      dyn := FTable.Find(Headers[i].Name, Headers[i].Value, dynExact);
      if dynExact or ((at = 0) and (dyn > 0)) then
      begin
        at := StaticCount + dyn;
        exact := dynExact;
      end;
    end;
    if IsSecret(Headers[i]) then
      HpackWriteInt(b, $10, 4, at)
    else if exact then
    begin
      HpackWriteInt(b, $80, 7, at);
      continue;
    end
    else if Changes(Headers[i].Name) or
            (Int64(Length(Headers[i].Name)) + Length(Headers[i].Value) + EntryOverhead >
             FTable.MaxSize div 2) then
      HpackWriteInt(b, 0, 4, at)
    else
    begin
      HpackWriteInt(b, $40, 6, at);
      FTable.Add(Headers[i].Name, Headers[i].Value);
    end;
    if at = 0 then
      AddString(b, Headers[i].Name);
    AddString(b, Headers[i].Value);
  end;
  Result := b.Take;
end;

{ ---- the decoder ---- }

constructor THpackDecoder.Create(AMaxListSize: Integer);
begin
  inherited Create;
  FLimit := HpackDefaultTableSize;
  FTable := THpackTable.Create(FLimit);
  MaxListSize := AMaxListSize;
end;

destructor THpackDecoder.Destroy;
begin
  FTable.Free;
  inherited Destroy;
end;

procedure THpackDecoder.SetTableSize(N: Integer);
begin
  if N < 0 then
    N := 0;
  FLimit := N;
  FMustShrink := FTable.MaxSize > N;
end;

function THpackDecoder.Bad(const Why: string): THpackResult;
begin
  FError := Why;
  Result := hrBad;
end;

{ a string literal at S[P]; P moves past it }
function ReadString(const S: string; var P: Integer; out R: string): Boolean;
  requires (P >= 1) and (Length(S) < MaxInt);
  ensures P >= old(P);
  ensures Result implies ((P > old(P)) and (P <= Length(S) + 1));
  modifies nothing;
var
  huffman: Boolean;
  n, next: Integer;
begin
  Result := false;
  R := '';
  if P > Length(S) then
    exit;
  huffman := Ord(S[P]) >= $80;
  if not HpackReadInt(S, P, 7, n) then
    exit;
  if n > Length(S) - P + 1 then
    exit;
  next := P + n;
  if huffman then
  begin
    if not HpackHuffmanDecode(S, P, n, R) then
      exit;
  end
  else
    R := Copy(S, P, n);
  P := next;
  Result := true;
end;

function THpackDecoder.Decode(const Block: string; out Headers: THttp2Headers): THpackResult;
var
  p, b, idx, n: Integer;
  total: Int64;
  name, value: string;
  started, keep, never: Boolean;
begin
  Headers := nil;
  FError := '';
  p := 1;
  n := 0;
  total := 0;
  started := false;
  while p <= Length(Block) do
  begin
    b := Ord(Block[p]);
    if (b and $E0) = $20 then
    begin
      { a new size for the table: only before the first header }
      if started then
        exit(Bad('a table size update after a header'));
      if not HpackReadInt(Block, p, 5, idx) then
        exit(Bad('an integer that does not end'));
      if idx > FLimit then
        exit(Bad('a table size over the limit'));
      FTable.SetMaxSize(idx);
      FMustShrink := false;
      continue;
    end;
    if FMustShrink then
      exit(Bad('no table size update after a smaller limit'));
    started := true;
    keep := false;
    never := false;
    if b >= $80 then
    begin
      if not HpackReadInt(Block, p, 7, idx) then
        exit(Bad('an integer that does not end'));
      if idx = 0 then
        exit(Bad('index 0'));
    end
    else if b >= $40 then
    begin
      keep := true;
      if not HpackReadInt(Block, p, 6, idx) then
        exit(Bad('an integer that does not end'));
    end
    else
    begin
      never := (b and $10) <> 0;
      if not HpackReadInt(Block, p, 4, idx) then
        exit(Bad('an integer that does not end'));
    end;
    if idx = 0 then
    begin
      if not ReadString(Block, p, name) then
        exit(Bad('a name that is not a valid string'));
    end
    else if idx <= StaticCount then
    begin
      name := StaticTable[idx].Name;
      value := StaticTable[idx].Value;
    end
    else if not FTable.Get(idx - StaticCount, name, value) then
      exit(Bad('an index past the end of the table'));
    if b < $80 then
    begin
      if not ReadString(Block, p, value) then
        exit(Bad('a value that is not a valid string'));
      if keep then
        FTable.Add(name, value);
    end;
    { (a byte can name a header of 4 KB: past the limit nothing is kept) }
    total := total + Length(name) + Length(value) + EntryOverhead;
    if total <= MaxListSize then
    begin
      if n = Length(Headers) then
        SetLength(Headers, n * 2 + 8);
      Headers[n].Name := name;
      Headers[n].Value := value;
      Headers[n].Sensitive := never;
      n := n + 1;
    end;
  end;
  if total > MaxListSize then
  begin
    Headers := nil;
    FError := 'a header list over the limit';
    exit(hrTooLarge);
  end;
  SetLength(Headers, n);
  Result := hrOk;
end;

{$ENDIF}
end.
