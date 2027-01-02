{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
(* gzip - compression: DEFLATE (RFC 1951) and the gzip format (RFC 1952), of
   strings in memory. Needs --mode=objfpc.

     Small := GzipCompress(Text);
     Text := GzipDecompress(Small, 10000000);     { at most 10 MB }

   What is not valid, or larger than the limit, raises EGzipError: a few bytes
   can become a thousand times as many, so give the limit that the program can
   afford for what comes from others.

   Deflate and Inflate are the same without gzip's header, checksum and size. *)
unit gzip;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses gzip_needs_mode_objfpc;
{$ELSE}

uses sysutils, hashes;

const
  GzipDefaultMaxSize = 64 * 1024 * 1024;

type
  EGzipError = class(Exception);
  { more than MaxSize }
  EGzipTooLarge = class(EGzipError);

{ Level: from 1 (fast) to 9 (small). The same bytes for the same input. }
function GzipCompress(const S: string; Level: Integer = 6): string;
{ all the members of S, one after the other }
function GzipDecompress(const S: string; MaxSize: Integer = GzipDefaultMaxSize): string;
function Deflate(const S: string; Level: Integer = 6): string;
function Inflate(const S: string; MaxSize: Integer = GzipDefaultMaxSize): string;
{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

const
  MaxBits = 15;                 { of a code }
  FastBits = 10;                { of those found with one look }
  LitCodes = 288;
  DistCodes = 32;
  EndOfBlock = 256;
  { the length codes 257..285 and the distance codes 0..29: the first value
    of each, and the bits that follow it }
  LenBase: array[0..28] of Integer = (3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258);
  LenExtra: array[0..28] of Integer = (0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0);
  DistBase: array[0..29] of Integer = (1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577);
  DistExtra: array[0..29] of Integer = (0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13);
  { the order in which the lengths of the code length code come }
  Order: array[0..18] of Integer = (16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15);

type
  TLengths = array[0..319] of Integer;

procedure Bad(const Why: string);
begin
  raise EGzipError.Create('gzip: ' + Why);
end;

{ the N low bits of V, the other way round }
function Reversed(V, N: Integer): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 1 to N do
  begin
    Result := Result shl 1 or (V and 1);
    V := V shr 1;
  end;
end;

{ ---- decompressing ---- }

type
  { a Huffman code, to read with }
  TReadCode = record
    Fast: array[0..1 shl FastBits - 1] of Integer;  { symbol shl 4 or its length; 0: longer }
    Count: array[0..MaxBits] of Integer;            { the codes of each length }
    Symbols: array[0..LitCodes - 1] of Integer;     { in the order of their codes }
  end;

  TInflater = class
  private
    FIn: string;
    FPos: Integer;              { the next byte, from 1 }
    FBuf: QWord;                { bits that were read, the next one lowest }
    FHave: Integer;             { how many }
    FOut: string;
    FLen, FMax: Integer;
    FLimit: Integer;            { as the caller said it: FMax is what is left of it }
    FLit, FDist: TReadCode;
    procedure Fill;
    function Bits(N: Integer): Integer;
    procedure Room(N: Integer);
    procedure Make(var C: TReadCode; const Lengths: TLengths; First, N: Integer; Whole: Boolean);
    function Symbol(const C: TReadCode): Integer;
    procedure Stored;
    procedure Fixed;
    procedure Dynamic;
    procedure Coded;
  public
    constructor Create(const S: string; From, Max, Limit: Integer);
    procedure Run;
    { back to whole bytes: where the next one is }
    function After: Integer;
    function Taken: string;
  end;

constructor TInflater.Create(const S: string; From, Max, Limit: Integer);
begin
  inherited Create;
  FIn := S;
  FPos := From;
  FMax := Max;
  FLimit := Limit;
end;

{ at least 48 bits, or all there are }
procedure TInflater.Fill;
begin
  while (FHave <= 56) and (FPos <= Length(FIn)) do
  begin
    FBuf := FBuf or QWord(Ord(FIn[FPos])) shl FHave;
    FHave := FHave + 8;
    FPos := FPos + 1;
  end;
end;

function TInflater.Bits(N: Integer): Integer;
begin
  if FHave < N then
  begin
    Fill;
    if FHave < N then
      Bad('the data ends too early');
  end;
  Result := Integer(FBuf and (QWord(1) shl N - 1));
  FBuf := FBuf shr N;
  FHave := FHave - N;
end;

{ for N bytes more }
procedure TInflater.Room(N: Integer);
var
  size: Int64;
begin
  if N > FMax - FLen then
    raise EGzipTooLarge.Create('gzip: more than ' + IntToStr(FLimit) + ' bytes');
  if FLen + N <= Length(FOut) then
    exit;
  size := Int64(Length(FOut)) * 2;
  if size < 256 then
    size := 256;
  if size < FLen + N then
    size := FLen + N;
  if size > FMax then
    size := FMax;
  SetLength(FOut, Integer(size));
end;

{ the code whose symbols have the lengths Lengths[First..First + N - 1]. Whole:
  every sequence of bits has to mean something (a code of one symbol, or none,
  may have only that one) }
procedure TInflater.Make(var C: TReadCode; const Lengths: TLengths; First, N: Integer; Whole: Boolean);
var
  i, k, len, code, step, left: Integer;
  next, place: array[0..MaxBits + 1] of Integer;
begin
  for i := 0 to MaxBits do
    C.Count[i] := 0;
  for i := 0 to N - 1 do
    C.Count[Lengths[First + i]] := C.Count[Lengths[First + i]] + 1;
  C.Count[0] := 0;
  left := 1;
  code := 0;
  k := 0;
  for len := 1 to MaxBits do
  begin
    left := left * 2 - C.Count[len];
    if left < 0 then
      Bad('a code with too many symbols');
    code := (code + C.Count[len - 1]) shl 1;
    next[len] := code;
    place[len] := k;
    k := k + C.Count[len];
  end;
  if (left > 0) and (Whole or (k > 1) or (k <> C.Count[1])) then
    Bad('a code with too few symbols');
  for i := 0 to High(C.Fast) do
    C.Fast[i] := 0;
  for i := 0 to N - 1 do
  begin
    len := Lengths[First + i];
    if len = 0 then
      continue;
    C.Symbols[place[len]] := i;
    place[len] := place[len] + 1;
    code := next[len];
    next[len] := code + 1;
    if len <= FastBits then
    begin
      k := Reversed(code, len);
      step := 1 shl len;
      while k <= High(C.Fast) do
      begin
        C.Fast[k] := i shl 4 or len;
        k := k + step;
      end;
    end;
  end;
end;

function TInflater.Symbol(const C: TReadCode): Integer;
var
  e, len, code, first, index: Integer;
begin
  if FHave < MaxBits then
    Fill;
  e := C.Fast[Integer(FBuf and High(C.Fast))];
  if e <> 0 then
  begin
    len := e and 15;
    if len > FHave then
      Bad('the data ends too early');
    FBuf := FBuf shr len;
    FHave := FHave - len;
    exit(e shr 4);
  end;
  { bit by bit: code, among those of its length }
  code := 0;
  first := 0;
  index := 0;
  for len := 1 to MaxBits do
  begin
    code := code or Integer(FBuf shr (len - 1) and 1);
    if code - C.Count[len] < first then
    begin
      if len > FHave then
        Bad('the data ends too early');
      FBuf := FBuf shr len;
      FHave := FHave - len;
      exit(C.Symbols[index + code - first]);
    end;
    index := index + C.Count[len];
    first := (first + C.Count[len]) shl 1;
    code := code shl 1;
  end;
  if FHave < MaxBits then
    Bad('the data ends too early');
  Bad('bits that are no symbol');
  Result := 0;
end;

function TInflater.After: Integer;
begin
  { (the bits left of a byte are nothing) }
  Result := FPos - FHave div 8;
end;

procedure TInflater.Stored;
var
  n: Integer;
begin
  FPos := After;
  FBuf := 0;
  FHave := 0;
  if FPos + 3 > Length(FIn) then
    Bad('the data ends too early');
  n := Ord(FIn[FPos]) + Ord(FIn[FPos + 1]) shl 8;
  if Ord(FIn[FPos + 2]) + Ord(FIn[FPos + 3]) shl 8 <> n xor $FFFF then
    Bad('a stored block whose size is not right');
  FPos := FPos + 4;
  if n > Length(FIn) - FPos + 1 then
    Bad('the data ends too early');
  if n = 0 then
    exit;
  Room(n);
  Move(FIn[FPos], FOut[FLen + 1], n);
  FPos := FPos + n;
  FLen := FLen + n;
end;

procedure FixedLengths(var L: TLengths);
var
  i: Integer;
begin
  for i := 0 to 143 do L[i] := 8;
  for i := 144 to 255 do L[i] := 9;
  for i := 256 to 279 do L[i] := 7;
  for i := 280 to 287 do L[i] := 8;
  for i := 288 to 319 do L[i] := 5;
end;

procedure TInflater.Fixed;
var
  lengths: TLengths;
begin
  FixedLengths(lengths);
  Make(FLit, lengths, 0, LitCodes, true);
  Make(FDist, lengths, LitCodes, DistCodes, true);
  Coded;
end;

procedure TInflater.Dynamic;
var
  lengths: TLengths;
  lit, dist, n, i, s, last, times: Integer;
begin
  lit := Bits(5) + 257;
  dist := Bits(5) + 1;
  n := Bits(4) + 4;
  if (lit > 286) or (dist > 30) then
    Bad('a block with too many symbols');
  for i := 0 to 18 do
    lengths[i] := 0;
  for i := 0 to n - 1 do
    lengths[Order[i]] := Bits(3);
  Make(FLit, lengths, 0, 19, true);
  i := 0;
  while i < lit + dist do
  begin
    s := Symbol(FLit);
    if s < 16 then
    begin
      lengths[i] := s;
      i := i + 1;
      continue;
    end;
    last := 0;
    if s = 16 then
    begin
      if i = 0 then
        Bad('a length repeated before the first one');
      last := lengths[i - 1];
      times := Bits(2) + 3;
    end
    else if s = 17 then
      times := Bits(3) + 3
    else
      times := Bits(7) + 11;
    if times > lit + dist - i then
      Bad('more lengths than symbols');
    while times > 0 do
    begin
      lengths[i] := last;
      i := i + 1;
      times := times - 1;
    end;
  end;
  if lengths[EndOfBlock] = 0 then
    Bad('a block that cannot end');
  Make(FLit, lengths, 0, lit, false);
  Make(FDist, lengths, lit, dist, false);
  Coded;
end;

procedure TInflater.Coded;
var
  s, len, dist, i, from: Integer;
begin
  while true do
  begin
    s := Symbol(FLit);
    if s < EndOfBlock then
    begin
      if FLen = Length(FOut) then
        Room(1);
      FLen := FLen + 1;
      FOut[FLen] := Chr(s);
      continue;
    end;
    if s = EndOfBlock then
      exit;
    s := s - 257;
    if s > High(LenBase) then
      Bad('a length that does not exist');
    len := LenBase[s] + Bits(LenExtra[s]);
    s := Symbol(FDist);
    if s > High(DistBase) then
      Bad('a distance that does not exist');
    dist := DistBase[s] + Bits(DistExtra[s]);
    if dist > FLen then
      Bad('a distance before the start');
    Room(len);
    from := FLen - dist;
    if dist >= len then
      Move(FOut[from + 1], FOut[FLen + 1], len)
    else
      { it repeats what it writes }
      for i := 1 to len do
        FOut[FLen + i] := FOut[from + i];
    FLen := FLen + len;
  end;
end;

procedure TInflater.Run;
var
  last: Boolean;
begin
  repeat
    last := Bits(1) = 1;
    case Bits(2) of
      0: Stored;
      1: Fixed;
      2: Dynamic;
    else
      Bad('a block of a kind that does not exist');
    end;
  until last;
end;

function TInflater.Taken: string;
begin
  SetLength(FOut, FLen);
  Result := FOut;
end;

function Inflate(const S: string; MaxSize: Integer): string;
var
  f: TInflater owned;
begin
  f := TInflater.Create(S, 1, MaxSize, MaxSize);
  f.Run;
  if f.After <= Length(S) then
    Bad('bytes after the end');
  Result := f.Taken;
end;

{ ---- compressing ---- }

const
  WindowSize = 32768;
  HashSize = 32768;
  MinMatch = 3;
  MaxMatch = 258;
  BlockTokens = 32768;
  { a token: a byte, or IsMatch + (length - 3) shl 16 + distance - 1 }
  IsMatch = 1 shl 30;

type
  TFreqs = array[0..LitCodes - 1] of Integer;
  TBytes16 = vector[16] of Byte;
  { a Huffman code, to write with (its bits the way they are sent) }
  TWriteCode = record
    Len, Code: array[0..LitCodes - 1] of Integer;
  end;

  TDeflater = class
  private
    FIn: string;
    { the output: FLen bytes, then FHave bits in FBuf }
    FOut: array of Byte;
    FLen: Integer;
    FBuf: QWord;
    FHave: Integer;
    FTokens: array of Integer;
    FCount: Integer;
    FStart: Integer;            { the first byte of the block, from 0 }
    FLit, FDist: TFreqs;
    { the last place (from 1) of each hash, and for each place the one before
      it with the same hash; 0 for none }
    FHead: array[0..HashSize - 1] of Integer;
    FPrev: array[0..WindowSize - 1] of Integer;
    FChain, FLazy: Integer;
    procedure Room(N: Int64);
    procedure Put(V, N: Integer);
    procedure Flush;
    procedure Bytes(From, N: Integer);
    procedure Literal(C: Integer);
    procedure Match(Len, Dist: Integer);
    procedure Enter(First, Last: Integer);
    function Longest(P, Best: Integer; out Dist: Integer): Integer;
    procedure Block(Stop: Integer; Last: Boolean);
    procedure Tokens(const Lit, Dist: TWriteCode; Bits: Int64);
  public
    constructor Create(const S: string; Level: Integer);
    function Run: string;
  end;

{ the length code, from 0, of a length - 3 (its upper 3 bits say it) }
function LenCode(L: Integer): Integer; inline;
var
  bit: Integer;
begin
  if L < 4 then
    exit(L);
  if L = MaxMatch - MinMatch then
    exit(High(LenBase));
  bit := 31 - CountLeadingZeros(Cardinal(L));
  Result := bit * 4 - 4 + (L shr (bit - 2)) and 3;
end;

{ the distance code of a distance - 1 (its upper 2 bits say it) }
function DistCode(D: Integer): Integer; inline;
var
  bit: Integer;
begin
  if D < 2 then
    exit(D);
  bit := 31 - CountLeadingZeros(Cardinal(D));
  Result := bit * 2 + (D shr (bit - 1)) and 1;
end;

{ Huffman's code for N symbols that come Freq times each, with no length over
  Limit }
procedure MakeCode(const Freq: TFreqs; N, Limit: Integer; out C: TWriteCode);
var
  sym, weight, parent: array[0..2 * LitCodes] of Integer;
  count, next: array[0..32] of Integer;
  used, i, k, gap, leaf, node, made, total, len, code, a: Integer;

  { the lightest that has no parent yet }
  function Pick: Integer;
  begin
    if (leaf < used) and ((node >= made) or (weight[leaf] <= weight[node])) then
    begin
      Result := leaf;
      leaf := leaf + 1;
    end
    else
    begin
      Result := node;
      node := node + 1;
    end;
  end;

begin
  for i := 0 to High(C.Len) do
  begin
    C.Len[i] := 0;
    C.Code[i] := 0;
  end;
  used := 0;
  for i := 0 to N - 1 do
    if Freq[i] > 0 then
    begin
      sym[used] := i;
      used := used + 1;
    end;
  if used = 0 then
    exit;
  { the rarest first (equal ones by their number, so that the output only
    depends on the input) }
  gap := used div 2;
  while gap > 0 do
  begin
    for i := gap to used - 1 do
    begin
      a := sym[i];
      k := i;
      while (k >= gap) and ((Freq[sym[k - gap]] > Freq[a]) or
                            ((Freq[sym[k - gap]] = Freq[a]) and (sym[k - gap] > a))) do
      begin
        sym[k] := sym[k - gap];
        k := k - gap;
      end;
      sym[k] := a;
    end;
    gap := gap div 2;
  end;
  for i := 0 to High(count) do
    count[i] := 0;
  if used = 1 then
    count[1] := 1
  else
  begin
    { the leaves, then the nodes, which are made from the lightest on }
    for i := 0 to used - 1 do
      weight[i] := Freq[sym[i]];
    leaf := 0;
    node := used;
    made := used;
    for i := 1 to used - 1 do
    begin
      a := Pick;
      k := Pick;
      weight[made] := weight[a] + weight[k];
      parent[a] := made;
      parent[k] := made;
      made := made + 1;
    end;
    { how deep each one is: the root is the last }
    weight[made - 1] := 0;
    for i := made - 2 downto 0 do
    begin
      weight[i] := weight[parent[i]] + 1;
      if i < used then
      begin
        len := weight[i];
        if len > Limit then
          len := Limit;
        count[len] := count[len] + 1;
      end;
    end;
    { those that were cut take too much room: a shorter one gives some }
    total := 0;
    for i := 1 to Limit do
      total := total + count[i] shl (Limit - i);
    while total > 1 shl Limit do
    begin
      count[Limit] := count[Limit] - 1;
      i := Limit - 1;
      while count[i] = 0 do
        i := i - 1;
      count[i] := count[i] - 1;
      count[i + 1] := count[i + 1] + 2;
      total := total - 1;
    end;
  end;
  { the longest ones for the rarest }
  k := 0;
  for len := Limit downto 1 do
    for i := 1 to count[len] do
    begin
      C.Len[sym[k]] := len;
      k := k + 1;
    end;
  code := 0;
  count[0] := 0;
  for len := 1 to Limit do
  begin
    code := (code + count[len - 1]) shl 1;
    next[len] := code;
  end;
  for i := 0 to N - 1 do
    if C.Len[i] > 0 then
    begin
      C.Code[i] := Reversed(next[C.Len[i]], C.Len[i]);
      next[C.Len[i]] := next[C.Len[i]] + 1;
    end;
end;

constructor TDeflater.Create(const S: string; Level: Integer);
begin
  inherited Create;
  FIn := S;
  if Level < 1 then
    Level := 1;
  if Level > 9 then
    Level := 9;
  { how many places to try, and the length that is good enough not to look for
    a better one at the next byte }
  case Level of
    1: begin FChain := 4; FLazy := 0; end;
    2: begin FChain := 8; FLazy := 0; end;
    3: begin FChain := 16; FLazy := 0; end;
    4: begin FChain := 16; FLazy := 8; end;
    5: begin FChain := 32; FLazy := 16; end;
    6: begin FChain := 96; FLazy := 32; end;
    7: begin FChain := 256; FLazy := 64; end;
    8: begin FChain := 1024; FLazy := 128; end;
  else
    FChain := 4096;
    FLazy := MaxMatch;
  end;
  SetLength(FOut, Length(S) div 2 + 64);
  SetLength(FTokens, BlockTokens);
end;

{ room for N bytes more }
procedure TDeflater.Room(N: Int64);
var
  size: Int64;
begin
  size := Length(FOut);
  if FLen + N <= size then
    exit;
  repeat
    size := size * 2;
  until FLen + N <= size;
  SetLength(FOut, size);
end;

procedure TDeflater.Put(V, N: Integer);
begin
  FBuf := FBuf or QWord(V) shl FHave;
  FHave := FHave + N;
  if FHave >= 40 then
    Flush;
end;

{ the whole bytes there are }
procedure TDeflater.Flush;
begin
  Room(8);
  while FHave >= 8 do
  begin
    FOut[FLen] := FBuf and 255;
    FLen := FLen + 1;
    FBuf := FBuf shr 8;
    FHave := FHave - 8;
  end;
end;

{ N bytes of the input as they are (at a whole byte) }
procedure TDeflater.Bytes(From, N: Integer);
begin
  if N = 0 then
    exit;
  Room(N);
  Move(FIn[From + 1], FOut[FLen], N);
  FLen := FLen + N;
end;

procedure TDeflater.Literal(C: Integer);
begin
  FTokens[FCount] := C;
  FCount := FCount + 1;
  FLit[C] := FLit[C] + 1;
end;

procedure TDeflater.Match(Len, Dist: Integer);
var
  c: Integer;
begin
  FTokens[FCount] := IsMatch + (Len - MinMatch) shl 16 + Dist - 1;
  FCount := FCount + 1;
  c := LenCode(Len - MinMatch) + 257;
  FLit[c] := FLit[c] + 1;
  c := DistCode(Dist - 1);
  FDist[c] := FDist[c] + 1;
end;

{ the places First to Last (from 1) can be found, but for those that two
  bytes do not follow }
procedure TDeflater.Enter(First, Last: Integer);
var
  h, p: Integer;
begin
  if Last > Length(FIn) - 2 then
    Last := Length(FIn) - 2;
  if First > Last then
    exit;
  h := Ord(FIn[First]) shl 5 xor Ord(FIn[First + 1]);
  for p := First to Last do
  begin
    { (the byte before the three is shifted out) }
    h := (h shl 5 xor Ord(FIn[p + 2])) and (HashSize - 1);
    FPrev[p and (WindowSize - 1)] := FHead[h];
    FHead[h] := p;
  end;
end;

{ the longest match at P (from 1), which was entered, that is longer than Best
  (2 or more); or 0 }
function TDeflater.Longest(P, Best: Integer; out Dist: Integer): Integer;
var
  q, n, most, wide, tries: Integer;
  last, next: Char;
  differ: QWord;
begin
  Result := 0;
  Dist := 0;
  most := Length(FIn) - P + 1;
  { up to here 16 bytes can be read }
  wide := most - 16;
  if most > MaxMatch then
    most := MaxMatch;
  if Best >= most then
    exit;
  { a longer one has these two where the best one ends }
  last := FIn[P + Best - 1];
  next := FIn[P + Best];
  q := P;
  for tries := 1 to FChain do
  begin
    n := FPrev[q and (WindowSize - 1)];
    { (a place that was overwritten leads to one that is not before the last) }
    if (n = 0) or (n >= q) or (P - n > WindowSize) then
      exit;
    q := n;
    if (FIn[q + Best] = next) and (FIn[q + Best - 1] = last) then
    begin
      n := 0;
      differ := 0;
      while (n < most) and (n <= wide) do
      begin
        differ := VectorMask(VectorLoad(TBytes16, FIn, q + n) <>
                             VectorLoad(TBytes16, FIn, P + n));
        if differ <> 0 then
        begin
          n := n + CountTrailingZeros(differ);
          break;
        end;
        n := n + 16;
      end;
      if differ = 0 then
        while (n < most) and (FIn[q + n] = FIn[P + n]) do
          n := n + 1;
      if n > most then
        n := most;
      if n > Best then
      begin
        Best := n;
        Result := n;
        Dist := P - q;
        if n = most then
          exit;
        last := FIn[P + Best - 1];
        next := FIn[P + Best];
      end;
    end;
  end;
end;

{ the 8 bytes of V, the lowest first }
procedure Store(Into: specialize TSpan<Byte>; V: QWord); inline;
begin
  Into[0] := V and 255;
  Into[1] := V shr 8 and 255;
  Into[2] := V shr 16 and 255;
  Into[3] := V shr 24 and 255;
  Into[4] := V shr 32 and 255;
  Into[5] := V shr 40 and 255;
  Into[6] := V shr 48 and 255;
  Into[7] := V shr 56;
end;

{ writes the tokens, which take Bits bits or less }
procedure TDeflater.Tokens(const Lit, Dist: TWriteCode; Bits: Int64);
var
  i, t, d, c, have, at: Integer;
  buf: QWord;
begin
  Flush;
  { (Store writes 8 bytes each time) }
  Room(Bits div 8 + 16);
  buf := FBuf;
  have := FHave;
  at := FLen;
  for i := 0 to FCount - 1 do
  begin
    { 7 bits are left at most, and a token has 48 at most }
    t := FTokens[i];
    if t < IsMatch then
    begin
      buf := buf or QWord(Lit.Code[t]) shl have;
      have := have + Lit.Len[t];
    end
    else
    begin
      c := LenCode((t - IsMatch) shr 16);
      d := (t - IsMatch) shr 16 + MinMatch - LenBase[c];
      buf := buf or QWord(Lit.Code[c + 257]) shl have;
      have := have + Lit.Len[c + 257];
      buf := buf or QWord(d) shl have;
      have := have + LenExtra[c];
      d := t and $FFFF;
      c := DistCode(d);
      buf := buf or QWord(Dist.Code[c]) shl have;
      have := have + Dist.Len[c];
      buf := buf or QWord(d + 1 - DistBase[c]) shl have;
      have := have + DistExtra[c];
    end;
    Store(FOut[at..at + 7], buf);
    at := at + have shr 3;
    buf := buf shr (have and 56);
    have := have and 7;
  end;
  FBuf := buf;
  FHave := have;
  FLen := at;
  Put(Lit.Code[EndOfBlock], Lit.Len[EndOfBlock]);
end;

{ writes the block of the tokens, which are the input up to Stop, in the
  smallest way there is }
procedure TDeflater.Block(Stop: Integer; Last: Boolean);
var
  lit, dist, lens, fixedLit, fixedDist: TWriteCode;
  fixedLens, all: TLengths;
  freqs: TFreqs;
  runs: array[0..319] of Integer;       { symbol + bits that follow it shl 8 }
  i, k, n, nLit, nDist, nLens, count, final: Integer;
  dynamic, fixed, stored: Int64;
begin
  final := Ord(Last);
  FLit[EndOfBlock] := FLit[EndOfBlock] + 1;
  MakeCode(FLit, 286, MaxBits, lit);
  MakeCode(FDist, 30, MaxBits, dist);
  { the lengths of both codes, runs of them shortened, and the code for that }
  nLit := 286;
  while (nLit > 257) and (lit.Len[nLit - 1] = 0) do
    nLit := nLit - 1;
  nDist := 30;
  while (nDist > 1) and (dist.Len[nDist - 1] = 0) do
    nDist := nDist - 1;
  for i := 0 to nLit - 1 do
    all[i] := lit.Len[i];
  for i := 0 to nDist - 1 do
    all[nLit + i] := dist.Len[i];
  for i := 0 to High(freqs) do
    freqs[i] := 0;
  count := 0;
  i := 0;
  while i < nLit + nDist do
  begin
    n := 1;
    while (i + n < nLit + nDist) and (all[i + n] = all[i]) do
      n := n + 1;
    if (all[i] = 0) and (n >= 3) then
    begin
      if n > 138 then
        n := 138;
      if n <= 10 then
        k := 17 + (n - 3) shl 8
      else
        k := 18 + (n - 11) shl 8;
    end
    else if (i > 0) and (all[i] = all[i - 1]) and (n >= 3) then
    begin
      if n > 6 then
        n := 6;
      k := 16 + (n - 3) shl 8;
    end
    else
    begin
      n := 1;
      k := all[i];
    end;
    runs[count] := k;
    count := count + 1;
    freqs[k and 255] := freqs[k and 255] + 1;
    i := i + n;
  end;
  { (this code may not have one symbol only) }
  if freqs[0] = 0 then
    freqs[0] := 1
  else if freqs[18] = 0 then
    freqs[18] := 1;
  MakeCode(freqs, 19, 7, lens);
  nLens := 19;
  while (nLens > 4) and (lens.Len[Order[nLens - 1]] = 0) do
    nLens := nLens - 1;

  { what each way takes, in bits }
  dynamic := 3 + 14 + 3 * nLens;
  for i := 0 to count - 1 do
  begin
    k := runs[i] and 255;
    dynamic := dynamic + lens.Len[k];
    case k of
      16: dynamic := dynamic + 2;
      17: dynamic := dynamic + 3;
      18: dynamic := dynamic + 7;
    end;
  end;
  FixedLengths(fixedLens);
  fixed := 3;
  for i := 0 to 285 do
  begin
    dynamic := dynamic + Int64(FLit[i]) * lit.Len[i];
    fixed := fixed + Int64(FLit[i]) * fixedLens[i];
    if i > 264 then
    begin
      dynamic := dynamic + Int64(FLit[i]) * LenExtra[i - 257];
      fixed := fixed + Int64(FLit[i]) * LenExtra[i - 257];
    end;
  end;
  for i := 0 to 29 do
  begin
    dynamic := dynamic + Int64(FDist[i]) * (dist.Len[i] + DistExtra[i]);
    fixed := fixed + Int64(FDist[i]) * (5 + DistExtra[i]);
  end;
  n := Stop - FStart;
  stored := Int64(n) * 8 + (n div 65535 + 1) * 42;

  if (stored < dynamic) and (stored < fixed) then
  begin
    { at most 65535 bytes each }
    repeat
      k := Stop - FStart;
      if k > 65535 then
        k := 65535;
      if FStart + k = Stop then
        Put(final, 3)
      else
        Put(0, 3);
      Put(0, (8 - FHave and 7) and 7);
      Put(k or (k xor $FFFF) shl 16, 32);
      Flush;
      Bytes(FStart, k);
      FStart := FStart + k;
    until FStart = Stop;
  end
  else if fixed <= dynamic then
  begin
    Put(final or 1 shl 1, 3);
    k := 0;
    for i := 0 to 287 do
    begin
      fixedLit.Len[i] := fixedLens[i];
      if i < 144 then
        k := $30 + i
      else if i < 256 then
        k := $190 + i - 144
      else if i < 280 then
        k := i - 256
      else
        k := $C0 + i - 280;
      fixedLit.Code[i] := Reversed(k, fixedLens[i]);
    end;
    for i := 0 to 31 do
    begin
      fixedDist.Len[i] := 5;
      fixedDist.Code[i] := Reversed(i, 5);
    end;
    Tokens(fixedLit, fixedDist, fixed);
  end
  else
  begin
    Put(final or 2 shl 1, 3);
    Put(nLit - 257, 5);
    Put(nDist - 1, 5);
    Put(nLens - 4, 4);
    for i := 0 to nLens - 1 do
      Put(lens.Len[Order[i]], 3);
    for i := 0 to count - 1 do
    begin
      k := runs[i] and 255;
      Put(lens.Code[k], lens.Len[k]);
      case k of
        16: Put(runs[i] shr 8, 2);
        17: Put(runs[i] shr 8, 3);
        18: Put(runs[i] shr 8, 7);
      end;
    end;
    Tokens(lit, dist, dynamic);
  end;
  FStart := Stop;
  FCount := 0;
  for i := 0 to High(FLit) do
  begin
    FLit[i] := 0;
    FDist[i] := 0;
  end;
end;

function TDeflater.Run: string;
var
  p, size, len, dist, len2, dist2, final: Integer;
begin
  size := Length(FIn);
  { the last place (from 0) that two bytes follow }
  final := size - MinMatch;
  p := 0;
  while p < size do
  begin
    len := 0;
    if p <= final then
    begin
      Enter(p + 1, p + 1);
      len := Longest(p + 1, MinMatch - 1, dist);
      { a longer one at the next byte is better }
      while (len > 0) and (len < FLazy) and (p < final) do
      begin
        Enter(p + 2, p + 2);
        len2 := Longest(p + 2, len, dist2);
        if len2 = 0 then
        begin
          { (the next byte was entered) }
          Match(len, dist);
          Enter(p + 3, p + len);
          p := p + len;
          len := -1;
          break;
        end;
        Literal(Ord(FIn[p + 1]));
        if FCount = BlockTokens then
          Block(p + 1, false);
        p := p + 1;
        len := len2;
        dist := dist2;
      end;
    end;
    if len > 0 then
    begin
      Match(len, dist);
      Enter(p + 2, p + len);
      p := p + len;
    end
    else if len = 0 then
    begin
      Literal(Ord(FIn[p + 1]));
      p := p + 1;
    end;
    if (FCount = BlockTokens) and (p < size) then
      Block(p, false);
  end;
  Block(size, true);
  Put(0, (8 - FHave and 7) and 7);
  Flush;
  SetLength(Result, FLen);
  Move(FOut[0], Result[1], FLen);
end;

function Deflate(const S: string; Level: Integer): string;
var
  d: TDeflater owned;
begin
  d := TDeflater.Create(S, Level);
  Result := d.Run;
end;

{ ---- gzip ---- }

{ V in 4 bytes, the lowest first }
function Le32(V: Cardinal): string;
begin
  Result := Chr(V and 255) + Chr(V shr 8 and 255) + Chr(V shr 16 and 255) + Chr(V shr 24);
end;

function At32(const S: string; P: Integer): Cardinal;
begin
  Result := Cardinal(Ord(S[P])) or Cardinal(Ord(S[P + 1])) shl 8 or
            Cardinal(Ord(S[P + 2])) shl 16 or Cardinal(Ord(S[P + 3])) shl 24;
end;

function GzipCompress(const S: string; Level: Integer): string;
begin
  { no name, no time, an unknown system }
  Result := #$1F#$8B#8#0#0#0#0#0#0#255 + Deflate(S, Level) + Le32(Crc32(S)) +
            Le32(Cardinal(Length(S)));
end;

function GzipDecompress(const S: string; MaxSize: Integer): string;
var
  p, flags, n: Integer;
  part: string;

  procedure Need(Count: Integer);
  begin
    if Count > Length(S) - p + 1 then
      Bad('the data ends too early');
  end;

  { a text that ends in a zero }
  procedure SkipText;
  begin
    repeat
      Need(1);
      p := p + 1;
    until S[p - 1] = #0;
  end;

  procedure Member;
  var
    f: TInflater owned;
  begin
    Need(10);
    if (S[p] <> #$1F) or (S[p + 1] <> #$8B) then
      Bad('not in the gzip format');
    if S[p + 2] <> #8 then
      Bad('a compression method that is not known');
    flags := Ord(S[p + 3]);
    if flags and $E0 <> 0 then
      Bad('flags that are not known');
    p := p + 10;
    if flags and 4 <> 0 then
    begin
      Need(2);
      n := Ord(S[p]) + Ord(S[p + 1]) shl 8;
      p := p + 2;
      Need(n);
      p := p + n;
    end;
    if flags and 8 <> 0 then
      SkipText;
    if flags and 16 <> 0 then
      SkipText;
    if flags and 2 <> 0 then
    begin
      Need(2);
      p := p + 2;
    end;
    f := TInflater.Create(S, p, MaxSize - Length(Result), MaxSize);
    f.Run;
    p := f.After;
    part := f.Taken;
    Need(8);
    if At32(S, p) <> Crc32(part) then
      Bad('the checksum is not right');
    if At32(S, p + 4) <> Cardinal(Length(part)) then
      Bad('the size is not right');
    p := p + 8;
  end;

begin
  Result := '';
  p := 1;
  repeat
    Member;
    if Result = '' then
      Result := part
    else
      Result := Result + part;
  until p > Length(S);
end;
{$ENDIF}
end.
