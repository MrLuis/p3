{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Runes: Unicode scalar values (runes) of a string, whose bytes are
  UTF-8 (Length('ä') = 2). Iterating bytes or Copy-ing a byte range can cut
  a character in half; these work on whole characters, and allocate nothing
  to iterate:

    for var r in S.Runes do         // r.Offset (1-based byte), r.ByteLen,
      Write(r.CodePoint, ' ');      // r.CodePoint
    for var c in S.CodePoints do ...   // c is the TRune
    S.RuneCount, S.IsValidUtf8, S.SliceRunes(Start, Count)

  A byte that is not part of a valid UTF-8 sequence (a truncated or overlong
  sequence, a surrogate, a value above U+10FFFF) is one rune of one byte
  whose code point is U+FFFD, so iteration and RuneCount never fail;
  IsValidUtf8 tells whether there was one. Needs --mode=objfpc. }
unit runes;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses runes_needs_mode_objfpc;
{$ELSE}

{$modeswitch typehelpers}
{$modeswitch advancedrecords}

type
  { A Unicode scalar value: 0..$D7FF and $E000..$10FFFF. }
  TRune = longint;

  { One rune of a string: where its bytes start (1-based, as in S[i] and
    Copy), how many there are, and its code point. }
  TRuneInfo = record
    Offset: longint;
    ByteLen: longint;
    CodePoint: TRune;
  end;

  TRuneIterator = record
  private
    FText: string;
    FRead: longint; { how many bytes were read }
    FCur: TRuneInfo;
  public
    function MoveNext: boolean;
    property Current: TRuneInfo read FCur;
  end;

  { What S.Runes is: for r in S.Runes. }
  TRunes = record
    Text: string;
    function GetEnumerator: TRuneIterator;
  end;

  TCodePointIterator = record
  private
    FText: string;
    FRead: longint; { how many bytes were read }
    FCur: TRune;
  public
    function MoveNext: boolean;
    property Current: TRune read FCur;
  end;

  { What S.CodePoints is: for c in S.CodePoints. }
  TCodePoints = record
    Text: string;
    function GetEnumerator: TCodePointIterator;
  end;

  TUtf8StringHelper = type helper for string
    { The runes, as (Offset, ByteLen, CodePoint). }
    function Runes: TRunes;
    { The code points only. }
    function CodePoints: TCodePoints;
    { How many runes (a byte that is not valid UTF-8 counts as one). }
    function RuneCount: longint;
    { Is every byte part of a valid UTF-8 sequence? }
    function IsValidUtf8: boolean;
    { Count runes from the rune number Start (0-based) as a string: fewer if
      the string ends first, empty if Start is past the end or Count <= 0
      (a negative Start is 0, as Copy does). Never cuts a character. }
    function SliceRunes(Start: longint; Count: longint = High(longint)): string;
  end;

{ The rune of S that starts at byte Pos (1-based), and how many bytes it
  takes in Len (1 for an invalid byte, whose rune is U+FFFD). Pos must be
  within S. }
function DecodeRune(const S: string; Pos: longint; out Len: longint): TRune;

{ R as UTF-8 (U+FFFD where R is not a Unicode scalar value). }
function RuneToString(R: TRune): string;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

{ Is R a Unicode scalar value: up to U+10FFFF, and not half of a surrogate pair? }
function IsScalar(R: TRune): boolean;
  ensures Result = ((R >= 0) and (R <= $10FFFF) and ((R < $D800) or (R > $DFFF)));
  modifies nothing;
begin
  IsScalar := (R >= 0) and (R <= $10FFFF) and ((R < $D800) or (R > $DFFF));
end;

function DecodeRune(const S: string; Pos: longint; out Len: longint): TRune;
  requires (Pos >= 1) and (Pos <= Length(S));
  ensures (Len >= 1) and (Len <= 4) and (Len <= Length(S) - Pos + 1);
  ensures IsScalar(Result);
  ensures (S[Pos] < #$80) implies ((Len = 1) and (Result = Ord(S[Pos])));
  ensures ((S[Pos] >= #$80) and (Len = 1)) implies (Result = $FFFD);
  { no overlong form: the shortest sequence that holds the rune }
  ensures (Len = 2) implies (Result >= $80);
  ensures (Len = 3) implies (Result >= $800);
  ensures (Len = 4) implies (Result >= $10000);
  modifies nothing;
var
  n: longint;
  b0, b1, b2, b3: longint;
  lo, hi: longint;
begin
  n := Length(S);
  b0 := Ord(S[Pos]);
  Len := 1;
  Result := $FFFD;
  if b0 < $80 then
  begin
    Result := b0;
    exit;
  end;
  if (b0 < $C2) or (b0 > $F4) then
    exit;
  if Pos > n - 1 then
    exit;
  b1 := Ord(S[Pos + 1]);
  // the allowed range of the second byte (no overlongs, no surrogates,
  // nothing above U+10FFFF)
  lo := $80;
  hi := $BF;
  case b0 of
    $E0: lo := $A0;
    $ED: hi := $9F;
    $F0: lo := $90;
    $F4: hi := $8F;
  end;
  if (b1 < lo) or (b1 > hi) then
    exit;
  if b0 < $E0 then
  begin
    Len := 2;
    Result := ((b0 and $1F) shl 6) or (b1 and $3F);
    exit;
  end;
  if Pos > n - 2 then
    exit;
  b2 := Ord(S[Pos + 2]);
  if (b2 < $80) or (b2 > $BF) then
    exit;
  if b0 < $F0 then
  begin
    Len := 3;
    Result := ((b0 and $0F) shl 12) or ((b1 and $3F) shl 6) or (b2 and $3F);
    exit;
  end;
  if Pos > n - 3 then
    exit;
  b3 := Ord(S[Pos + 3]);
  if (b3 < $80) or (b3 > $BF) then
    exit;
  Len := 4;
  Result := ((b0 and $07) shl 18) or ((b1 and $3F) shl 12) or
            ((b2 and $3F) shl 6) or (b3 and $3F);
end;

function RuneToString(R: TRune): string;
  ensures (Length(Result) >= 1) and (Length(Result) <= 4);
  modifies nothing;
begin
  if not IsScalar(R) then
    R := $FFFD;
  if R < $80 then
    Result := Chr(R)
  else if R < $800 then
    Result := Chr($C0 or (R shr 6)) + Chr($80 or (R and $3F))
  else if R < $10000 then
    Result := Chr($E0 or (R shr 12)) + Chr($80 or ((R shr 6) and $3F)) +
              Chr($80 or (R and $3F))
  else
    Result := Chr($F0 or (R shr 18)) + Chr($80 or ((R shr 12) and $3F)) +
              Chr($80 or ((R shr 6) and $3F)) + Chr($80 or (R and $3F));
end;

function TRuneIterator.MoveNext: boolean;
var
  len: longint;
begin
  Result := FRead < Length(FText);
  if not Result then
    exit;
  FCur.CodePoint := DecodeRune(FText, FRead + 1, len);
  FCur.Offset := FRead + 1;
  FCur.ByteLen := len;
  FRead := FRead + len;
end;

function TRunes.GetEnumerator: TRuneIterator;
begin
  Result.FText := Text;
  Result.FRead := 0;
  Result.FCur.Offset := 0;
  Result.FCur.ByteLen := 0;
  Result.FCur.CodePoint := 0;
end;

function TCodePointIterator.MoveNext: boolean;
var
  len: longint;
begin
  Result := FRead < Length(FText);
  if not Result then
    exit;
  FCur := DecodeRune(FText, FRead + 1, len);
  FRead := FRead + len;
end;

function TCodePoints.GetEnumerator: TCodePointIterator;
begin
  Result.FText := Text;
  Result.FRead := 0;
  Result.FCur := 0;
end;

function TUtf8StringHelper.Runes: TRunes;
begin
  Result.Text := Self;
end;

function TUtf8StringHelper.CodePoints: TCodePoints;
begin
  Result.Text := Self;
end;

function TUtf8StringHelper.RuneCount: longint;
  ensures (Result >= 0) and (Result <= Length(Self));
  ensures (Length(Self) > 0) implies (Result > 0);
  modifies nothing;
var
  i, len: longint; { i: the bytes that were read (the next one may be past maxint) }
begin
  Result := 0;
  i := 0;
  while i < Length(Self) do
  begin
    invariant (i >= 0) and (i <= Length(Self));
    invariant (Result >= 0) and (Result <= i) and ((i > 0) implies (Result > 0));
    decreases Length(Self) - i;
    if Ord(Self[i + 1]) < $80 then
      len := 1
    else
      DecodeRune(Self, i + 1, len);
    i := i + len;
    Result := Result + 1;
  end;
end;

function TUtf8StringHelper.IsValidUtf8: boolean;
  modifies nothing;
var
  i, len: longint;
begin
  Result := true;
  i := 0;
  while i < Length(Self) do
  begin
    invariant (i >= 0) and (i <= Length(Self));
    decreases Length(Self) - i;
    if Ord(Self[i + 1]) < $80 then
      len := 1
    else
    begin
      if DecodeRune(Self, i + 1, len) = $FFFD then
        if (len = 1) then
          exit(false);
    end;
    i := i + len;
  end;
end;

function TUtf8StringHelper.SliceRunes(Start: longint; Count: longint): string;
  ensures Length(Result) <= Length(Self);
  ensures (Count <= 0) implies (Result = '');
  modifies nothing;
var
  i, len, skipped, taken, first: longint;
begin
  Result := '';
  if Count <= 0 then
    exit;
  if Start < 0 then // (as Copy does with an index before the first)
    Start := 0;
  i := 0;
  skipped := 0;
  while (skipped < Start) and (i < Length(Self)) do
  begin
    invariant (i >= 0) and (i <= Length(Self));
    invariant (skipped >= 0) and (skipped <= i);
    decreases Length(Self) - i;
    if Ord(Self[i + 1]) < $80 then
      len := 1
    else
      DecodeRune(Self, i + 1, len);
    i := i + len;
    skipped := skipped + 1;
  end;
  if i >= Length(Self) then
    exit;
  first := i;
  taken := 0;
  while (taken < Count) and (i < Length(Self)) do
  begin
    invariant (first >= 0) and (first <= i) and (i <= Length(Self));
    invariant (taken >= 0) and (taken <= i);
    decreases Length(Self) - i;
    if Ord(Self[i + 1]) < $80 then
      len := 1
    else
      DecodeRune(Self, i + 1, len);
    i := i + len;
    taken := taken + 1;
  end;
  Result := Copy(Self, first + 1, i - first);
end;

{$ENDIF}

end.
