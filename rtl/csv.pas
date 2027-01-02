{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ RFC 4180 CSV reader and writer.

  Supports:
    - Custom field delimiter (default ',')
    - Quoted fields containing delimiters, CR/LF newlines, and escaped '""'
    - Streaming row-by-row reading via TCsvReader.ReadRow
    - Whole-document helpers CsvParse and CsvFormat
    - Configurable line ending on TCsvWriter (default LF)

  Needs --mode=objfpc. }
unit csv;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses csv_needs_mode_objfpc;
{$ELSE}

uses SysUtils;

type
  ECsvError = class(Exception);
  TCsvRow = array of string;
  TCsvTable = array of TCsvRow;

  TCsvReader = class
  private
    FData: string;
    FPos: Integer;
    FLen: Integer;
    FDelimiter: Char;
    function ReadField(out Value: string; out RowEnd: Boolean): Boolean;
  public
    constructor Create(const Data: string; Delimiter: Char = ',');
    function ReadRow(out Row: TCsvRow): Boolean;
    function ReadAll: TCsvTable;
    procedure Reset;
    property Delimiter: Char read FDelimiter;
  end;

  TCsvWriter = class
  private
    FBuf: string;
    FDelimiter: Char;
    FLineEnding: string;
    function EscapeField(const S: string): string;
  public
    constructor Create(Delimiter: Char = ',');
    procedure WriteRow(const Fields: array of string);
    procedure Clear;
    function ToString: string;
    property Delimiter: Char read FDelimiter;
    property LineEnding: string read FLineEnding write FLineEnding;
  end;

function CsvParse(const Data: string; Delimiter: Char = ','): TCsvTable;
function CsvFormat(const Table: TCsvTable; Delimiter: Char = ','): string;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

constructor TCsvReader.Create(const Data: string; Delimiter: Char);
begin
  inherited Create;
  FData := Data;
  FLen := Length(Data);
  FPos := 1;
  FDelimiter := Delimiter;
end;

procedure TCsvReader.Reset;
begin
  FPos := 1;
end;

function TCsvReader.ReadField(out Value: string; out RowEnd: Boolean): Boolean;
var
  C: Char;
  StartPos: Integer;
begin
  Value := '';
  RowEnd := False;
  if FPos > FLen then
    exit(False);

  if FData[FPos] = '"' then
  begin
    Inc(FPos);
    while FPos <= FLen do
    begin
      C := FData[FPos];
      if C = '"' then
      begin
        if (FPos + 1 <= FLen) and (FData[FPos + 1] = '"') then
        begin
          Value := Value + '"';
          Inc(FPos, 2);
        end
        else
        begin
          Inc(FPos); { closing quote }
          break;
        end;
      end
      else
      begin
        Value := Value + C;
        Inc(FPos);
      end;
    end;
    if FPos > FLen then
      RowEnd := True
    else if FData[FPos] = FDelimiter then
      Inc(FPos)
    else if FData[FPos] = #13 then
    begin
      Inc(FPos);
      if (FPos <= FLen) and (FData[FPos] = #10) then
        Inc(FPos);
      RowEnd := True;
    end
    else if FData[FPos] = #10 then
    begin
      Inc(FPos);
      RowEnd := True;
    end
    else
      raise ECsvError.Create('unexpected character after closing quote in CSV');
    exit(True);
  end;

  StartPos := FPos;
  while (FPos <= FLen) and (FData[FPos] <> FDelimiter) and
        (FData[FPos] <> #13) and (FData[FPos] <> #10) do
    Inc(FPos);
  Value := Copy(FData, StartPos, FPos - StartPos);

  if FPos > FLen then
    RowEnd := True
  else if FData[FPos] = FDelimiter then
    Inc(FPos)
  else if FData[FPos] = #13 then
  begin
    Inc(FPos);
    if (FPos <= FLen) and (FData[FPos] = #10) then
      Inc(FPos);
    RowEnd := True;
  end
  else if FData[FPos] = #10 then
  begin
    Inc(FPos);
    RowEnd := True;
  end;
  Result := True;
end;

function TCsvReader.ReadRow(out Row: TCsvRow): Boolean;
var
  Field: string;
  RowEnd, HadDelim: Boolean;
  Count: Integer;
begin
  SetLength(Row, 0);
  if FPos > FLen then
    exit(False);

  Count := 0;
  repeat
    HadDelim := (FPos > 1) and (FPos <= FLen) and (FData[FPos - 1] = FDelimiter);
    if not ReadField(Field, RowEnd) then
    begin
      if (Count > 0) and HadDelim then
      begin
        SetLength(Row, Count + 1);
        Row[Count] := '';
        Inc(Count);
      end;
      break;
    end;
    SetLength(Row, Count + 1);
    Row[Count] := Field;
    Inc(Count);
    if (not RowEnd) and (FPos > FLen) then
    begin
      { Trailing delimiter at EOF produces a final empty field }
      SetLength(Row, Count + 1);
      Row[Count] := '';
      Inc(Count);
      RowEnd := True;
    end;
  until RowEnd;

  Result := Count > 0;
end;

function TCsvReader.ReadAll: TCsvTable;
var
  Row: TCsvRow;
  Count: Integer;
begin
  SetLength(Result, 0);
  Count := 0;
  while ReadRow(Row) do
  begin
    SetLength(Result, Count + 1);
    Result[Count] := Row;
    Inc(Count);
  end;
end;

constructor TCsvWriter.Create(Delimiter: Char);
begin
  inherited Create;
  FBuf := '';
  FDelimiter := Delimiter;
  FLineEnding := #10;
end;

function TCsvWriter.EscapeField(const S: string): string;
var
  I: Integer;
  NeedQuote: Boolean;
  C: Char;
begin
  NeedQuote := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if (C = FDelimiter) or (C = '"') or (C = #10) or (C = #13) then
    begin
      NeedQuote := True;
      break;
    end;
  end;
  if not NeedQuote then
    exit(S);
  Result := '"';
  for I := 1 to Length(S) do
  begin
    if S[I] = '"' then
      Result := Result + '""'
    else
      Result := Result + S[I];
  end;
  Result := Result + '"';
end;

procedure TCsvWriter.WriteRow(const Fields: array of string);
var
  I: Integer;
begin
  for I := 0 to High(Fields) do
  begin
    if I > 0 then
      FBuf := FBuf + FDelimiter;
    FBuf := FBuf + EscapeField(Fields[I]);
  end;
  FBuf := FBuf + FLineEnding;
end;

procedure TCsvWriter.Clear;
begin
  FBuf := '';
end;

function TCsvWriter.ToString: string;
begin
  Result := FBuf;
end;

function CsvParse(const Data: string; Delimiter: Char): TCsvTable;
var
  R: TCsvReader;
begin
  R := TCsvReader.Create(Data, Delimiter);
  try
    Result := R.ReadAll;
  finally
    R.Free;
  end;
end;

function CsvFormat(const Table: TCsvTable; Delimiter: Char): string;
var
  W: TCsvWriter;
  I: Integer;
begin
  W := TCsvWriter.Create(Delimiter);
  try
    for I := 0 to High(Table) do
      W.WriteRow(Table[I]);
    Result := W.ToString;
  finally
    W.Free;
  end;
end;

{$ENDIF}

end.
