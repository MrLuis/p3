(* protobuf: the wire format. The examples of the encoding guide
   (protobuf.dev), written and read; every scalar type at its limits; a
   message with every kind of field, equal to what Google's library writes
   for it (python-protobuf 4.25.3); repeated numbers packed, not packed and
   mixed; merging; unknown fields and groups, passed over or kept; what is
   not a valid message, with its error; the limits; what the writer refuses;
   and random messages that come back the same, or changed, which are read or
   refused with EProtoError and nothing else.
   RUN: %p3 --mode=objfpc %s -o %t
   RUN: %t | diff - %S/protobuf-wire.expected
   RUN: %p3 --mode=objfpc -O2 --safe=verified --fcontracts %s -o %t.o2
   RUN: %t.o2 | diff - %S/protobuf-wire.expected
*)
{$H+}
program protobuf_wire;
uses sysutils, protobuf;

(* the .proto of TAll:

    message All {
      int32 i32 = 1;    int64 i64 = 2;    uint32 u32 = 3;   uint64 u64 = 4;
      sint32 s32 = 5;   sint64 s64 = 6;   fixed32 f32 = 7;  fixed64 f64 = 8;
      sfixed32 g32 = 9; sfixed64 g64 = 10; float fl = 11;   double db = 12;
      bool b = 13;      string s = 14;    bytes raw = 15;   All child = 16;
      repeated int32 nums = 17;           repeated string names = 18;
      repeated All kids = 19;             repeated double reals = 20;
      repeated sint64 zigs = 536870911;
    } *)
type
  TAll = class(TProtoMessage)
    I32: Integer;
    I64: Int64;
    U32: Cardinal;
    U64: QWord;
    S32: Integer;
    S64: Int64;
    F32: Cardinal;
    F64: QWord;
    G32: Integer;
    G64: Int64;
    Fl: Single;
    Db: Double;
    B: Boolean;
    S, Raw: string;
    Child: TAll owned;
    Nums: array of Integer;
    Names: array of string;
    Kids: array of TAll owned;
    Reals: array of Double;
    Zigs: array of Int64;
    procedure WriteTo(W: TProtoWriter); override;
    procedure MergeFrom(R: TProtoReader); override;
    procedure Clear; override;
  end;

procedure TAll.WriteTo(W: TProtoWriter);
var
  i: Integer;
begin
  if I32 <> 0 then W.WriteInt32(1, I32);
  if I64 <> 0 then W.WriteInt64(2, I64);
  if U32 <> 0 then W.WriteUInt32(3, U32);
  if U64 <> 0 then W.WriteUInt64(4, U64);
  if S32 <> 0 then W.WriteSInt32(5, S32);
  if S64 <> 0 then W.WriteSInt64(6, S64);
  if F32 <> 0 then W.WriteFixed32(7, F32);
  if F64 <> 0 then W.WriteFixed64(8, F64);
  if G32 <> 0 then W.WriteSFixed32(9, G32);
  if G64 <> 0 then W.WriteSFixed64(10, G64);
  if Fl <> 0 then W.WriteFloat(11, Fl);
  if Db <> 0 then W.WriteDouble(12, Db);
  if B then W.WriteBool(13, B);
  if S <> '' then W.WriteString(14, S);
  if Raw <> '' then W.WriteBytes(15, Raw);
  W.WriteMessage(16, Child);
  if Length(Nums) > 0 then
  begin
    W.Open(17);
    for i := 0 to High(Nums) do
      W.AddInt64(Nums[i]);
    W.Close;
  end;
  for i := 0 to High(Names) do
    W.WriteString(18, Names[i]);
  for i := 0 to High(Kids) do
    W.WriteMessage(19, Kids[i]);
  if Length(Reals) > 0 then
  begin
    W.Open(20);
    for i := 0 to High(Reals) do
      W.AddDouble(Reals[i]);
    W.Close;
  end;
  if Length(Zigs) > 0 then
  begin
    W.Open(ProtoMaxField);
    for i := 0 to High(Zigs) do
      W.AddSInt64(Zigs[i]);
    W.Close;
  end;
  W.Add(UnknownFields);
end;

procedure TAll.MergeFrom(R: TProtoReader);
var
  n: Integer;
begin
  while R.Next do
    { by tag: a field that is not encoded as its type is an unknown one }
    case R.Tag of
      1 shl 3 or pwVarint: I32 := R.AsInt32;
      2 shl 3 or pwVarint: I64 := R.AsInt64;
      3 shl 3 or pwVarint: U32 := R.AsUInt32;
      4 shl 3 or pwVarint: U64 := R.AsUInt64;
      5 shl 3 or pwVarint: S32 := R.AsSInt32;
      6 shl 3 or pwVarint: S64 := R.AsSInt64;
      7 shl 3 or pwFixed32: F32 := R.AsFixed32;
      8 shl 3 or pwFixed64: F64 := R.AsFixed64;
      9 shl 3 or pwFixed32: G32 := R.AsSFixed32;
      10 shl 3 or pwFixed64: G64 := R.AsSFixed64;
      11 shl 3 or pwFixed32: Fl := R.AsFloat;
      12 shl 3 or pwFixed64: Db := R.AsDouble;
      13 shl 3 or pwVarint: B := R.AsBool;
      14 shl 3 or pwBytes: S := R.AsString;
      15 shl 3 or pwBytes: Raw := R.AsBytes;
      16 shl 3 or pwBytes:
        begin
          if Child = nil then
            Child := TAll.Create;
          R.ReadMessage(Child);
        end;
      17 shl 3 or pwVarint, 17 shl 3 or pwBytes:
        begin
          n := Length(Nums);
          SetLength(Nums, n + R.ItemCount(pwVarint));
          while R.NextItem do
          begin
            Nums[n] := R.AsInt32;
            n := n + 1;
          end;
        end;
      18 shl 3 or pwBytes:
        begin
          SetLength(Names, Length(Names) + 1);
          Names[High(Names)] := R.AsString;
        end;
      19 shl 3 or pwBytes:
        begin
          SetLength(Kids, Length(Kids) + 1);
          Kids[High(Kids)] := TAll.Create;
          R.ReadMessage(Kids[High(Kids)]);
        end;
      20 shl 3 or pwFixed64, 20 shl 3 or pwBytes:
        begin
          n := Length(Reals);
          SetLength(Reals, n + R.ItemCount(pwFixed64));
          while R.NextItem do
          begin
            Reals[n] := R.AsDouble;
            n := n + 1;
          end;
        end;
      ProtoMaxField * 8 + pwVarint, ProtoMaxField * 8 + pwBytes:
        begin
          n := Length(Zigs);
          SetLength(Zigs, n + R.ItemCount(pwVarint));
          while R.NextItem do
          begin
            Zigs[n] := R.AsSInt64;
            n := n + 1;
          end;
        end;
    else
      KeepUnknown(R);
    end;
end;

procedure TAll.Clear;
begin
  inherited Clear;
  I32 := 0; I64 := 0; U32 := 0; U64 := 0; S32 := 0; S64 := 0; F32 := 0;
  F64 := 0; G32 := 0; G64 := 0; Fl := 0; Db := 0; B := false; S := '';
  Raw := ''; Child := nil; Nums := nil; Names := nil; SetLength(Kids, 0);
  Reals := nil; Zigs := nil;
end;

function Times(C: Char; N: Integer): string;
var
  i: Integer;
begin
  SetLength(Result, N);
  for i := 1 to N do
    Result[i] := C;
end;

function Hex(const S: string): string;
const
  Digits = '0123456789abcdef';
var
  i: Integer;
begin
  Result := '';
  for i := 1 to Length(S) do
    Result := Result + Digits[Ord(S[i]) shr 4 + 1] + Digits[Ord(S[i]) and 15 + 1];
end;

{ (blanks are for the reader) }
function Raw(const H: string): string;
var
  i, n, d: Integer;
begin
  Result := '';
  n := 0;
  d := 0;
  for i := 1 to Length(H) do
    if H[i] <> ' ' then
    begin
      d := d * 16 + StrToInt('$' + H[i]);
      n := n + 1;
      if n = 2 then
      begin
        Result := Result + Chr(d);
        n := 0;
        d := 0;
      end;
    end;
end;

{ ---- the guide ---- }

procedure Guide;
var
  w: TProtoWriter owned;
  i: Integer;
  procedure Say(const What: string);
  begin
    Writeln('  ', What, ': ', Hex(w.Bytes));
    w.Clear;
  end;
begin
  Writeln('the encoding guide:');
  w := TProtoWriter.Create;
  w.WriteInt32(1, 150);
  Say('Test1 a = 150');
  w.WriteString(2, 'testing');
  Say('Test2 b = testing');
  w.Open(3);
  w.WriteInt32(1, 150);
  w.Close;
  Say('Test3 c = Test1');
  w.WriteString(4, 'hello');
  for i := 1 to 3 do
    w.WriteInt32(5, i);
  Say('Test4 d, e not packed');
  w.Open(6);
  w.AddInt64(3);
  w.AddInt64(270);
  w.AddInt64(86942);
  w.Close;
  Say('Test5 f packed');
  w.WriteInt32(1, -2);
  Say('int32 -2');
  w.AddSInt64(0);
  w.AddSInt64(-1);
  w.AddSInt64(1);
  w.AddSInt64(-2);
  Say('zigzag 0 -1 1 -2');
  w.AddSInt64(2147483647);
  w.AddSInt64(-2147483648);
  Say('zigzag, the limits of 32 bits');
  w.WriteFloat(1, 25.4);
  w.WriteDouble(1, 25.4);
  Say('25.4');
end;

{ ---- every type at its limits ---- }

procedure Limits;
var
  a, b: TAll owned;
  k: Integer;
  bytes: string;
begin
  Writeln('limits:');
  a := TAll.Create;
  b := TAll.Create;
  for k := 0 to 3 do
  begin
    a.Clear;
    case k of
      0:
        begin
          a.I32 := Low(Integer);
          a.I64 := Low(Int64);
          a.U32 := High(Cardinal);
          a.U64 := High(QWord);
          a.S32 := Low(Integer);
          a.S64 := Low(Int64);
          a.F32 := High(Cardinal);
          a.F64 := High(QWord);
          a.G32 := Low(Integer);
          a.G64 := Low(Int64);
          a.Fl := -1.5;
          a.Db := -1.7976931348623157e308;
        end;
      1:
        begin
          a.I32 := High(Integer);
          a.I64 := High(Int64);
          a.U32 := 128;
          a.U64 := 16384;
          a.S32 := High(Integer);
          a.S64 := High(Int64);
          a.F32 := 1;
          a.F64 := 1;
          a.G32 := High(Integer);
          a.G64 := High(Int64);
          a.Db := BitsToDouble(QWord($7FF0000000000000));
          a.Fl := a.Db;
        end;
      2:
        begin
          a.I32 := -1;
          a.S32 := -1;
          a.S64 := -1;
          a.G32 := -1;
          a.G64 := -1;
          a.Db := BitsToDouble(1);
          a.S := 'gr'#$C3#$BC#$C3#$9F' '#$F0#$9F#$98#$80#0'.';
          a.Raw := #0#255#128;
        end;
    end;
    bytes := a.ToBytes;
    b.FromBytes(bytes);
    Writeln('  ', Hex(bytes));
    Writeln('  same: ', (a.I32 = b.I32) and (a.I64 = b.I64) and (a.U32 = b.U32) and
      (a.U64 = b.U64) and (a.S32 = b.S32) and (a.S64 = b.S64) and (a.F32 = b.F32) and
      (a.F64 = b.F64) and (a.G32 = b.G32) and (a.G64 = b.G64) and (a.Fl = b.Fl) and
      (DoubleToBits(a.Db) = DoubleToBits(b.Db)) and (a.S = b.S) and (a.Raw = b.Raw),
      ', nothing unknown: ', b.UnknownFields = '');
  end;
end;

{ ---- the same bytes as Google's ---- }

procedure Filled(A: TAll);
var
  i: Integer;
begin
  A.I32 := -150;
  A.I64 := 1234567890123;
  A.U32 := 4000000000;
  A.U64 := 18000000000000000000;
  A.S32 := -77;
  A.S64 := 9876543210;
  A.F32 := 3735928559;
  A.F64 := 81985529216486895;
  A.G32 := -5;
  A.G64 := -6;
  A.Fl := 3.25;
  A.Db := -0.1;
  A.B := true;
  A.S := 'h'#$C3#$A9'llo';
  A.Raw := #0#1#254#255;
  A.Child := TAll.Create;
  A.Child.I32 := 7;
  A.Child.Child := TAll.Create;
  A.Child.Child.S := Times('x', 200);
  SetLength(A.Nums, 100);
  for i := 0 to 99 do
    A.Nums[i] := (i - 50) * i * i;
  A.Names := ['', 'a', 'bc'];
  SetLength(A.Kids, 2);
  A.Kids[0] := TAll.Create;
  A.Kids[1] := TAll.Create;
  A.Kids[1].B := true;
  A.Reals := [0.5, -2.0, 1e100];
  A.Zigs := [1, -1, Low(Int64), High(Int64)];
end;

procedure AsGoogle;
var
  a, b: TAll owned;
  bytes: string;
begin
  a := TAll.Create;
  Filled(a);
  bytes := a.ToBytes;
  Writeln('every kind of field, ', Length(bytes), ' bytes:');
  Writeln('  ', Hex(bytes));
  b := TAll.Create;
  b.FromBytes(bytes);
  Writeln('  read and written again, the same: ', b.ToBytes = bytes);
  Writeln('  ', b.Child.Child.S = a.Child.Child.S, ' ', Length(b.Nums), ' ', b.Nums[99],
          ' ', Length(b.Names), ' ', Length(b.Kids), ' ', b.Kids[1].B, ' ', b.Reals[1]:0:1,
          ' ', b.Zigs[2]);
end;

{ ---- repeated numbers, merging, unknown fields ---- }

procedure Repeated;
var
  a: TAll owned;
  r: TProtoReader owned;
  i: Integer;
begin
  Writeln('repeated:');
  a := TAll.Create;
  { 17: 1, 2 packed; 3; none, packed; 4 5 packed. 20: 1.0 }
  a.FromBytes(Raw('8a01 02 0102  8801 03  8a01 00  8a01 02 0405  a101 000000000000f03f'));
  Write(' ');
  for i := 0 to High(a.Nums) do
    Write(' ', a.Nums[i]);
  Writeln(' / ', a.Reals[0]:0:1);
  { without ItemCount, and leaving before the end }
  r := TProtoReader.Create(Raw('0a 03 010203  10 09  0a 02 0405'));
  while r.Next do
  begin
    Write('  field ', r.Field, ' wire ', r.Wire, ':');
    while r.NextItem do
    begin
      i := r.AsInt32;
      Write(' ', i);
      if i = 2 then
        break;
    end;
    Writeln(', at ', r.Position);
  end;
end;

procedure Merging;
var
  a: TAll owned;
begin
  Writeln('merging:');
  a := TAll.Create;
  { the last number wins; the messages of 16 are merged; repeated ones grow }
  a.MergeBytes(Raw('08 01  08 02  8201 02 0803  9201 01 61  8201 03 72 01 78'));
  a.MergeBytes(Raw('8201 02 0804  9201 01 62'));
  Writeln('  ', a.I32, ' ', a.Child.I32, ' ', a.Child.S, ' ', a.Names[0], a.Names[1]);
  a.FromBytes('');
  Writeln('  cleared: ', a.I32, ' ', a.Child = nil, ' ', Length(a.Names));
end;

procedure Unknown;
var
  a: TAll owned;
  r: TProtoReader owned;
  known, strange: string;
begin
  Writeln('unknown fields:');
  { one of each kind, with a number not used; 1 as a string; a group with a
    group and a string in it }
  known := '08 05';
  strange := 'a806 9601  a906 0102030405060708  aa06 03 616263  ad06 01020304' +
             '0a 01 7a  ab06 b306 08 01 b406 0a 02 6869 ac06';
  a := TAll.Create;
  a.FromBytes(Raw(strange + known));
  Writeln('  ', a.I32, ' ', a.UnknownFields = Raw(strange), ' ',
          a.ToBytes = Raw(known + strange));
  { not read: passed over }
  r := TProtoReader.Create(Raw(strange + known));
  Write(' ');
  while r.Next do
    if r.Tag = 8 then
      Writeln(' found ', r.AsInt32, ' at ', r.Position)
    else
      Write(' ', r.Field, '/', r.Wire);
  { an enumeration's value that nobody knows, and numbers with more bits
    than their type }
  r := TProtoReader.Create(Raw('08 e707  08 ffffffff7f  10 8180808010  18 8080808010  18 80808080808080808001'));
  r.Next; Write('  ', r.AsInt32);
  r.Next; Write(' ', r.AsInt32);
  r.Next; Write(' ', r.AsUInt32);
  r.Next; Write(' ', r.AsBool);
  r.Next; Writeln(' ', r.AsBool);
end;

{ ---- what is not valid ---- }

procedure Bad(const What, H: string);
var
  a: TAll owned;
begin
  a := TAll.Create;
  try
    a.FromBytes(Raw(H));
    Writeln('  ', What, ': taken');
  except
    on E: EProtoError do
      Writeln('  ', What, ': ', E.Message);
  end;
end;

function Nested(N: Integer): string;
var
  i: Integer;
  w: TProtoWriter owned;
begin
  w := TProtoWriter.Create;
  for i := 1 to N do
    w.Open(16);
  for i := 1 to N do
    w.Close;
  Result := Hex(w.Bytes);
end;

function Groups(N: Integer): string;
var
  i: Integer;
begin
  Result := '';
  for i := 1 to N do
    Result := Result + 'ab06';
  for i := 1 to N do
    Result := Result + 'ac06';
end;

procedure NotValid;
begin
  Writeln('not valid:');
  Bad('tag cut short', '80');
  Bad('field 0', '00 01');
  Bad('field 0, bytes', '02 00');
  Bad('wire type 6', '0e 01');
  Bad('wire type 7', '0f');
  Bad('a tag of 33 bits', '8880808010 01');
  Bad('a tag in six bytes', '888080808000 01');
  Bad('the largest field, as a number', 'f8ffffff0f 01');
  Bad('no value', '08');
  Bad('a number cut short', '08 ff');
  Bad('ten bytes', '10 ffffffffffffffffff01');
  Bad('ten bytes, too large', '10 ffffffffffffffffff02');
  Bad('eleven bytes', '10 8080808080808080808001');
  Bad('32 bits cut short', '3d 010203');
  Bad('64 bits cut short', '41 01020304050607');
  Bad('a string past the end', '72 05 61626364');
  Bad('a string of 2^64 - 1', '72 ffffffffffffffffff01');
  Bad('a string of 2^31', '72 8080808008');
  Bad('a string without its length', '72');
  Bad('not UTF-8', '72 02 c328');
  Bad('not UTF-8, as bytes', '7a 02 c328');
  Bad('a surrogate', '72 03 eda080');
  Bad('a string past its message', '8201 03 72 02 61 62');
  Bad('a message past the end', '8201 05 0801');
  Bad('packed, a number cut short', '8a01 02 0180');
  Bad('packed, half a double', 'a201 0c 000000000000f03f 00000000');
  Bad('packed past the end', '8a01 05 01');
  Bad('unknown, cut short', 'aa06 04 616263');
  Bad('a group that does not end', 'ab06 0801');
  Bad('a group that ends as another', 'ab06 b406');
  Bad('the end of no group', 'ac06');
  Bad('a group past its message', '8201 02 ab06 ac06');
  Bad('100 deep', Nested(100));
  Bad('101 deep', Nested(101));
  Bad('100 groups', Groups(100));
  Bad('101 groups', Groups(101));
end;

{ uses that are wrong, or that a limit stops }
procedure Misuse;
var
  a: TAll owned;
  r: TProtoReader owned;
  w: TProtoWriter owned;
  k: Integer;
begin
  Writeln('misuse and limits:');
  a := TAll.Create;
  for k := 1 to 15 do
    try
      w := TProtoWriter.Create;
      r := TProtoReader.Create(Raw('08 01  0a 02 0102'));
      case k of
        1: a.FromBytes(Times(#8, 101), 100);
        2: r := TProtoReader.CreateRange('abc', 2, 2);
        3: r.AsInt32;
        4: begin r.Next; r.AsInt32; r.AsInt32; end;
        5: begin r.Next; r.AsString; end;
        6: begin r.Next; r.Next; r.AsInt32; end;
        7: begin r.Next; if r.NextItem then r.NextItem; end;
        8: begin r.Next; r.Next; while r.NextItem do r.AsFixed32; end;
        9: begin r.Next; r.Next; r.NextItem; r.AsString; end;
        10: r.Leave;
        11: w.WriteInt32(0, 1);
        12: w.WriteInt32(ProtoMaxField + 1, 1);
        13: w.WriteString(5, 'a'#255);
        14: w.Close;
        15: begin w.Open(1); w.Bytes; end;
      end;
      Writeln('  ', k, ': nothing');
    except
      on E: EProtoError do
        Writeln('  ', k, ': ', E.Message);
    end;
  { a part of a string, and messages by hand }
  r := TProtoReader.CreateRange(Raw('ffff 0a 04 0a 02 0807 10 09 ffff'), 2, 8);
  while r.Next do
    if r.Field = 1 then
    begin
      r.Enter;
      r.Next;
      r.Enter;
      r.Next;
      Write('  ', r.Depth, ': ', r.AsInt32);
      r.Leave;
      r.Leave;
    end
    else
      Writeln(', ', r.Depth, ': ', r.AsInt32);
end;

{ ---- random ---- }

var
  Seed: QWord = 20261230;

function Rnd(N: Integer): Integer;
begin
  { xorshift }
  Seed := Seed xor (Seed shl 13);
  Seed := Seed xor (Seed shr 7);
  Seed := Seed xor (Seed shl 17);
  Result := Integer((Seed shr 11) mod QWord(N));
end;

function RndBits: QWord;
begin
  Rnd(2);
  Result := Seed shr Rnd(64);
end;

procedure Fill(A: TAll; Depth: Integer);
var
  i: Integer;
begin
  if Rnd(2) = 0 then A.I32 := Integer(Cardinal(RndBits and $FFFFFFFF));
  if Rnd(2) = 0 then A.I64 := Int64(RndBits);
  if Rnd(2) = 0 then A.U32 := Cardinal(RndBits and $FFFFFFFF);
  if Rnd(2) = 0 then A.U64 := RndBits;
  if Rnd(2) = 0 then A.S32 := Integer(Cardinal(RndBits and $FFFFFFFF));
  if Rnd(2) = 0 then A.S64 := Int64(RndBits);
  if Rnd(2) = 0 then A.F32 := Cardinal(RndBits and $FFFFFFFF);
  if Rnd(2) = 0 then A.F64 := RndBits;
  if Rnd(2) = 0 then A.G32 := Integer(Cardinal(RndBits and $FFFFFFFF));
  if Rnd(2) = 0 then A.G64 := Int64(RndBits);
  if Rnd(2) = 0 then A.Fl := Rnd(1000) / 8;
  if Rnd(2) = 0 then A.Db := Rnd(1000000) / 1024;
  A.B := Rnd(2) = 0;
  if Rnd(2) = 0 then A.S := Times(Chr(32 + Rnd(90)), Rnd(200));
  if Rnd(2) = 0 then A.Raw := Times(Chr(Rnd(256)), Rnd(200));
  SetLength(A.Nums, Rnd(3) * Rnd(20));
  for i := 0 to High(A.Nums) do
    A.Nums[i] := Integer(Cardinal(RndBits and $FFFFFFFF));
  SetLength(A.Zigs, Rnd(4));
  for i := 0 to High(A.Zigs) do
    A.Zigs[i] := Int64(RndBits);
  if Depth < 4 then
  begin
    if Rnd(2) = 0 then
    begin
      A.Child := TAll.Create;
      Fill(A.Child, Depth + 1);
    end;
    SetLength(A.Kids, Rnd(3));
    for i := 0 to High(A.Kids) do
    begin
      A.Kids[i] := TAll.Create;
      Fill(A.Kids[i], Depth + 1);
    end;
  end;
end;

procedure Random_;
var
  a, b: TAll owned;
  i, j, p, taken, refused: Integer;
  s, t: string;
begin
  taken := 0;
  refused := 0;
  for i := 1 to 200 do
  begin
    a := TAll.Create;
    b := TAll.Create;
    Fill(a, 0);
    s := a.ToBytes;
    b.FromBytes(s);
    if b.ToBytes <> s then
      Writeln('round ', i, ': not the same');
    { and changed: whatever is taken can be written, and read as the same }
    for j := 1 to 20 do
    begin
      t := s;
      for p := 0 to Rnd(4) do
        if t <> '' then
          case Rnd(3) of
            0: t[1 + Rnd(Length(t))] := Chr(Rnd(256));
            1: Delete(t, 1 + Rnd(Length(t)), 1 + Rnd(3));
            2: Insert(Chr(Rnd(256)), t, 1 + Rnd(Length(t)));
          end;
      try
        b.FromBytes(t);
        taken := taken + 1;
        t := b.ToBytes;
        b.FromBytes(t);
        if b.ToBytes <> t then
          Writeln('round ', i, ': changed, and not the same');
      except
        on E: EProtoError do
          refused := refused + 1;
      end;
    end;
    { noise }
    SetLength(t, Rnd(40));
    for p := 1 to Length(t) do
      t[p] := Chr(Rnd(256));
    try
      b.FromBytes(t);
    except
      on E: EProtoError do ;
    end;
  end;
  Writeln('random: done, some taken: ', taken > 100, ', some refused: ', refused > 100);
end;

begin
  Guide;
  Limits;
  AsGoogle;
  Repeated;
  Merging;
  Unknown;
  NotValid;
  Misuse;
  Random_;
end.
