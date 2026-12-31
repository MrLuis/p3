{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* protobuf - the wire format of Protocol Buffers (protobuf.dev, "Encoding").
  Needs --mode=objfpc. No sockets and no .proto files here: this unit turns
  fields into bytes and back.

  A message is a class of yours that says how its fields are written and
  read. The numbers and the types are those of its .proto file:

    message Person { string name = 1; int32 id = 2; Person boss = 3;
                     repeated int32 scores = 4; }

    type
      TPerson = class(TProtoMessage)
        Name: string;
        Id: Integer;
        Boss: TPerson owned;               // nil: not there
        Scores: array of Integer;
        procedure WriteTo(W: TProtoWriter); override;
        procedure MergeFrom(R: TProtoReader); override;
        procedure Clear; override;
      end;

    procedure TPerson.WriteTo(W: TProtoWriter);
    begin
      if Name <> '' then W.WriteString(1, Name);   // proto3: not if default
      if Id <> 0 then W.WriteInt32(2, Id);
      W.WriteMessage(3, Boss);                     // nothing if nil
      if Length(Scores) > 0 then
      begin
        W.Open(4);                                 // a packed field
        for var S in Scores do W.AddInt64(S);
        W.Close;
      end;
      W.Add(UnknownFields);
    end;

    procedure TPerson.MergeFrom(R: TProtoReader);
    begin
      while R.Next do
        case R.Field of
          1: Name := R.AsString;
          2: Id := R.AsInt32;
          3: begin
               if Boss = nil then Boss := TPerson.Create;
               R.ReadMessage(Boss);
             end;
          4: begin                                 // packed or not
               var N := Length(Scores);
               SetLength(Scores, N + R.ItemCount(pwVarint));
               while R.NextItem do
               begin
                 Scores[N] := R.AsInt32;
                 Inc(N);
               end;
             end;
        else
          KeepUnknown(R);
        end;
    end;

    procedure TPerson.Clear;
    begin
      inherited Clear;
      Name := ''; Id := 0; Boss := nil; Scores := nil;
    end;

    Bytes := P.ToBytes;     Q.FromBytes(Bytes);

  Reading. Next moves to the next field of the message, false at its end;
  a value that is not read is passed over. Field is its number, Wire how it
  is encoded and Tag both. The AsXxx functions read the value, once, as the
  type of that name in a .proto file (an enum is AsInt32: a value that is
  not known is kept). One that is not encoded as its type is raises
  EProtoError; protoc's own readers take such a field for an unknown one, and
  so does  case R.Tag of  with labels such as  2 shl 3 or pwVarint.

  A repeated number may come packed (all in one field) or not, whatever the
  .proto file says: NextItem goes over the values of either, and ItemCount
  tells how many are in this field. Repeated strings and messages come one
  in a field: no NextItem for those.

  Input is not trusted: everything that is not a valid message raises
  EProtoError, and so do more bytes than MaxSize (64 MB if not said) and
  messages nested deeper than MaxDepth (100, as in other implementations).
  A varint of more than 64 bits is an error too, as in Go; Google's C++
  drops the bits that are too many.
  After an error the reader is of no more use, and a message that was being
  read has some of its fields.

  Groups (proto2) are passed over, or kept as unknown fields, not read. *)
unit protobuf;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses protobuf_needs_mode_objfpc;
{$ELSE}

uses sysutils, json;

const
  { how a value is encoded: the low three bits of a tag }
  pwVarint = 0;       { int32, int64, uint32, uint64, sint32, sint64, bool, enum }
  pwFixed64 = 1;      { fixed64, sfixed64, double }
  pwBytes = 2;        { string, bytes, a message, a packed field }
  pwStartGroup = 3;
  pwEndGroup = 4;
  pwFixed32 = 5;      { fixed32, sfixed32, float }

  ProtoMaxField = 536870911;       { the largest field number, 2^29 - 1 }
  ProtoDefaultMaxSize = 67108864;  { 64 MB }
  ProtoDefaultMaxDepth = 100;

type
  EProtoError = class(Exception);

  TProtoMessage = class;

  { Bytes of a message, field after field. The WriteXxx write a whole field;
    the AddXxx a value without its tag, for packed fields between Open and
    Close. Nothing is left out for being the default: that is the caller's
    decision. }
  TProtoWriter = class
  private
    FData: string;
    FLen: Integer;
    FOpen: array of Integer;     { per Open: where its length goes }
    FDepth: Integer;
    function Sound: Boolean;
    procedure AddByte(B: Integer);
  public
    { a field's tag; EProtoError if there can be no field F }
    procedure AddTag(F, Wire: Integer);
    procedure AddVarint(V: QWord);     { uint32, uint64, bool (0 or 1) }
    procedure AddInt64(V: Int64);      { int32, int64, enum }
    procedure AddSInt64(V: Int64);     { sint32, sint64 }
    procedure AddFixed32(V: Cardinal);
    procedure AddFixed64(V: QWord);
    procedure AddSFixed32(V: Integer);
    procedure AddSFixed64(V: Int64);
    procedure AddFloat(V: Single);
    procedure AddDouble(V: Double);
    { bytes that are encoded already: whole fields, such as UnknownFields }
    procedure Add(const Encoded: string);

    { Field F with all that is written until Close: a packed field (AddXxx)
      or a message (WriteXxx). They nest. }
    procedure Open(F: Integer);
    procedure Close;

    procedure WriteInt32(F: Integer; V: Integer);
    procedure WriteInt64(F: Integer; V: Int64);
    procedure WriteUInt32(F: Integer; V: Cardinal);
    procedure WriteUInt64(F: Integer; V: QWord);
    procedure WriteSInt32(F: Integer; V: Integer);
    procedure WriteSInt64(F: Integer; V: Int64);
    procedure WriteBool(F: Integer; V: Boolean);
    procedure WriteFixed32(F: Integer; V: Cardinal);
    procedure WriteFixed64(F: Integer; V: QWord);
    procedure WriteSFixed32(F: Integer; V: Integer);
    procedure WriteSFixed64(F: Integer; V: Int64);
    procedure WriteFloat(F: Integer; V: Single);
    procedure WriteDouble(F: Integer; V: Double);
    { EProtoError if V is not valid UTF-8, which no reader would take }
    procedure WriteString(F: Integer; const V: string);
    procedure WriteBytes(F: Integer; const V: string);
    { nothing if M is nil }
    procedure WriteMessage(F: Integer; M: TProtoMessage);

    { what was written so far; EProtoError if an Open has no Close }
    function Bytes: string;
    procedure Clear;
    property Count: Integer read FLen;
  end;

  TProtoReader = class
  private
    FData: string;
    FPos: Integer;               { how many bytes of FData were read }
    FLimit: Integer;             { where the message ends }
    FStop: Integer;              { where the values of this field end, at most }
    FStart: Integer;             { where the field starts: its tag }
    FField, FWire: Integer;
    FState: Integer;             { of the field's value: psNone, ... }
    FOffered: Boolean;           { NextItem said there is an item: not read yet }
    FLimits: array of Integer;   { the messages this one is in }
    FDepth, FMaxDepth: Integer;
    function Sound: Boolean;
    procedure Fail(const Why: string);
    procedure NoWire(W: Integer);
    procedure OtherWire(W: Integer);
    procedure ReadTag(Stop: Integer; out F, W: Integer);
    function ReadVarint(Stop: Integer): QWord;
    function ReadLength(Stop: Integer): Integer;
    function ReadLittle(Stop, N: Integer): QWord;
    procedure SkipBytes(Stop, N: Integer);
    procedure SkipValue(F, W, Depth: Integer);
    procedure FinishField;
    procedure Use(W: Integer);
    function Varint: QWord;
    function GetTag: Cardinal;
  public
    constructor Create(const Data: string; MaxSize: Integer = ProtoDefaultMaxSize);
    { the message in Data[Start + 1 .. Start + Len] }
    constructor CreateRange(const Data: string; Start, Len: Integer;
                            MaxSize: Integer = ProtoDefaultMaxSize);
    function Next: Boolean;
    property Field: Integer read FField;
    property Wire: Integer read FWire;
    property Tag: Cardinal read GetTag;    { Field shl 3 or Wire }

    function AsInt32: Integer;             { also an enum }
    function AsInt64: Int64;
    function AsUInt32: Cardinal;
    function AsUInt64: QWord;
    function AsSInt32: Integer;
    function AsSInt64: Int64;
    function AsBool: Boolean;
    function AsFixed32: Cardinal;
    function AsFixed64: QWord;
    function AsSFixed32: Integer;
    function AsSFixed64: Int64;
    function AsFloat: Single;
    function AsDouble: Double;
    function AsString: string;             { checked to be UTF-8 }
    function AsBytes: string;

    { the values of a repeated number: true for each, which then has to be
      read }
    function NextItem: Boolean;
    { how many there are in this field, before the first NextItem. ItemWire:
      how the type is encoded (pwVarint, pwFixed32 or pwFixed64) }
    function ItemCount(ItemWire: Integer): Integer;

    { the field is a message: merges it into M }
    procedure ReadMessage(M: TProtoMessage);
    { the same by hand: after Enter, Next gives the fields of that message;
      Leave goes back to the one it is in, after this field }
    procedure Enter;
    procedure Leave;

    { the whole field as it is encoded, with its tag }
    function RawField: string;

    property Depth: Integer read FDepth;
    property MaxDepth: Integer read FMaxDepth write FMaxDepth;
    { how many bytes of Data were read }
    property Position: Integer read FPos;
  end;

  { The base of messages. A descendant writes its fields in WriteTo, reads
    them in MergeFrom (as protobuf merges: a number or a string replaces the
    one there was, a repeated field grows, a message is merged), and calls
    inherited in Clear. }
  TProtoMessage = class
  private
    FUnknown: string;
  protected
    { keeps R's field, to be written again }
    procedure KeepUnknown(R: TProtoReader);
  public
    { its full name in the .proto file ('shop.Order'); '' if it has none }
    class function ProtoName: string; virtual;
    procedure WriteTo(W: TProtoWriter); virtual; abstract;
    procedure MergeFrom(R: TProtoReader); virtual; abstract;
    procedure Clear; virtual;
    function ToBytes: string;
    { the message in S, and nothing of what was there before }
    procedure FromBytes(const S: string; MaxSize: Integer = ProtoDefaultMaxSize);
    procedure MergeBytes(const S: string; MaxSize: Integer = ProtoDefaultMaxSize);
    { fields this program does not know, as they came }
    property UnknownFields: string read FUnknown write FUnknown;
  end;

{ V is 0.0 and not -0.0: the default, which proto3 does not write }
function ProtoFloatIsZero(V: Single): Boolean;
{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

type
  { the bits of a float (there is DoubleToBits, but not one for Single) }
  TSingleBits = record
    case Boolean of
      false: (Value: Single);
      true: (Bits: Cardinal);
  end;

const
  { TProtoReader.FState }
  psNone = 0;       { no value, or it was read }
  psValue = 1;      { a value to read }
  psItems = 2;      { inside a packed field }

type
  TVarintEnd = (veOk, veShort, veLong);

{ The varint after the first P bytes of S, of which Stop may be read; P moves
  past it. veShort: it does not end before Stop; veLong: it does not fit in
  64 bits. }
function VarintAt(const S: string; var P: Integer; Stop: Integer; out V: QWord): TVarintEnd;
  requires (P >= 0) and (P <= Stop) and (Stop <= Length(S));
  ensures (P >= old(P)) and (P <= Stop);
  ensures (Result = veOk) implies (P > old(P));
  modifies nothing;
var
  b, k: Integer;
begin
  V := 0;
  for k := 0 to 9 do
  begin
    invariant (P >= old(P)) and (P <= Stop) and ((k > 0) implies (P > old(P)));
    if P >= Stop then
      exit(veShort);
    P := P + 1;
    b := Ord(S[P]);
    if (k = 9) and (b > 1) then
      exit(veLong);
    V := V or (QWord(b and 127) shl (7 * k));
    if b < 128 then
      exit(veOk);
  end;
  Result := veLong;
end;

function VarintSize(V: QWord): Integer;
  ensures (Result >= 1) and (Result <= 10);
  modifies nothing;
begin
  Result := 1;
  while (V >= 128) and (Result < 10) do
  begin
    invariant (Result >= 1) and (Result <= 10);
    decreases 10 - Result;
    V := V shr 7;
    Result := Result + 1;
  end;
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

{ ---- writing ---- }

{ what every method keeps (for the contracts) }
function TProtoWriter.Sound: Boolean;
begin
  Sound := (FLen >= 0) and (FLen <= Length(FData)) and
           (FDepth >= 0) and (FDepth <= Length(FOpen));
end;

procedure TProtoWriter.AddByte(B: Integer);
  requires Sound and (B >= 0) and (B <= 255);
  ensures Sound;
  modifies FData, FLen;
begin
  if FLen >= Length(FData) then
    GrowTo(FData, FLen, 1);
  FLen := FLen + 1;
  FData[FLen] := Chr(B);
end;

procedure TProtoWriter.AddVarint(V: QWord);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  while V >= 128 do
  begin
    invariant Sound;
    decreases V shr 2;    { (run, a measure is an Int64 below its highest) }
    AddByte(Integer(V and 127) + 128);
    V := V shr 7;
  end;
  AddByte(Integer(V and 127));
end;

{ (apart: a routine that joins strings costs more, also when it does not) }
procedure NoField(F: Integer);
  ensures False;
  modifies nothing;
begin
  raise EProtoError.Create('protobuf: there is no field ' + IntToStr(F));
end;

procedure TProtoWriter.AddTag(F, Wire: Integer);
  requires Sound and (Wire >= 0) and (Wire <= 5);
  ensures Sound;
  modifies FData, FLen;
begin
  if (F < 1) or (F > ProtoMaxField) then
    NoField(F);
  AddVarint(QWord(F) * 8 + QWord(Wire));
end;

procedure TProtoWriter.AddInt64(V: Int64);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddVarint(QWord(V));
end;

procedure TProtoWriter.AddSInt64(V: Int64);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  { zigzag: 0, -1, 1, -2, ... are 0, 1, 2, 3, ... }
  if V < 0 then
    AddVarint(not (QWord(V) shl 1))
  else
    AddVarint(QWord(V) shl 1);
end;

procedure TProtoWriter.AddFixed32(V: Cardinal);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
var
  k: Integer;
begin
  GrowTo(FData, FLen, 4);
  for k := 0 to 3 do
    FData[FLen + 1 + k] := Chr((V shr (8 * k)) and 255);
  FLen := FLen + 4;
end;

procedure TProtoWriter.AddFixed64(V: QWord);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
var
  k: Integer;
begin
  GrowTo(FData, FLen, 8);
  for k := 0 to 7 do
    FData[FLen + 1 + k] := Chr((V shr (8 * k)) and 255);
  FLen := FLen + 8;
end;

procedure TProtoWriter.AddSFixed32(V: Integer);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddFixed32(Cardinal(V));
end;

procedure TProtoWriter.AddSFixed64(V: Int64);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddFixed64(QWord(V));
end;

procedure TProtoWriter.AddFloat(V: Single);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
var
  b: TSingleBits;
begin
  b.Value := V;
  AddFixed32(b.Bits);
end;

procedure TProtoWriter.AddDouble(V: Double);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddFixed64(DoubleToBits(V));
end;

procedure TProtoWriter.Add(const Encoded: string);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
var
  n: Integer;
begin
  n := Length(Encoded);
  if n = 0 then
    exit;
  GrowTo(FData, FLen, n);
  Move(Encoded[1], FData[FLen + 1], n);
  FLen := FLen + n;
end;

procedure TProtoWriter.Open(F: Integer);
begin
  AddTag(F, pwBytes);
  if FDepth >= Length(FOpen) then
    SetLength(FOpen, FDepth * 2 + 8);
  FOpen[FDepth] := FLen;
  FDepth := FDepth + 1;
  AddByte(0);          { the length: one byte is enough for most }
end;

procedure TProtoWriter.Close;
var
  at, n, more: Integer;
  v: QWord;
begin
  if FDepth = 0 then
    raise EProtoError.Create('protobuf: Close without an Open');
  FDepth := FDepth - 1;
  at := FOpen[FDepth];
  n := FLen - at - 1;
  more := VarintSize(QWord(n)) - 1;
  if more > 0 then
  begin
    GrowTo(FData, FLen, more);
    Move(FData[at + 2], FData[at + 2 + more], n);
    FLen := FLen + more;
  end;
  v := QWord(n);
  while v >= 128 do
  begin
    at := at + 1;
    FData[at] := Chr(Integer(v and 127) + 128);
    v := v shr 7;
  end;
  FData[at + 1] := Chr(Integer(v and 127));
end;

procedure TProtoWriter.WriteInt32(F: Integer; V: Integer);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwVarint);
  AddInt64(V);
end;

procedure TProtoWriter.WriteInt64(F: Integer; V: Int64);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwVarint);
  AddInt64(V);
end;

procedure TProtoWriter.WriteUInt32(F: Integer; V: Cardinal);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwVarint);
  AddVarint(V);
end;

procedure TProtoWriter.WriteUInt64(F: Integer; V: QWord);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwVarint);
  AddVarint(V);
end;

procedure TProtoWriter.WriteSInt32(F: Integer; V: Integer);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwVarint);
  AddSInt64(V);
end;

procedure TProtoWriter.WriteSInt64(F: Integer; V: Int64);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwVarint);
  AddSInt64(V);
end;

procedure TProtoWriter.WriteBool(F: Integer; V: Boolean);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwVarint);
  AddVarint(QWord(Ord(V)));
end;

procedure TProtoWriter.WriteFixed32(F: Integer; V: Cardinal);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwFixed32);
  AddFixed32(V);
end;

procedure TProtoWriter.WriteFixed64(F: Integer; V: QWord);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwFixed64);
  AddFixed64(V);
end;

procedure TProtoWriter.WriteSFixed32(F: Integer; V: Integer);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwFixed32);
  AddSFixed32(V);
end;

procedure TProtoWriter.WriteSFixed64(F: Integer; V: Int64);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwFixed64);
  AddSFixed64(V);
end;

procedure TProtoWriter.WriteFloat(F: Integer; V: Single);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwFixed32);
  AddFloat(V);
end;

procedure TProtoWriter.WriteDouble(F: Integer; V: Double);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwFixed64);
  AddDouble(V);
end;

procedure TProtoWriter.WriteString(F: Integer; const V: string);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  if not JsonValidUtf8(V) then
    raise EProtoError.Create('protobuf: field ' + IntToStr(F) + ': the string is not valid UTF-8');
  WriteBytes(F, V);
end;

procedure TProtoWriter.WriteBytes(F: Integer; const V: string);
  requires Sound;
  ensures Sound;
  modifies FData, FLen;
begin
  AddTag(F, pwBytes);
  AddVarint(QWord(Length(V)));
  Add(V);
end;

procedure TProtoWriter.WriteMessage(F: Integer; M: TProtoMessage);
begin
  if M = nil then
    exit;
  Open(F);
  M.WriteTo(Self);
  Close;
end;

function TProtoWriter.Bytes: string;
  requires Sound;
  modifies nothing;
begin
  if FDepth > 0 then
    raise EProtoError.Create('protobuf: an Open without its Close');
  Result := Copy(FData, 1, FLen);
end;

procedure TProtoWriter.Clear;
  ensures Sound;
begin
  FLen := 0;
  FDepth := 0;
end;

{ ---- reading ---- }

{ what every method keeps (for the contracts) }
function TProtoReader.Sound: Boolean;
begin
  Sound := (FStart >= 0) and (FStart <= FPos) and (FPos <= FStop) and
           (FStop <= FLimit) and (FLimit <= Length(FData)) and
           (Length(FData) < MaxInt) and
           ((FState = psItems) or (FStop = FLimit)) and
           (FDepth >= 0) and (FDepth <= Length(FLimits));
end;

constructor TProtoReader.Create(const Data: string; MaxSize: Integer);
begin
  CreateRange(Data, 0, Length(Data), MaxSize);
end;

constructor TProtoReader.CreateRange(const Data: string; Start, Len: Integer;
                                     MaxSize: Integer);
begin
  if (Start < 0) or (Len < 0) or (Start > Length(Data)) or
     (Len > Length(Data) - Start) then
    raise EProtoError.Create('protobuf: the range is not inside the data');
  if (Len > MaxSize) or (Length(Data) = MaxInt) then      { (FPos + 1 is a number) }
    raise EProtoError.Create('protobuf: a message of ' + IntToStr(Len) +
                             ' bytes, more than the ' + IntToStr(MaxSize) + ' allowed');
  FData := Data;
  FPos := Start;
  FStart := Start;
  FLimit := Start + Len;
  FStop := FLimit;
  FMaxDepth := ProtoDefaultMaxDepth;
end;

procedure TProtoReader.Fail(const Why: string);
  ensures False;   { (it always raises) }
  modifies nothing;
var
  where: string;
begin
  where := '';
  if FField > 0 then
    where := 'field ' + IntToStr(FField) + ': ';
  raise EProtoError.Create('protobuf: ' + where + Why + ' (at byte ' + IntToStr(FPos) + ')');
end;

function WireName(W: Integer): string;
  modifies nothing;
begin
  case W of
    pwVarint: Result := 'a varint';
    pwFixed64: Result := '64 bits';
    pwBytes: Result := 'bytes';
    pwFixed32: Result := '32 bits';
  else
    Result := 'a group';
  end;
end;

{ (apart, as NoField is) }
procedure TProtoReader.NoWire(W: Integer);
  ensures False;
  modifies nothing;
begin
  Fail('wire type ' + IntToStr(W) + ', which does not exist');
end;

procedure TProtoReader.OtherWire(W: Integer);
  ensures False;
  modifies nothing;
begin
  Fail('expected ' + WireName(W) + ', found ' + WireName(FWire));
end;

function TProtoReader.ReadVarint(Stop: Integer): QWord;
  requires (FPos >= 0) and (FPos <= Stop) and (Stop <= Length(FData)) and (Length(FData) < MaxInt);
  ensures (FPos > old(FPos)) and (FPos <= Stop);
  modifies FPos;
begin
  { most have one byte }
  if FPos < Stop then
  begin
    Result := Ord(FData[FPos + 1]);
    if Result < 128 then
    begin
      FPos := FPos + 1;
      exit;
    end;
  end;
  case VarintAt(FData, FPos, Stop, Result) of
    veShort: Fail('the data ends inside a number');
    veLong: Fail('a number of more than 64 bits');
  end;
end;

procedure TProtoReader.ReadTag(Stop: Integer; out F, W: Integer);
  requires (FPos >= 0) and (FPos <= Stop) and (Stop <= Length(FData)) and (Length(FData) < MaxInt);
  ensures (FPos > old(FPos)) and (FPos <= Stop);
  ensures (F >= 1) and (F <= ProtoMaxField) and (W >= 0) and (W <= 5);
  modifies FPos;
var
  start: Integer;
  v: QWord;
begin
  start := FPos;
  v := ReadVarint(Stop);
  if (v > $FFFFFFFF) or (FPos - start > 5) then
    Fail('a tag that is too large');
  F := Integer(v shr 3);
  W := Integer(v and 7);
  if F = 0 then
    Fail('field number 0');
  if W > pwFixed32 then
    NoWire(W);
end;

{ the length of a string, a message, ...: that many bytes are there }
function TProtoReader.ReadLength(Stop: Integer): Integer;
  requires (FPos >= 0) and (FPos <= Stop) and (Stop <= Length(FData)) and (Length(FData) < MaxInt);
  ensures (FPos > old(FPos)) and (FPos <= Stop);
  ensures (Result >= 0) and (Result <= Stop - FPos);
  modifies FPos;
var
  v: QWord;
begin
  v := ReadVarint(Stop);
  if v > QWord(Stop - FPos) then
    Fail('a length past the end of the data');
  Result := Integer(v);
end;

function TProtoReader.ReadLittle(Stop, N: Integer): QWord;
  requires (FPos >= 0) and (FPos <= Stop) and (Stop <= Length(FData)) and (Length(FData) < MaxInt) and (N >= 0) and (N <= 8);
  ensures FPos = old(FPos) + N;
  ensures FPos <= Stop;
  modifies FPos;
var
  k: Integer;
begin
  if N > Stop - FPos then
    Fail('the data ends inside a number');
  Result := 0;
  for k := 0 to N - 1 do
    Result := Result or (QWord(Ord(FData[FPos + 1 + k])) shl (8 * k));
  FPos := FPos + N;
end;

procedure TProtoReader.SkipBytes(Stop, N: Integer);
  requires (FPos >= 0) and (FPos <= Stop) and (Stop <= Length(FData)) and (Length(FData) < MaxInt) and (N >= 0);
  ensures FPos = old(FPos) + N;
  ensures FPos <= Stop;
  modifies FPos;
begin
  if N > Stop - FPos then
    Fail('the data ends inside a value');
  FPos := FPos + N;
end;

{ passes over the value of field F, whose tag was read. Depth: how deep the
  field is }
procedure TProtoReader.SkipValue(F, W, Depth: Integer);
  requires (FPos >= 0) and (FPos <= FLimit) and (FLimit <= Length(FData)) and
    (Length(FData) < MaxInt);
  ensures (FPos >= old(FPos)) and (FPos <= FLimit);
  modifies FPos;
var
  f2, w2: Integer;
begin
  case W of
    pwVarint: ReadVarint(FLimit);
    pwFixed64: SkipBytes(FLimit, 8);
    pwFixed32: SkipBytes(FLimit, 4);
    pwBytes: SkipBytes(FLimit, ReadLength(FLimit));
    pwStartGroup:
      begin
        if Depth >= FMaxDepth then
          Fail('messages nested too deep');
        repeat
          invariant (FPos >= old(FPos)) and (FPos <= FLimit);
          decreases FLimit - FPos;
          if FPos >= FLimit then
            Fail('a group that does not end');
          ReadTag(FLimit, f2, w2);
          if w2 <> pwEndGroup then
            SkipValue(f2, w2, Depth + 1)
          else if f2 <> F then
            Fail('a group that ends as another one');
        until w2 = pwEndGroup;
      end;
  else
    Fail('the end of a group that did not start');
  end;
end;

{ to the end of the current field, whatever was read of it }
procedure TProtoReader.FinishField;
  requires Sound;
  ensures Sound and (FStop = FLimit) and (FState = psNone);
  modifies FPos, FState, FStop;
begin
  if FState = psValue then
    SkipValue(FField, FWire, FDepth)
  else if FState = psItems then
    FPos := FStop;
  FState := psNone;
  FStop := FLimit;
end;

function TProtoReader.Next: Boolean;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FStop, FOffered, FField, FWire, FStart;
begin
  FinishField;
  FOffered := false;
  FField := 0;
  FWire := 0;
  FStart := FPos;
  if FPos >= FLimit then
    exit(false);
  ReadTag(FLimit, FField, FWire);
  if FWire = pwEndGroup then
    Fail('the end of a group that did not start');
  FState := psValue;
  Result := true;
end;

function TProtoReader.GetTag: Cardinal;
begin
  Result := Cardinal(FField) shl 3 or Cardinal(FWire);
end;

{ A value encoded as W is about to be read: there has to be one. }
procedure TProtoReader.Use(W: Integer);
  requires Sound and (W >= 0) and (W <= 5);
  ensures Sound and ((FState = psNone) or (FState = psItems));
  modifies FState, FOffered;
begin
  case FState of
    psValue:
      begin
        if FWire <> W then
          OtherWire(W);
        FState := psNone;
      end;
    psItems:
      if FPos >= FStop then
        Fail('no more values in it');
  else
    Fail('there is no value to read, or it was read before');
  end;
  FOffered := false;
end;

function TProtoReader.Varint: QWord;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Use(pwVarint);
  Result := ReadVarint(FStop);
end;

{ the numbers of 32 bits are the low half of what came, as in protoc's
  readers }
function TProtoReader.AsInt32: Integer;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := Integer(Cardinal(Varint and $FFFFFFFF));
end;

function TProtoReader.AsInt64: Int64;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := Int64(Varint);
end;

function TProtoReader.AsUInt32: Cardinal;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := Cardinal(Varint and $FFFFFFFF);
end;

function TProtoReader.AsUInt64: QWord;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := Varint;
end;

function TProtoReader.AsSInt32: Integer;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
var
  v: Cardinal;
begin
  v := Cardinal(Varint and $FFFFFFFF);
  if Odd(v) then
    Result := Integer(not (v shr 1))
  else
    Result := Integer(v shr 1);
end;

function TProtoReader.AsSInt64: Int64;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
var
  v: QWord;
begin
  v := Varint;
  if Odd(v) then
    Result := Int64(not (v shr 1))
  else
    Result := Int64(v shr 1);
end;

function TProtoReader.AsBool: Boolean;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := Varint <> 0;
end;

function TProtoReader.AsFixed32: Cardinal;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Use(pwFixed32);
  Result := Cardinal(ReadLittle(FStop, 4));
end;

function TProtoReader.AsFixed64: QWord;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Use(pwFixed64);
  Result := ReadLittle(FStop, 8);
end;

function TProtoReader.AsSFixed32: Integer;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := Integer(AsFixed32);
end;

function TProtoReader.AsSFixed64: Int64;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := Int64(AsFixed64);
end;

function TProtoReader.AsFloat: Single;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
var
  b: TSingleBits;
begin
  b.Bits := AsFixed32;
  Result := b.Value;
end;

function TProtoReader.AsDouble: Double;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := BitsToDouble(AsFixed64);
end;

function TProtoReader.AsBytes: string;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
var
  n: Integer;
begin
  if FState = psItems then
    Fail('a string or a message in a packed field');
  Use(pwBytes);
  n := ReadLength(FStop);
  Result := Copy(FData, FPos + 1, n);
  FPos := FPos + n;
end;

function TProtoReader.AsString: string;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  Result := AsBytes;
  if not JsonValidUtf8(Result) then
    Fail('the string is not valid UTF-8');
end;

function TProtoReader.NextItem: Boolean;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FStop, FOffered;
var
  n: Integer;
begin
  if FOffered then
    raise EProtoError.Create('protobuf: NextItem again, without reading the value');
  if (FState = psValue) and (FWire = pwBytes) then
  begin
    n := ReadLength(FLimit);
    FStop := FPos + n;
    FState := psItems;
  end;
  if FState = psItems then
    Result := FPos < FStop
  else
    Result := FState = psValue;
  FOffered := Result;
end;

function TProtoReader.ItemCount(ItemWire: Integer): Integer;
  requires Sound;
  ensures (Result >= 0) and (FPos = old(FPos));
  modifies FPos;
var
  p, n, i: Integer;
begin
  Result := 0;
  if FState <> psValue then
    exit;
  if FWire <> pwBytes then
    exit(1);
  p := FPos;
  n := ReadLength(FLimit);
  { (an array of that length has room for all of them: a number that does
    not end is an error here, not when it is read) }
  case ItemWire of
    pwVarint:
      begin
        for i := FPos + 1 to FPos + n do
        begin
          invariant (Result >= 0) and (Result < i - FPos);
          if Ord(FData[i]) < 128 then
            Result := Result + 1;
        end;
        if (n > 0) and (Ord(FData[FPos + n]) >= 128) then
          Fail('the data ends inside a number');
      end;
    pwFixed32, pwFixed64:
      begin
        if ItemWire = pwFixed32 then
          i := 4
        else
          i := 8;
        if n mod i <> 0 then
          Fail('the data ends inside a number');
        Result := n div i;
      end;
  else
    raise EProtoError.Create('protobuf: ItemCount is for numbers');
  end;
  FPos := p;
end;

procedure TProtoReader.Enter;
  requires Sound;
  ensures Sound;
var
  n: Integer;
begin
  if FState = psItems then
    Fail('a string or a message in a packed field');
  Use(pwBytes);
  if FDepth >= FMaxDepth then
    Fail('messages nested too deep');
  n := ReadLength(FLimit);
  if FDepth >= Length(FLimits) then
    SetLength(FLimits, FDepth * 2 + 8);
  FLimits[FDepth] := FLimit;
  FDepth := FDepth + 1;
  FLimit := FPos + n;
  FStop := FLimit;
end;

procedure TProtoReader.Leave;
  requires Sound;
begin
  if FDepth = 0 then
    raise EProtoError.Create('protobuf: Leave without an Enter');
  FPos := FLimit;
  FDepth := FDepth - 1;
  FLimit := FLimits[FDepth];
  FStop := FLimit;
  FState := psNone;
  FOffered := false;
  FField := 0;
  FWire := 0;
end;

procedure TProtoReader.ReadMessage(M: TProtoMessage);
begin
  Enter;
  M.MergeFrom(Self);
  Leave;
end;

function TProtoReader.RawField: string;
  requires Sound;
  ensures Sound;
  modifies FPos, FState, FOffered;
begin
  if FState <> psValue then
    Fail('there is no value to read, or it was read before');
  SkipValue(FField, FWire, FDepth);
  FState := psNone;
  FOffered := false;
  Result := Copy(FData, FStart + 1, FPos - FStart);
end;

{ ---- messages ---- }

function ProtoFloatIsZero(V: Single): Boolean;
var
  b: TSingleBits;
begin
  b.Value := V;
  Result := b.Bits = 0;
end;

class function TProtoMessage.ProtoName: string;
begin
  Result := '';
end;

procedure TProtoMessage.KeepUnknown(R: TProtoReader);
begin
  FUnknown := FUnknown + R.RawField;
end;

procedure TProtoMessage.Clear;
begin
  FUnknown := '';
end;

function TProtoMessage.ToBytes: string;
var
  w: TProtoWriter owned;
begin
  w := TProtoWriter.Create;
  WriteTo(w);
  Result := w.Bytes;
end;

procedure TProtoMessage.FromBytes(const S: string; MaxSize: Integer);
begin
  Clear;
  MergeBytes(S, MaxSize);
end;

procedure TProtoMessage.MergeBytes(const S: string; MaxSize: Integer);
var
  r: TProtoReader owned;
begin
  r := TProtoReader.Create(S, MaxSize);
  MergeFrom(r);
end;

{$ENDIF}

end.
