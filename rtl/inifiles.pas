{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
unit inifiles;
{ INI files, with the classes and method names of Free Pascal's and Delphi's
  unit of this name:

    Ini := TIniFile.Create('app.ini');
    Port := Ini.ReadInteger('server', 'port', 80);
    Ini.WriteString('server', 'host', 'localhost');
    Ini.Free;

  TIniFile writes the file at each change. TMemIniFile writes it at
  UpdateFile, and when it is freed with unsaved changes.

  The file: [section] headers, key=value lines, and comment lines that start
  with ';'. Blanks around a line, a key and a value are dropped; blanks inside
  the brackets are part of the section's name. Names are matched without
  regard to case (ifoCaseSensitive changes that), and of two with one name the
  first is found. TIniFile drops a pair of quotes around a value it reads;
  TMemIniFile does only with ifoStripQuotes.

  Saving keeps comments and the lines that are not key=value, writes key=value
  without blanks around the '=', and puts a blank line before each section.

  Dates and times are written yyyy-mm-dd and hh:nn:ss. A boolean is written 1
  or 0, and one that starts with '1' is read as true (as in Free Pascal);
  SetBoolStrings names other spellings. }

{$H+}

interface

uses sysutils, classes;

type
  EIniFileException = class(Exception);

  TIniFileOption = (ifoStripComments, ifoStripInvalid, ifoEscapeLineFeeds,
                    ifoCaseSensitive, ifoStripQuotes, ifoWriteStringBoolean);
  TIniFileOptions = set of TIniFileOption;

  TCustomIniFile = class
  private
    FFileName: string;
    FOptions: TIniFileOptions;
    FTrue, FFalse: array of string;
    function GetCaseSensitive: Boolean;
    procedure SetCaseSensitive(Value: Boolean);
  public
    constructor Create(const AFileName: string; AOptions: TIniFileOptions = []);
    function SectionExists(const Section: string): Boolean; virtual;
    function ValueExists(const Section, Ident: string): Boolean; virtual;

    function ReadString(const Section, Ident, Default: string): string; virtual; abstract;
    procedure WriteString(const Section, Ident, Value: string); virtual; abstract;
    function ReadInteger(const Section, Ident: string; Default: LongInt): LongInt;
    procedure WriteInteger(const Section, Ident: string; Value: LongInt);
    function ReadInt64(const Section, Ident: string; Default: Int64): Int64;
    procedure WriteInt64(const Section, Ident: string; Value: Int64);
    function ReadBool(const Section, Ident: string; Default: Boolean): Boolean;
    procedure WriteBool(const Section, Ident: string; Value: Boolean);
    function ReadFloat(const Section, Ident: string; Default: Double): Double;
    procedure WriteFloat(const Section, Ident: string; Value: Double);
    function ReadDate(const Section, Ident: string; Default: TDateTime): TDateTime;
    procedure WriteDate(const Section, Ident: string; Value: TDateTime);
    function ReadTime(const Section, Ident: string; Default: TDateTime): TDateTime;
    procedure WriteTime(const Section, Ident: string; Value: TDateTime);
    function ReadDateTime(const Section, Ident: string; Default: TDateTime): TDateTime;
    procedure WriteDateTime(const Section, Ident: string; Value: TDateTime);
    { bytes, as hexadecimal; the result of ReadBinaryStream is their number }
    function ReadBinaryStream(const Section, Name: string; Value: TStream): LongInt;
    procedure WriteBinaryStream(const Section, Name: string; Value: TStream);

    { the values read as True and False; the first of each is written }
    procedure SetBoolStrings(AValue: Boolean; const Strings: array of string);

    { the names of the sections }
    procedure ReadSections(Strings: TStrings); virtual; abstract;
    { the keys of a section }
    procedure ReadSection(const Section: string; Strings: TStrings); virtual; abstract;
    { the lines of a section as key=value, comments left out }
    procedure ReadSectionValues(const Section: string; Strings: TStrings); virtual; abstract;
    procedure EraseSection(const Section: string); virtual; abstract;
    procedure DeleteKey(const Section, Ident: string); virtual; abstract;
    procedure UpdateFile; virtual; abstract;

    property FileName: string read FFileName;
    property Options: TIniFileOptions read FOptions;
    property CaseSensitive: Boolean read GetCaseSensitive write SetCaseSensitive;
  end;

  TIniLine = record
    Key, Value: string;
    { False: a comment or a line without '=', all of it in Value }
    Pair: Boolean;
  end;

  TIniSection = class
    Name: string;
    Lines: array of TIniLine;
    Count: Integer;
    { the lines with a key, by its hash (line + 1); empty until a lookup in a
      long section builds it }
    Slots: array of Integer;
    Used: Integer;
    procedure Insert(At: Integer; const Key, Value: string; Pair: Boolean);
    procedure Delete(At: Integer);
  end;

  TIniFile = class(TCustomIniFile)
  private
    { FSections[0] holds what is before the first header }
    FSections: array of TIniSection;
    FCount: Integer;
    { the sections by the hash of their names, as TIniSection.Slots }
    FSlots: array of Integer;
    FUsed: Integer;
    FDirty: Boolean;
    FCacheUpdates: Boolean;
    function AddSection(const Name: string): TIniSection;
    function FindSection(const Name: string): Integer;
    function FindKey(S: TIniSection; const Ident: string): Integer;
    function SameName(const A, B: string): Boolean;
    procedure Parse(Lines: TStrings);
    procedure Format(Lines: TStrings);
    procedure Reset;
    procedure Load;
    procedure Changed;
    procedure SetCacheUpdates(Value: Boolean);
  public
    constructor Create(const AFileName: string; AOptions: TIniFileOptions = [ifoStripQuotes]);
    destructor Destroy; override;
    function SectionExists(const Section: string): Boolean; override;
    function ValueExists(const Section, Ident: string): Boolean; override;
    function ReadString(const Section, Ident, Default: string): string; override;
    procedure WriteString(const Section, Ident, Value: string); override;
    procedure ReadSections(Strings: TStrings); override;
    procedure ReadSection(const Section: string; Strings: TStrings); override;
    procedure ReadSectionValues(const Section: string; Strings: TStrings); override;
    { the lines of a section as they are, comments too }
    procedure ReadSectionRaw(const Section: string; Strings: TStrings);
    procedure EraseSection(const Section: string); override;
    procedure DeleteKey(const Section, Ident: string); override;
    procedure UpdateFile; override;
    { False: each change is written to the file at once }
    property CacheUpdates: Boolean read FCacheUpdates write SetCacheUpdates;
  end;

  TMemIniFile = class(TIniFile)
  public
    constructor Create(const AFileName: string; AOptions: TIniFileOptions = []);
    procedure Clear;
    { the whole file as lines }
    procedure GetStrings(List: TStrings);
    procedure SetStrings(List: TStrings);
    { another file name; Reload reads it, otherwise the contents stay }
    procedure Rename(const AFileName: string; Reload: Boolean);
  end;

implementation

{ --- TCustomIniFile -------------------------------------------------------- }

constructor TCustomIniFile.Create(const AFileName: string; AOptions: TIniFileOptions);
begin
  inherited Create;
  FFileName := AFileName;
  FOptions := AOptions;
end;

function TCustomIniFile.GetCaseSensitive: Boolean;
begin
  Result := ifoCaseSensitive in FOptions;
end;

procedure TCustomIniFile.SetCaseSensitive(Value: Boolean);
begin
  if Value then
    FOptions := FOptions + [ifoCaseSensitive]
  else
    FOptions := FOptions - [ifoCaseSensitive];
end;

function TCustomIniFile.SectionExists(const Section: string): Boolean;
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    ReadSection(Section, L);
    Result := L.Count > 0;
  finally
    L.Free;
  end;
end;

function TCustomIniFile.ValueExists(const Section, Ident: string): Boolean;
var
  L: TStringList;
  I: Integer;
begin
  Result := False;
  L := TStringList.Create;
  try
    ReadSection(Section, L);
    for I := 0 to L.Count - 1 do
      if (CaseSensitive and (L[I] = Trim(Ident))) or
         (not CaseSensitive and SameText(L[I], Trim(Ident))) then
        exit(True);
  finally
    L.Free;
  end;
end;

{ decimal, or hexadecimal after $ or 0x }
function IntText(const S: string): string;
begin
  Result := S;
  if (Length(S) > 2) and (S[1] = '0') and (S[2] in ['x', 'X']) then
    Result := '$' + Copy(S, 3, Length(S));
end;

function TCustomIniFile.ReadInteger(const Section, Ident: string; Default: LongInt): LongInt;
begin
  Result := StrToIntDef(IntText(ReadString(Section, Ident, '')), Default);
end;

procedure TCustomIniFile.WriteInteger(const Section, Ident: string; Value: LongInt);
begin
  WriteString(Section, Ident, IntToStr(Int64(Value)));
end;

function TCustomIniFile.ReadInt64(const Section, Ident: string; Default: Int64): Int64;
begin
  Result := StrToInt64Def(IntText(ReadString(Section, Ident, '')), Default);
end;

procedure TCustomIniFile.WriteInt64(const Section, Ident: string; Value: Int64);
begin
  WriteString(Section, Ident, IntToStr(Value));
end;

procedure TCustomIniFile.SetBoolStrings(AValue: Boolean; const Strings: array of string);
var
  I: Integer;
begin
  if AValue then
  begin
    SetLength(FTrue, Length(Strings));
    for I := 0 to High(Strings) do
      FTrue[I] := Strings[I];
  end
  else
  begin
    SetLength(FFalse, Length(Strings));
    for I := 0 to High(Strings) do
      FFalse[I] := Strings[I];
  end;
end;

function TCustomIniFile.ReadBool(const Section, Ident: string; Default: Boolean): Boolean;
var
  S: string;
  I: Integer;
begin
  S := ReadString(Section, Ident, '');
  if S = '' then
    exit(Default);
  for I := 0 to High(FTrue) do
    if SameText(S, FTrue[I]) then
      exit(True);
  for I := 0 to High(FFalse) do
    if SameText(S, FFalse[I]) then
      exit(False);
  if (Length(FTrue) > 0) or (Length(FFalse) > 0) then
    if (S <> '0') and (S <> '1') then
      exit(Default);
  { as in Free Pascal, only the first character counts }
  Result := S[1] = '1';
end;

procedure TCustomIniFile.WriteBool(const Section, Ident: string; Value: Boolean);
var
  S: string;
begin
  if Value then S := '1' else S := '0';
  if ifoWriteStringBoolean in FOptions then
  begin
    if Value then
    begin
      if Length(FTrue) > 0 then S := FTrue[0] else S := 'true';
    end
    else
    begin
      if Length(FFalse) > 0 then S := FFalse[0] else S := 'false';
    end;
  end;
  WriteString(Section, Ident, S);
end;

function TCustomIniFile.ReadFloat(const Section, Ident: string; Default: Double): Double;
begin
  Result := StrToFloatDef(ReadString(Section, Ident, ''), Default);
end;

procedure TCustomIniFile.WriteFloat(const Section, Ident: string; Value: Double);
begin
  WriteString(Section, Ident, FloatToStr(Value));
end;

{ up to MaxLen digits at S[P] as a number; False if there is none }
function Digits(const S: string; var P: Integer; MaxLen: Integer; out N: Integer): Boolean;
  requires (P >= 1) and (MaxLen >= 1) and (MaxLen <= 4) and (Length(S) < MaxInt);
  ensures (P >= old(P)) and (P - old(P) <= MaxLen) and (Result = (P > old(P)));
  ensures (N >= 0) and ((P = old(P)) implies (N = 0));
  ensures ((P - old(P) = 1) implies (N <= 9)) and ((P - old(P) = 2) implies (N <= 99));
  ensures ((P - old(P) = 3) implies (N <= 999)) and (N <= 9999);
  modifies nothing;
var
  Start: Integer;
begin
  N := 0;
  Start := P;
  while (P <= Length(S)) and (P - Start < MaxLen) and (S[P] in ['0'..'9']) do
  begin
    invariant (Start = old(P)) and (P >= Start) and (P - Start <= MaxLen) and (N >= 0);
    invariant ((P = Start) implies (N = 0)) and ((P - Start = 1) implies (N <= 9)) and
      ((P - Start = 2) implies (N <= 99)) and ((P - Start = 3) implies (N <= 999)) and (N <= 9999);
    decreases MaxLen - (P - Start);
    N := N * 10 + Ord(S[P]) - Ord('0');
    Inc(P);
  end;
  Result := P > Start;
end;

function Skip(const S: string; var P: Integer; C: Char): Boolean;
  requires (P >= 1) and (Length(S) < MaxInt);
  ensures (Result implies (P = old(P) + 1)) and (not Result implies (P = old(P)));
  modifies nothing;
begin
  Result := (P <= Length(S)) and (S[P] = C);
  if Result then
    Inc(P);
end;

{ yyyy-mm-dd at S[P] }
function ScanDate(const S: string; var P: Integer; out Value: TDateTime): Boolean;
  requires (P >= 1) and (Length(S) < MaxInt);
  ensures P >= old(P);
const
  Days: array[1..12] of Integer = (31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31);
var
  Y, M, D, At: Integer;
begin
  Value := 0;
  At := P;
  Result := Digits(S, At, 4, Y) and Skip(S, At, '-') and Digits(S, At, 2, M) and
            Skip(S, At, '-') and Digits(S, At, 2, D);
  Result := Result and (Y >= 1) and (M >= 1) and (M <= 12) and (D >= 1);
  if Result then
    Result := (D <= Days[M]) and ((M <> 2) or (D <= 28) or IsLeapYear(Y));
  if Result then
    Value := EncodeDate(Y, M, D);
  P := At;
end;

{ hh:nn[:ss[.zzz]] at S[P] }
function ScanTime(const S: string; var P: Integer; out Value: TDateTime): Boolean;
  requires (P >= 1) and (Length(S) < MaxInt);
  ensures P >= old(P);
var
  H, N, Sec, Ms, At, Count: Integer;
begin
  Value := 0;
  Sec := 0;
  Ms := 0;
  At := P;
  Result := Digits(S, At, 2, H) and Skip(S, At, ':') and Digits(S, At, 2, N);
  if Result and Skip(S, At, ':') then
  begin
    Result := Digits(S, At, 2, Sec);
    if Result and Skip(S, At, '.') then
    begin
      Count := At;
      Result := Digits(S, At, 3, Ms);
      Count := At - Count; { '.5' is 500 milliseconds }
      while Count < 3 do
      begin
        invariant (Count >= 0) and (Count <= 3) and (Ms >= 0) and (Ms <= 999);
        invariant ((Count = 2) implies (Ms <= 99)) and ((Count = 1) implies (Ms <= 9)) and
          ((Count = 0) implies (Ms = 0));
        decreases 3 - Count;
        Ms := Ms * 10;
        Inc(Count);
      end;
    end;
  end;
  Result := Result and (H < 24) and (N < 60) and (Sec < 60);
  if Result then
    Value := EncodeTime(H, N, Sec, Ms);
  P := At;
end;

function TCustomIniFile.ReadDate(const Section, Ident: string; Default: TDateTime): TDateTime;
var
  S: string;
  P: Integer;
begin
  S := ReadString(Section, Ident, '');
  P := 1;
  if not (ScanDate(S, P, Result) and (P > Length(S))) then
    Result := Default;
end;

procedure TCustomIniFile.WriteDate(const Section, Ident: string; Value: TDateTime);
begin
  WriteString(Section, Ident, FormatDateTime('yyyy-mm-dd', Value));
end;

function TCustomIniFile.ReadTime(const Section, Ident: string; Default: TDateTime): TDateTime;
var
  S: string;
  P: Integer;
begin
  S := ReadString(Section, Ident, '');
  P := 1;
  if not (ScanTime(S, P, Result) and (P > Length(S))) then
    Result := Default;
end;

procedure TCustomIniFile.WriteTime(const Section, Ident: string; Value: TDateTime);
begin
  WriteString(Section, Ident, FormatDateTime('hh:nn:ss', Value));
end;

function TCustomIniFile.ReadDateTime(const Section, Ident: string; Default: TDateTime): TDateTime;
var
  S: string;
  P: Integer;
  D, T: TDateTime;
  Ok: Boolean;
begin
  S := ReadString(Section, Ident, '');
  P := 1;
  T := 0;
  Ok := ScanDate(S, P, D);
  if Ok and (P <= Length(S)) then
    Ok := (Skip(S, P, ' ') or Skip(S, P, 'T')) and ScanTime(S, P, T);
  if not (Ok and (P > Length(S))) then
    exit(Default);
  { before 1899-12-30 the time counts away from zero }
  if D < 0 then
    Result := D - T
  else
    Result := D + T;
end;

procedure TCustomIniFile.WriteDateTime(const Section, Ident: string; Value: TDateTime);
begin
  WriteString(Section, Ident, FormatDateTime('yyyy-mm-dd hh:nn:ss', Value));
end;

function HexDigit(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
  else
    Result := -1;
  end;
end;

function TCustomIniFile.ReadBinaryStream(const Section, Name: string; Value: TStream): LongInt;
var
  S: string;
  I, H, L: Integer;
  B: Byte;
begin
  S := ReadString(Section, Name, '');
  Result := 0;
  for I := 0 to Length(S) div 2 - 1 do
  begin
    H := HexDigit(S[2 * I + 1]);
    L := HexDigit(S[2 * I + 2]);
    if (H < 0) or (L < 0) then
      exit;
    B := H * 16 + L;
    Value.Write(B, 1);
    Inc(Result);
  end;
end;

procedure TCustomIniFile.WriteBinaryStream(const Section, Name: string; Value: TStream);
const
  Hex: string = '0123456789ABCDEF';
var
  S: string;
  B: Byte;
  I, N: Integer;
begin
  { from the current position }
  N := Value.Size - Value.Position;
  SetLength(S, 2 * N);
  for I := 0 to N - 1 do
  begin
    Value.Read(B, 1);
    S[2 * I + 1] := Hex[B div 16 + 1];
    S[2 * I + 2] := Hex[B mod 16 + 1];
  end;
  WriteString(Section, Name, S);
end;

{ --- the lookup ------------------------------------------------------------ }

const
  { this many or fewer are searched one by one }
  Linear = 16;

{ the same for names that differ only in case, so one index serves both }
function NameHash(const S: string): Integer;
  ensures Result >= 0;
  modifies nothing;
var
  I: Integer;
  C: Char;
  H: QWord;
begin
  H := 2166136261;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if C in ['A'..'Z'] then
      C := Chr(Ord(C) + 32);
    H := ((H xor Ord(C)) * 16777619) and $FFFFFFFF;
  end;
  Result := Integer(H and $7FFFFFFF);
end;

{ a table at least four times as large as what goes in it }
function SlotCount(N: Integer): Integer;
  requires (N >= 0) and (N <= 268435456); { (more would need a table past maxint) }
  ensures (Result >= 64) and (Result >= N * 4);
  modifies nothing;
begin
  Result := 64;
  while Result < N * 4 do
  begin
    invariant Result >= 64;
    decreases N * 4 - Result;
    Result := Result * 2;
  end;
end;

{ Slots has a free place: of equal names the first added is the first found }
procedure AddSlot(var Slots: array of Integer; const Name: string; Value: Integer);
  requires Length(Slots) > 0;
  modifies nothing;
var
  P: Integer;
begin
  P := NameHash(Name) and (Length(Slots) - 1);
  while Slots[P] <> 0 do
  begin
    invariant (P >= 0) and (P < Length(Slots));
    P := (P + 1) and (Length(Slots) - 1);
  end;
  Slots[P] := Value;
end;

{ --- TIniSection ----------------------------------------------------------- }

procedure TIniSection.Insert(At: Integer; const Key, Value: string; Pair: Boolean);
var
  I: Integer;
begin
  if Count = Length(Lines) then
    SetLength(Lines, Count * 2 + 4);
  for I := Count downto At + 1 do
    Lines[I] := Lines[I - 1];
  Lines[At].Key := Key;
  Lines[At].Value := Value;
  Lines[At].Pair := Pair;
  Inc(Count);
  if Length(Slots) = 0 then
    exit;
  { a key that moved: the index is no longer right }
  for I := At + 1 to Count - 1 do
    if Lines[I].Pair then
    begin
      SetLength(Slots, 0);
      exit;
    end;
  if Pair then
  begin
    Inc(Used);
    if Used * 2 > Length(Slots) then
      SetLength(Slots, 0)  { rebuilt, larger, at the next lookup }
    else
      AddSlot(Slots, Key, At + 1);
  end;
end;

procedure TIniSection.Delete(At: Integer);
var
  I: Integer;
begin
  for I := At to Count - 2 do
    Lines[I] := Lines[I + 1];
  Dec(Count);
  SetLength(Slots, 0);
end;

{ --- TIniFile -------------------------------------------------------------- }

constructor TIniFile.Create(const AFileName: string; AOptions: TIniFileOptions);
begin
  inherited Create(AFileName, AOptions);
  Load;
end;

destructor TIniFile.Destroy;
var
  I: Integer;
begin
  try
    if FDirty then
      UpdateFile;
  finally
    for I := 0 to FCount - 1 do
      FSections[I].Free;
    inherited Destroy;
  end;
end;

function TIniFile.SameName(const A, B: string): Boolean;
begin
  if CaseSensitive then
    Result := A = B
  else
    Result := SameText(A, B);
end;

function TIniFile.AddSection(const Name: string): TIniSection;
begin
  if FCount = Length(FSections) then
    SetLength(FSections, FCount * 2 + 4);
  Result := TIniSection.Create;
  Result.Name := Name;
  FSections[FCount] := Result;
  Inc(FCount);
  { (FSections[0] has no name to find) }
  if (Length(FSlots) > 0) and (FCount > 1) then
  begin
    Inc(FUsed);
    if FUsed * 2 > Length(FSlots) then
      SetLength(FSlots, 0)
    else
      AddSlot(FSlots, Name, FCount - 1);
  end;
end;

{ the first section of this name, or -1 }
function TIniFile.FindSection(const Name: string): Integer;
  ensures (Result >= -1) and (Result < Length(FSections));
var
  I, P: Integer;
begin
  if FCount <= Linear then
  begin
    for I := 1 to FCount - 1 do
      if SameName(FSections[I].Name, Name) then
        exit(I);
    exit(-1);
  end;
  if Length(FSlots) = 0 then
  begin
    FUsed := FCount - 1;
    SetLength(FSlots, SlotCount(FUsed));
    for I := 1 to FCount - 1 do
      AddSlot(FSlots, FSections[I].Name, I);
  end;
  P := NameHash(Name) and (Length(FSlots) - 1);
  while FSlots[P] <> 0 do
  begin
    { (a section's number is never 0, so it is stored as it is) }
    if SameName(FSections[FSlots[P]].Name, Name) then
      exit(FSlots[P]);
    P := (P + 1) and (Length(FSlots) - 1);
  end;
  Result := -1;
end;

function TIniFile.FindKey(S: TIniSection; const Ident: string): Integer;
var
  I, P: Integer;
  Name: string;
begin
  Name := Trim(Ident);
  if Name = '' then
    exit(-1);
  if S.Count <= Linear then
  begin
    for I := 0 to S.Count - 1 do
      if S.Lines[I].Pair and SameName(S.Lines[I].Key, Name) then
        exit(I);
    exit(-1);
  end;
  if Length(S.Slots) = 0 then
  begin
    S.Used := 0;
    for I := 0 to S.Count - 1 do
      if S.Lines[I].Pair then
        Inc(S.Used);
    SetLength(S.Slots, SlotCount(S.Used));
    for I := 0 to S.Count - 1 do
      if S.Lines[I].Pair then
        AddSlot(S.Slots, S.Lines[I].Key, I + 1);
  end;
  P := NameHash(Name) and (Length(S.Slots) - 1);
  while S.Slots[P] <> 0 do
  begin
    if SameName(S.Lines[S.Slots[P] - 1].Key, Name) then
      exit(S.Slots[P] - 1);
    P := (P + 1) and (Length(S.Slots) - 1);
  end;
  Result := -1;
end;

procedure TIniFile.Reset;
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    FSections[I].Free;
  FCount := 0;
  SetLength(FSlots, 0);
  AddSection('');
end;

procedure TIniFile.Parse(Lines: TStrings);
var
  I, P: Integer;
  L: string;
  S: TIniSection;
begin
  Reset;
  S := FSections[0];
  I := 0;
  while I < Lines.Count do
  begin
    L := Lines[I];
    if (I = 0) and (Copy(L, 1, 3) = #$EF#$BB#$BF) then
      L := Copy(L, 4, Length(L));
    Inc(I);
    { a line whose last character is '\' goes on in the next }
    if ifoEscapeLineFeeds in Options then
      while (L <> '') and (L[Length(L)] = '\') and (I < Lines.Count) do
      begin
        L := Copy(L, 1, Length(L) - 1) + Lines[I];
        Inc(I);
      end;
    L := Trim(L);
    if L = '' then
      continue;
    if L[1] = ';' then
    begin
      if not (ifoStripComments in Options) then
        S.Insert(S.Count, '', L, False);
    end
    else if (L[1] = '[') and (L[Length(L)] = ']') then
      S := AddSection(Copy(L, 2, Length(L) - 2))
    else
    begin
      P := Pos('=', L);
      if P > 0 then
        S.Insert(S.Count, Trim(Copy(L, 1, P - 1)), Trim(Copy(L, P + 1, Length(L))), True)
      else if not (ifoStripInvalid in Options) then
        S.Insert(S.Count, '', L, False);
    end;
  end;
end;

procedure TIniFile.Format(Lines: TStrings);
var
  I, J, First: Integer;
  S: TIniSection;

  function IsComment(S: TIniSection; J: Integer): Boolean;
  begin
    Result := not S.Lines[J].Pair and (Copy(S.Lines[J].Value, 1, 1) = ';');
  end;

begin
  Lines.Clear;
  for I := 0 to FCount - 1 do
  begin
    S := FSections[I];
    if I > 0 then
      Lines.Add('[' + S.Name + ']');
    { the comments at its end belong to the next section: the blank line goes
      before them }
    First := S.Count;
    if I < FCount - 1 then
      while (First > 0) and IsComment(S, First - 1) do
        Dec(First);
    { unless the section holds nothing else }
    if (First = 0) and (I > 0) then
      First := S.Count;
    for J := 0 to S.Count - 1 do
    begin
      if (J = First) and (Lines.Count > 0) then
        Lines.Add('');
      if S.Lines[J].Pair then
        Lines.Add(S.Lines[J].Key + '=' + S.Lines[J].Value)
      else
        Lines.Add(S.Lines[J].Value);
    end;
    if (First = S.Count) and (I < FCount - 1) and (Lines.Count > 0) then
      Lines.Add('');
  end;
end;

procedure TIniFile.Load;
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    if (FileName <> '') and FileExists(FileName) then
      L.LoadFromFile(FileName);
    Parse(L);
  finally
    L.Free;
  end;
  FDirty := False;
end;

procedure TIniFile.UpdateFile;
var
  L: TStringList;
  Dir: string;
begin
  if FileName = '' then
    exit;
  L := TStringList.Create;
  try
    Format(L);
    Dir := ExtractFileDir(FileName);
    if (Dir <> '') and not DirectoryExists(Dir) then
      ForceDirectories(Dir);
    L.SaveToFile(FileName);
    FDirty := False;
  finally
    L.Free;
  end;
end;

procedure TIniFile.Changed;
begin
  FDirty := True;
  if not FCacheUpdates then
    UpdateFile;
end;

procedure TIniFile.SetCacheUpdates(Value: Boolean);
begin
  FCacheUpdates := Value;
  if FDirty and not Value then
    UpdateFile;
end;

function TIniFile.SectionExists(const Section: string): Boolean;
var
  I, J: Integer;
begin
  { it has a key }
  I := FindSection(Section);
  if I >= 0 then
    for J := 0 to FSections[I].Count - 1 do
      if FSections[I].Lines[J].Pair and (FSections[I].Lines[J].Key <> '') then
        exit(True);
  Result := False;
end;

function TIniFile.ValueExists(const Section, Ident: string): Boolean;
var
  I: Integer;
begin
  I := FindSection(Section);
  Result := (I >= 0) and (FindKey(FSections[I], Ident) >= 0);
end;

function TIniFile.ReadString(const Section, Ident, Default: string): string;
var
  I, K: Integer;
  V: string;
begin
  I := FindSection(Section);
  if I < 0 then
    exit(Default);
  K := FindKey(FSections[I], Ident);
  if K < 0 then
    exit(Default);
  V := FSections[I].Lines[K].Value;
  if (ifoStripQuotes in Options) and (Length(V) >= 2) and (V[1] in ['"', '''']) and
     (V[Length(V)] = V[1]) then
    V := Copy(V, 2, Length(V) - 2);
  Result := V;
end;

{ what would start another line cannot be written }
procedure CheckOneLine(const What, S: string);
begin
  if (Pos(#10, S) > 0) or (Pos(#13, S) > 0) then
    raise EIniFileException.Create('a line break in ' + What);
end;

procedure TIniFile.WriteString(const Section, Ident, Value: string);
var
  I, K, At: Integer;
  S: TIniSection;
  Name: string;
begin
  Name := Trim(Ident);
  if (Section = '') or (Name = '') then
    exit;
  CheckOneLine('a section name', Section);
  CheckOneLine('a key', Name);
  CheckOneLine('a value', Value);
  { a key that would be read back as something else }
  if (Pos('=', Name) > 0) or (Name[1] in [';', '[']) then
    raise EIniFileException.Create('not a valid key: ' + Name);
  if (ifoEscapeLineFeeds in Options) and (Value <> '') and
     (Value[Length(Value)] = '\') then
    raise EIniFileException.Create('a value cannot end in ''\'' with ifoEscapeLineFeeds');
  I := FindSection(Section);
  if I < 0 then
  begin
    S := AddSection(Section);
    S.Insert(0, Name, Value, True);
  end
  else
  begin
    S := FSections[I];
    K := FindKey(S, Name);
    if K >= 0 then
    begin
      if S.Lines[K].Value = Value then
        exit;
      S.Lines[K].Value := Value;
    end
    else
    begin
      { after the last key, before the comments that follow it }
      At := S.Count;
      while (At > 0) and not S.Lines[At - 1].Pair do
        Dec(At);
      if At = 0 then
        At := S.Count;
      S.Insert(At, Name, Value, True);
    end;
  end;
  Changed;
end;

procedure TIniFile.ReadSections(Strings: TStrings);
var
  I: Integer;
begin
  Strings.Clear;
  for I := 1 to FCount - 1 do
    Strings.Add(FSections[I].Name);
end;

procedure TIniFile.ReadSection(const Section: string; Strings: TStrings);
var
  I, J: Integer;
  S: TIniSection;
begin
  Strings.Clear;
  I := FindSection(Section);
  if I < 0 then
    exit;
  S := FSections[I];
  for J := 0 to S.Count - 1 do
    if S.Lines[J].Pair then
    begin
      if S.Lines[J].Key <> '' then
        Strings.Add(S.Lines[J].Key);
    end;
end;

procedure TIniFile.ReadSectionValues(const Section: string; Strings: TStrings);
var
  I, J: Integer;
  S: TIniSection;
begin
  Strings.Clear;
  I := FindSection(Section);
  if I < 0 then
    exit;
  S := FSections[I];
  for J := 0 to S.Count - 1 do
    if S.Lines[J].Pair and (S.Lines[J].Key <> '') then
      Strings.Add(S.Lines[J].Key + '=' + S.Lines[J].Value)
    else if Copy(S.Lines[J].Value, 1, 1) <> ';' then
      Strings.Add(S.Lines[J].Value);
end;

procedure TIniFile.ReadSectionRaw(const Section: string; Strings: TStrings);
var
  I, J: Integer;
  S: TIniSection;
begin
  Strings.Clear;
  I := FindSection(Section);
  if I < 0 then
    exit;
  S := FSections[I];
  for J := 0 to S.Count - 1 do
    if S.Lines[J].Pair then
      Strings.Add(S.Lines[J].Key + '=' + S.Lines[J].Value)
    else
      Strings.Add(S.Lines[J].Value);
end;

procedure TIniFile.EraseSection(const Section: string);
var
  I, J: Integer;
begin
  I := FindSection(Section);
  if I < 0 then
    exit;
  FSections[I].Free;
  for J := I to FCount - 2 do
    FSections[J] := FSections[J + 1];
  Dec(FCount);
  SetLength(FSlots, 0);
  Changed;
end;

procedure TIniFile.DeleteKey(const Section, Ident: string);
var
  I, K: Integer;
begin
  I := FindSection(Section);
  if I < 0 then
    exit;
  K := FindKey(FSections[I], Ident);
  if K < 0 then
    exit;
  FSections[I].Delete(K);
  Changed;
end;

{ --- TMemIniFile ----------------------------------------------------------- }

constructor TMemIniFile.Create(const AFileName: string; AOptions: TIniFileOptions);
begin
  inherited Create(AFileName, AOptions);
  CacheUpdates := True;
end;

procedure TMemIniFile.Clear;
begin
  Reset;
  FDirty := True;
end;

procedure TMemIniFile.GetStrings(List: TStrings);
begin
  Format(List);
end;

procedure TMemIniFile.SetStrings(List: TStrings);
begin
  Parse(List);
  FDirty := True;
end;

procedure TMemIniFile.Rename(const AFileName: string; Reload: Boolean);
begin
  FFileName := AFileName;
  if Reload then
    Load;
end;

end.
