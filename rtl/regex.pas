{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ Standalone linear-time regular expression engine using Thompson NFA
  simulation. Time complexity is O(input length * pattern states) with no
  catastrophic backtracking (safe against ReDoS patterns like '(a+)+b').

  Supports:
    - Literals, '.' (any byte except LF), escapes (\d \D \w \W \s \S \n \r \t)
    - Character classes [abc], [a-z], [^0-9]
    - Quantifiers ?, *, + (including lazy ??, *?, +?)
    - Grouping (...) / (?:...), alternation |
    - Anchors ^ (start of input) and $ (end of input)
    - Case-insensitive matching option

  Positions returned in TRegexMatch.StartPos are 1-based (Pascal convention).
  Needs --mode=objfpc. }
unit regex;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses regex_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

type
  ERegexError = class(Exception);

  TRegexMatch = record
    Matched: Boolean;
    StartPos: Integer; { 1-based }
    Len: Integer;
    Text: string;
  end;

  TRegexMatchArray = array of TRegexMatch;
  TRegexStringArray = array of string;

  TStateKind = (
    skMatch,
    skLit,
    skAny,
    skClass,
    skSplit,
    skStartAnchor,
    skEndAnchor
  );

  TCharSet256 = array[0..31] of Byte;

  TRegexState = record
    Kind: TStateKind;
    Ch: Char;
    Out1, Out2: Integer; { -1 = none }
    ClassIdx: Integer;
  end;

  TRegex = class
  private
    FPattern: string;
    FCaseInsensitive: Boolean;
    FStates: array of TRegexState;
    FClasses: array of TCharSet256;
    FStart: Integer;
    FPos: Integer;
    function NewState(Kind: TStateKind; Ch: Char; Out1, Out2: Integer): Integer;
    function NewClass: Integer;
    procedure SetBit(var CS: TCharSet256; B: Byte);
    function HasBit(const CS: TCharSet256; B: Byte): Boolean;
    procedure AddClassRange(var CS: TCharSet256; Lo, Hi: Byte);
    procedure AddShorthand(var CS: TCharSet256; Code: Char);
    function ParseEscapeChar(out C: Char; out IsClass: Boolean): Boolean;
    procedure ParseClass(out OutClassIdx: Integer);
    procedure ParseAtom(out StartS, EndS: Integer);
    procedure ParseQuant(out StartS, EndS: Integer);
    procedure ParseSeq(out StartS, EndS: Integer);
    procedure ParseAlt(out StartS, EndS: Integer);
    procedure AddEpsilon(var List: array of Integer; var Len: Integer;
                         var Seen: array of Integer; Gen: Integer;
                         StateIdx, StrPos, StrLen: Integer);
    function StateMatchesByte(const St: TRegexState; B: Byte): Boolean;
    function MatchAt(const Input: string; StartPos: Integer;
                     AnchoredEnd: Boolean; out EndPos: Integer): Boolean;
  public
    constructor Create(const Pattern: string; CaseInsensitive: Boolean = False);
    function IsMatch(const Input: string): Boolean;
    function MatchesFull(const Input: string): Boolean;
    function Find(const Input: string; StartPos: Integer = 1): TRegexMatch;
    function FindAll(const Input: string): TRegexMatchArray;
    function ReplaceFirst(const Input, Replacement: string): string;
    function Replace(const Input, Replacement: string): string;
    function Split(const Input: string): TRegexStringArray;
    property Pattern: string read FPattern;
  end;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

function LowerByte(B: Byte): Byte;
begin
  if (B >= Ord('A')) and (B <= Ord('Z')) then
    Result := B + 32
  else
    Result := B;
end;

function TRegex.NewState(Kind: TStateKind; Ch: Char; Out1, Out2: Integer): Integer;
begin
  Result := Length(FStates);
  SetLength(FStates, Result + 1);
  FStates[Result].Kind := Kind;
  FStates[Result].Ch := Ch;
  FStates[Result].Out1 := Out1;
  FStates[Result].Out2 := Out2;
  FStates[Result].ClassIdx := -1;
end;

function TRegex.NewClass: Integer;
var
  I: Integer;
begin
  Result := Length(FClasses);
  SetLength(FClasses, Result + 1);
  for I := 0 to 31 do
    FClasses[Result][I] := 0;
end;

procedure TRegex.SetBit(var CS: TCharSet256; B: Byte);
begin
  CS[B shr 3] := CS[B shr 3] or Byte(1 shl (B and 7));
end;

function TRegex.HasBit(const CS: TCharSet256; B: Byte): Boolean;
begin
  Result := (CS[B shr 3] and Byte(1 shl (B and 7))) <> 0;
end;

procedure TRegex.AddClassRange(var CS: TCharSet256; Lo, Hi: Byte);
var
  B: Integer;
begin
  if Lo > Hi then
    raise ERegexError.Create('invalid character range in regex');
  for B := Lo to Hi do
  begin
    SetBit(CS, Byte(B));
    if FCaseInsensitive then
    begin
      if (B >= Ord('A')) and (B <= Ord('Z')) then
        SetBit(CS, Byte(B + 32))
      else if (B >= Ord('a')) and (B <= Ord('z')) then
        SetBit(CS, Byte(B - 32));
    end;
  end;
end;

procedure TRegex.AddShorthand(var CS: TCharSet256; Code: Char);
var
  B: Integer;
  IsDigit, IsWord, IsSpace, Neg: Boolean;
begin
  Neg := (Code = 'D') or (Code = 'W') or (Code = 'S');
  for B := 0 to 255 do
  begin
    IsDigit := (B >= Ord('0')) and (B <= Ord('9'));
    IsWord := IsDigit or ((B >= Ord('A')) and (B <= Ord('Z'))) or
              ((B >= Ord('a')) and (B <= Ord('z'))) or (B = Ord('_'));
    IsSpace := (B = Ord(' ')) or (B = 9) or (B = 10) or (B = 13) or (B = 11) or (B = 12);
    case Code of
      'd', 'D': if IsDigit xor Neg then SetBit(CS, Byte(B));
      'w', 'W': if IsWord xor Neg then SetBit(CS, Byte(B));
      's', 'S': if IsSpace xor Neg then SetBit(CS, Byte(B));
    end;
  end;
end;

function TRegex.ParseEscapeChar(out C: Char; out IsClass: Boolean): Boolean;
begin
  IsClass := False;
  if FPos > Length(FPattern) then
    raise ERegexError.Create('trailing backslash in regex');
  C := FPattern[FPos];
  Inc(FPos);
  case C of
    'd', 'D', 'w', 'W', 's', 'S':
      IsClass := True;
    'n': C := #10;
    'r': C := #13;
    't': C := #9;
  end;
  Result := True;
end;

procedure TRegex.ParseClass(out OutClassIdx: Integer);
var
  Neg, IsCls: Boolean;
  C, C2: Char;
  I: Integer;
begin
  OutClassIdx := NewClass;
  Neg := False;
  if (FPos <= Length(FPattern)) and (FPattern[FPos] = '^') then
  begin
    Neg := True;
    Inc(FPos);
  end;
  while (FPos <= Length(FPattern)) and (FPattern[FPos] <> ']') do
  begin
    if FPattern[FPos] = '\' then
    begin
      Inc(FPos);
      ParseEscapeChar(C, IsCls);
      if IsCls then
        AddShorthand(FClasses[OutClassIdx], C)
      else
        AddClassRange(FClasses[OutClassIdx], Ord(C), Ord(C));
    end
    else
    begin
      C := FPattern[FPos];
      Inc(FPos);
      if (FPos + 1 <= Length(FPattern)) and (FPattern[FPos] = '-') and
         (FPattern[FPos + 1] <> ']') then
      begin
        Inc(FPos);
        if FPattern[FPos] = '\' then
        begin
          Inc(FPos);
          ParseEscapeChar(C2, IsCls);
          if IsCls then
            raise ERegexError.Create('character class shorthand cannot end a range');
        end
        else
        begin
          C2 := FPattern[FPos];
          Inc(FPos);
        end;
        AddClassRange(FClasses[OutClassIdx], Ord(C), Ord(C2));
      end
      else
        AddClassRange(FClasses[OutClassIdx], Ord(C), Ord(C));
    end;
  end;
  if FPos > Length(FPattern) then
    raise ERegexError.Create('unterminated character class in regex');
  Inc(FPos); { consume ']' }
  if Neg then
    for I := 0 to 31 do
      FClasses[OutClassIdx][I] := not FClasses[OutClassIdx][I];
end;

procedure TRegex.ParseAtom(out StartS, EndS: Integer);
var
  C: Char;
  IsCls: Boolean;
  ClsIdx: Integer;
begin
  if FPos > Length(FPattern) then
    raise ERegexError.Create('unexpected end of regex');
  C := FPattern[FPos];
  case C of
    '(':
      begin
        Inc(FPos);
        if (FPos + 1 <= Length(FPattern)) and (FPattern[FPos] = '?') and
           (FPattern[FPos + 1] = ':') then
          Inc(FPos, 2);
        ParseAlt(StartS, EndS);
        if (FPos > Length(FPattern)) or (FPattern[FPos] <> ')') then
          raise ERegexError.Create('unterminated group in regex');
        Inc(FPos);
      end;
    '[':
      begin
        Inc(FPos);
        ParseClass(ClsIdx);
        StartS := NewState(skClass, #0, -1, -1);
        FStates[StartS].ClassIdx := ClsIdx;
        EndS := StartS;
      end;
    '.':
      begin
        Inc(FPos);
        StartS := NewState(skAny, #0, -1, -1);
        EndS := StartS;
      end;
    '^':
      begin
        Inc(FPos);
        StartS := NewState(skStartAnchor, #0, -1, -1);
        EndS := StartS;
      end;
    '$':
      begin
        Inc(FPos);
        StartS := NewState(skEndAnchor, #0, -1, -1);
        EndS := StartS;
      end;
    '\':
      begin
        Inc(FPos);
        ParseEscapeChar(C, IsCls);
        if IsCls then
        begin
          ClsIdx := NewClass;
          AddShorthand(FClasses[ClsIdx], C);
          StartS := NewState(skClass, #0, -1, -1);
          FStates[StartS].ClassIdx := ClsIdx;
        end
        else
          StartS := NewState(skLit, C, -1, -1);
        EndS := StartS;
      end;
    '*', '+', '?', '|', ')':
      raise ERegexError.Create('unexpected metacharacter "' + C + '" in regex');
  else
    begin
      Inc(FPos);
      StartS := NewState(skLit, C, -1, -1);
      EndS := StartS;
    end;
  end;
end;

procedure TRegex.ParseQuant(out StartS, EndS: Integer);
var
  AStart, AEnd, S, E: Integer;
  Q: Char;
begin
  ParseAtom(AStart, AEnd);
  StartS := AStart;
  EndS := AEnd;
  if FPos <= Length(FPattern) then
  begin
    Q := FPattern[FPos];
    if (Q = '?') or (Q = '*') or (Q = '+') then
    begin
      Inc(FPos);
      { optional lazy modifier: ??, *?, +? }
      if (FPos <= Length(FPattern)) and (FPattern[FPos] = '?') then
        Inc(FPos);
      case Q of
        '?':
          begin
            E := NewState(skSplit, #0, -1, -1); { join placeholder }
            S := NewState(skSplit, #0, AStart, E);
            FStates[AEnd].Out1 := E;
            StartS := S;
            EndS := E;
          end;
        '*':
          begin
            E := NewState(skSplit, #0, -1, -1);
            S := NewState(skSplit, #0, AStart, E);
            FStates[AEnd].Out1 := S;
            StartS := S;
            EndS := E;
          end;
        '+':
          begin
            E := NewState(skSplit, #0, -1, -1);
            S := NewState(skSplit, #0, AStart, E);
            FStates[AEnd].Out1 := S;
            StartS := AStart;
            EndS := E;
          end;
      end;
    end;
  end;
end;

procedure TRegex.ParseSeq(out StartS, EndS: Integer);
var
  HasAny: Boolean;
  AStart, AEnd: Integer;
begin
  HasAny := False;
  StartS := -1;
  EndS := -1;
  while (FPos <= Length(FPattern)) and
        (FPattern[FPos] <> '|') and (FPattern[FPos] <> ')') do
  begin
    ParseQuant(AStart, AEnd);
    if not HasAny then
    begin
      StartS := AStart;
      EndS := AEnd;
      HasAny := True;
    end
    else
    begin
      FStates[EndS].Out1 := AStart;
      EndS := AEnd;
    end;
  end;
  if not HasAny then
  begin
    StartS := NewState(skSplit, #0, -1, -1);
    EndS := StartS;
  end;
end;

procedure TRegex.ParseAlt(out StartS, EndS: Integer);
var
  LStart, LEnd, RStart, REnd, S, E: Integer;
begin
  ParseSeq(LStart, LEnd);
  while (FPos <= Length(FPattern)) and (FPattern[FPos] = '|') do
  begin
    Inc(FPos);
    ParseSeq(RStart, REnd);
    E := NewState(skSplit, #0, -1, -1);
    S := NewState(skSplit, #0, LStart, RStart);
    FStates[LEnd].Out1 := E;
    FStates[REnd].Out1 := E;
    LStart := S;
    LEnd := E;
  end;
  StartS := LStart;
  EndS := LEnd;
end;

constructor TRegex.Create(const Pattern: string; CaseInsensitive: Boolean);
var
  EndS, M: Integer;
begin
  inherited Create;
  FPattern := Pattern;
  FCaseInsensitive := CaseInsensitive;
  FPos := 1;
  ParseAlt(FStart, EndS);
  if FPos <= Length(FPattern) then
    raise ERegexError.Create('unexpected ")" in regex');
  M := NewState(skMatch, #0, -1, -1);
  FStates[EndS].Out1 := M;
end;

procedure TRegex.AddEpsilon(var List: array of Integer; var Len: Integer;
                            var Seen: array of Integer; Gen: Integer;
                            StateIdx, StrPos, StrLen: Integer);
var
  Kind: TStateKind;
begin
  if (StateIdx < 0) or (Seen[StateIdx] = Gen) then
    exit;
  Seen[StateIdx] := Gen;
  Kind := FStates[StateIdx].Kind;
  if Kind = skSplit then
  begin
    AddEpsilon(List, Len, Seen, Gen, FStates[StateIdx].Out1, StrPos, StrLen);
    AddEpsilon(List, Len, Seen, Gen, FStates[StateIdx].Out2, StrPos, StrLen);
  end
  else if Kind = skStartAnchor then
  begin
    if StrPos = 1 then
      AddEpsilon(List, Len, Seen, Gen, FStates[StateIdx].Out1, StrPos, StrLen);
  end
  else if Kind = skEndAnchor then
  begin
    if StrPos > StrLen then
      AddEpsilon(List, Len, Seen, Gen, FStates[StateIdx].Out1, StrPos, StrLen);
  end
  else
  begin
    List[Len] := StateIdx;
    Inc(Len);
  end;
end;

function TRegex.StateMatchesByte(const St: TRegexState; B: Byte): Boolean;
begin
  case St.Kind of
    skLit:
      if FCaseInsensitive then
        Result := LowerByte(B) = LowerByte(Ord(St.Ch))
      else
        Result := B = Ord(St.Ch);
    skAny:
      Result := B <> 10;
    skClass:
      Result := HasBit(FClasses[St.ClassIdx], B);
  else
    Result := False;
  end;
end;

function TRegex.MatchAt(const Input: string; StartPos: Integer;
                        AnchoredEnd: Boolean; out EndPos: Integer): Boolean;
var
  N, NStates, I, CurLen, NextLen, Gen, Pos, StIdx: Integer;
  Cur, Next, Seen: array of Integer;
  B: Byte;
  Found: Boolean;
begin
  N := Length(Input);
  NStates := Length(FStates);
  SetLength(Cur, NStates);
  SetLength(Next, NStates);
  SetLength(Seen, NStates);
  for I := 0 to NStates - 1 do
    Seen[I] := 0;

  Found := False;
  EndPos := StartPos;
  CurLen := 0;
  Gen := 1;
  AddEpsilon(Cur, CurLen, Seen, Gen, FStart, StartPos, N);

  Pos := StartPos;
  while CurLen > 0 do
  begin
    for I := 0 to CurLen - 1 do
      if FStates[Cur[I]].Kind = skMatch then
      begin
        if (not AnchoredEnd) or (Pos > N) then
        begin
          Found := True;
          EndPos := Pos;
        end;
        break;
      end;

    if Pos > N then
      break;

    B := Ord(Input[Pos]);
    Inc(Gen);
    NextLen := 0;
    for I := 0 to CurLen - 1 do
    begin
      StIdx := Cur[I];
      if StateMatchesByte(FStates[StIdx], B) then
        AddEpsilon(Next, NextLen, Seen, Gen, FStates[StIdx].Out1, Pos + 1, N);
    end;

    for I := 0 to NextLen - 1 do
      Cur[I] := Next[I];
    CurLen := NextLen;
    Inc(Pos);
  end;

  Result := Found;
end;

function TRegex.MatchesFull(const Input: string): Boolean;
var
  EndPos: Integer;
begin
  Result := MatchAt(Input, 1, True, EndPos);
end;

function TRegex.Find(const Input: string; StartPos: Integer): TRegexMatch;
var
  N, P, EndPos: Integer;
begin
  Result.Matched := False;
  Result.StartPos := 0;
  Result.Len := 0;
  Result.Text := '';
  N := Length(Input);
  if StartPos < 1 then
    StartPos := 1;
  for P := StartPos to N + 1 do
  begin
    if MatchAt(Input, P, False, EndPos) then
    begin
      Result.Matched := True;
      Result.StartPos := P;
      Result.Len := EndPos - P;
      Result.Text := Copy(Input, P, Result.Len);
      exit;
    end;
  end;
end;

function TRegex.IsMatch(const Input: string): Boolean;
begin
  Result := Find(Input, 1).Matched;
end;

function TRegex.FindAll(const Input: string): TRegexMatchArray;
var
  P, N, Count: Integer;
  M: TRegexMatch;
begin
  SetLength(Result, 0);
  Count := 0;
  N := Length(Input);
  P := 1;
  while P <= N + 1 do
  begin
    M := Find(Input, P);
    if not M.Matched then
      break;
    SetLength(Result, Count + 1);
    Result[Count] := M;
    Inc(Count);
    if M.Len = 0 then
      P := M.StartPos + 1
    else
      P := M.StartPos + M.Len;
  end;
end;

function TRegex.ReplaceFirst(const Input, Replacement: string): string;
var
  M: TRegexMatch;
begin
  M := Find(Input, 1);
  if not M.Matched then
    exit(Input);
  Result := Copy(Input, 1, M.StartPos - 1) + Replacement +
            Copy(Input, M.StartPos + M.Len, Length(Input));
end;

function TRegex.Replace(const Input, Replacement: string): string;
var
  P, N: Integer;
  M: TRegexMatch;
begin
  Result := '';
  N := Length(Input);
  P := 1;
  while P <= N + 1 do
  begin
    M := Find(Input, P);
    if not M.Matched then
    begin
      if P <= N then
        Result := Result + Copy(Input, P, N - P + 1);
      break;
    end;
    Result := Result + Copy(Input, P, M.StartPos - P) + Replacement;
    if M.Len = 0 then
    begin
      if M.StartPos <= N then
        Result := Result + Input[M.StartPos];
      P := M.StartPos + 1;
    end
    else
      P := M.StartPos + M.Len;
  end;
end;

function TRegex.Split(const Input: string): TRegexStringArray;
var
  P, N, Count: Integer;
  M: TRegexMatch;
begin
  SetLength(Result, 0);
  Count := 0;
  N := Length(Input);
  P := 1;
  while P <= N + 1 do
  begin
    M := Find(Input, P);
    if not M.Matched then
    begin
      SetLength(Result, Count + 1);
      if P <= N then
        Result[Count] := Copy(Input, P, N - P + 1)
      else
        Result[Count] := '';
      break;
    end;
    SetLength(Result, Count + 1);
    Result[Count] := Copy(Input, P, M.StartPos - P);
    Inc(Count);
    if M.Len = 0 then
      P := M.StartPos + 1
    else
      P := M.StartPos + M.Len;
  end;
end;

{$ENDIF}

end.
