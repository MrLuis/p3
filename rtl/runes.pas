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
    FPos: longint;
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
    FPos: longint;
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

function DecodeRune(const S: string; Pos: longint; out Len: longint): TRune;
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
  if Pos + 1 > n then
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
  if Pos + 2 > n then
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
  if Pos + 3 > n then
    exit;
  b3 := Ord(S[Pos + 3]);
  if (b3 < $80) or (b3 > $BF) then
    exit;
  Len := 4;
  Result := ((b0 and $07) shl 18) or ((b1 and $3F) shl 12) or
            ((b2 and $3F) shl 6) or (b3 and $3F);
end;

function RuneToString(R: TRune): string;
begin
  if (R < 0) or (R > $10FFFF) or ((R >= $D800) and (R <= $DFFF)) then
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
  Result := FPos <= Length(FText);
  if not Result then
    exit;
  FCur.CodePoint := DecodeRune(FText, FPos, len);
  FCur.Offset := FPos;
  FCur.ByteLen := len;
  FPos := FPos + len;
end;

function TRunes.GetEnumerator: TRuneIterator;
begin
  Result.FText := Text;
  Result.FPos := 1;
  Result.FCur.Offset := 0;
  Result.FCur.ByteLen := 0;
  Result.FCur.CodePoint := 0;
end;

function TCodePointIterator.MoveNext: boolean;
var
  len: longint;
begin
  Result := FPos <= Length(FText);
  if not Result then
    exit;
  FCur := DecodeRune(FText, FPos, len);
  FPos := FPos + len;
end;

function TCodePoints.GetEnumerator: TCodePointIterator;
begin
  Result.FText := Text;
  Result.FPos := 1;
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
var
  i, len: longint;
begin
  Result := 0;
  i := 1;
  while i <= Length(Self) do
  begin
    if Ord(Self[i]) < $80 then
      len := 1
    else
      DecodeRune(Self, i, len);
    i := i + len;
    Result := Result + 1;
  end;
end;

function TUtf8StringHelper.IsValidUtf8: boolean;
var
  i, len: longint;
begin
  Result := true;
  i := 1;
  while i <= Length(Self) do
  begin
    if Ord(Self[i]) < $80 then
      len := 1
    else
    begin
      if DecodeRune(Self, i, len) = $FFFD then
        if (len = 1) then
          exit(false);
    end;
    i := i + len;
  end;
end;

function TUtf8StringHelper.SliceRunes(Start: longint; Count: longint): string;
var
  i, len, skipped, taken, first: longint;
begin
  Result := '';
  if Count <= 0 then
    exit;
  if Start < 0 then // (as Copy does with an index before the first)
    Start := 0;
  i := 1;
  skipped := 0;
  while (skipped < Start) and (i <= Length(Self)) do
  begin
    if Ord(Self[i]) < $80 then
      len := 1
    else
      DecodeRune(Self, i, len);
    i := i + len;
    skipped := skipped + 1;
  end;
  if i > Length(Self) then
    exit;
  first := i;
  taken := 0;
  while (taken < Count) and (i <= Length(Self)) do
  begin
    if Ord(Self[i]) < $80 then
      len := 1
    else
      DecodeRune(Self, i, len);
    i := i + len;
    taken := taken + 1;
  end;
  Result := Copy(Self, first, i - first);
end;

{$ENDIF}

end.
