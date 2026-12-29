{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Classes: TList, TStringList and the streams with Free Pascal's names
  and results. (TObjectList is in contnrs, as in Free Pascal.)
  Needs --mode=objfpc. }
unit classes;

{$H+}

interface

{$IFNDEF P3_OBJFPC}
uses classes_needs_mode_objfpc;
{$ELSE}

const
  MaxListSize = high(longint) div 16;

  { TFileStream.Create's mode: how to open, or'ed with what to share.
    No share mode locks nothing (unlike Free Pascal on Unix, where that
    is exclusive), as does fmShareDenyNone. The others:
    - Windows enforces them against every program.
    - Linux and macOS have advisory locks (flock), which stop only openers
      that ask for one: fmShareExclusive takes an exclusive lock;
      fmShareDenyWrite a shared one to read and an exclusive one to write,
      so a writer excludes other writers and such readers, as on Windows
      (Free Pascal takes a shared one for writers too); fmShareDenyRead
      none. }
  fmCreate = $FF00;
  fmOpenRead = 0;
  fmOpenWrite = 1;
  fmOpenReadWrite = 2;
  fmShareCompat = $00;
  fmShareExclusive = $10;
  fmShareDenyWrite = $20;
  fmShareDenyRead = $30;
  fmShareDenyNone = $40;

  { TStream.Seek's origin (or TSeekOrigin) }
  soFromBeginning = 0;
  soFromCurrent = 1;
  soFromEnd = 2;

type
  TPointerList = array[0..MaxListSize - 1] of pointer;
  PPointerList = ^TPointerList;
  TListSortCompare = function(Item1, Item2: pointer): longint;
  TNotifyEvent = procedure(Sender: TObject) of object;
  TListNotification = (lnAdded, lnExtracted, lnDeleted);
  TDuplicates = (dupIgnore, dupAccept, dupError);

  EListError = class(Exception);
  EStringListError = class(Exception);
  EStreamError = class(Exception);
  EFCreateError = class(EStreamError);
  EFOpenError = class(EStreamError);
  EFilerError = class(EStreamError);
  EReadError = class(EFilerError);
  EWriteError = class(EFilerError);

  TSeekOrigin = (soBeginning, soCurrent, soEnd);

  { A sequence of bytes with a position. Read and Write move what they can
    and return how much; ReadBuffer and WriteBuffer move all or raise. }
  TStream = class
  private
    function GetPosition: int64;
    procedure SetPosition(const Value: int64);
  protected
    function GetSize: int64; virtual;
    procedure SetSize(const NewSize: int64); virtual;
  public
    function Read(var Buffer; Count: longint): longint; virtual;
    function Write(const Buffer; Count: longint): longint; virtual;
    function Seek(const Offset: int64; Origin: TSeekOrigin): int64; overload; virtual;
    function Seek(Offset: longint; Origin: word): longint; overload;
    procedure ReadBuffer(var Buffer; Count: longint);
    procedure WriteBuffer(const Buffer; Count: longint);
    { Count bytes from Source's position; 0: all of Source, from its start }
    function CopyFrom(Source: TStream; Count: int64): int64;
    function ReadByte: byte;
    function ReadWord: word;
    function ReadDWord: cardinal;
    function ReadQWord: QWord;
    procedure WriteByte(b: byte);
    procedure WriteWord(w: word);
    procedure WriteDWord(d: cardinal);
    procedure WriteQWord(q: QWord);
    { a 4-byte length, then the characters }
    function ReadAnsiString: string;
    procedure WriteAnsiString(const S: string); virtual;
    property Position: int64 read GetPosition write SetPosition;
    property Size: int64 read GetSize write SetSize;
  end;

  { A stream over bytes held in memory }
  TCustomMemoryStream = class(TStream)
  private
    FData: array of byte;
    FCapacity: int64;       { the length of FData: Length is only a longint }
    FSize, FPosition: int64;
    function GetMemory: pointer;
    procedure Reserve(NewCapacity: int64);
    function WriteData(const Buffer; Count: longint): longint;
    procedure Resize(NewSize: int64);
  protected
    function GetSize: int64; override;
  public
    function Read(var Buffer; Count: longint): longint; override;
    function Seek(const Offset: int64; Origin: TSeekOrigin): int64; override;
    procedure SaveToStream(Stream: TStream);
    procedure SaveToFile(const FileName: string);
    { valid until the stream grows; nil while nothing was ever written }
    property Memory: pointer read GetMemory;
  end;

  TMemoryStream = class(TCustomMemoryStream)
  public
    procedure SetSize(const NewSize: int64); override;
    function Write(const Buffer; Count: longint): longint; override;
    procedure Clear;
    { The whole of Stream, replacing what is here. As in Free Pascal, the
      position stays, or moves back to the new end if it was past it. }
    procedure LoadFromStream(Stream: TStream);
    procedure LoadFromFile(const FileName: string);
  end;

  TStringStream = class(TCustomMemoryStream)
  private
    function GetDataString: string;
  protected
    procedure SetSize(const NewSize: int64); override;
  public
    constructor Create(const AString: string);
    function Write(const Buffer; Count: longint): longint; override;
    function ReadString(Count: longint): string;
    procedure WriteString(const AString: string);
    { as in Free Pascal: the characters only, with no length }
    procedure WriteAnsiString(const S: string); override;
    property DataString: string read GetDataString;
  end;

  { A file, unbuffered: what is written is the file's at once }
  TFileStream = class(TStream)
  private
    FFile: pointer;
    FHandle: longint;
    FMode: word;
    FFileName: string;
  protected
    procedure SetSize(const NewSize: int64); override;
  public
    constructor Create(const AFileName: string; Mode: word);
    destructor Destroy; override;
    function Read(var Buffer; Count: longint): longint; override;
    function Write(const Buffer; Count: longint): longint; override;
    function Seek(const Offset: int64; Origin: TSeekOrigin): int64; override;
    property FileName: string read FFileName;
    property Handle: longint read FHandle;
  end;

  TPersistent = class
  private
    procedure AssignError(Source: TPersistent);
  protected
    procedure AssignTo(Dest: TPersistent); virtual;
  public
    procedure Assign(Source: TPersistent); virtual;
  end;

  TList = class
  private
    FList: PPointerList;
    FCount, FCapacity: longint;
    function Get(Index: longint): pointer;
    procedure Put(Index: longint; Item: pointer);
    procedure SetCapacity(NewCapacity: longint);
    procedure SetCount(NewCount: longint);
    procedure CheckIndex(Index: longint);
    procedure Grow;
    procedure RemoveAt(Index: longint);
  protected
    procedure Notify(Ptr: pointer; Action: TListNotification); virtual;
  public
    destructor Destroy; override;
    function Add(Item: pointer): longint;
    procedure Clear; virtual;
    procedure Delete(Index: longint);
    procedure Exchange(Index1, Index2: longint);
    function Expand: TList;
    function Extract(Item: pointer): pointer;
    function First: pointer;
    function IndexOf(Item: pointer): longint;
    procedure Insert(Index: longint; Item: pointer);
    function Last: pointer;
    procedure Move(CurIndex, NewIndex: longint);
    function Remove(Item: pointer): longint;
    procedure Pack;
    procedure Sort(Compare: TListSortCompare);
    property Capacity: longint read FCapacity write SetCapacity;
    property Count: longint read FCount write SetCount;
    property Items[Index: longint]: pointer read Get write Put; default;
    property List: PPointerList read FList;
  end;

  TStrings = class(TPersistent)
  private
    FUpdateCount: longint;
    FDelimiter, FQuoteChar, FNameValueSeparator: char;
    FSpecialCharsInited, FStrictDelimiter: boolean;
    procedure CheckSpecialChars;
    function GetDelimiter: char;
    procedure SetDelimiter(c: char);
    function GetQuoteChar: char;
    procedure SetQuoteChar(c: char);
    function GetNameValueSeparator: char;
    procedure SetNameValueSeparator(c: char);
    function GetDelimited(d, q: char; strict: boolean): string;
    procedure SetDelimited(const AValue: string; d, q: char; strict: boolean);
    function GetDelimitedText: string;
    procedure SetDelimitedText(const AValue: string);
    function GetCommaText: string;
    procedure SetCommaText(const AValue: string);
    function GetName(Index: longint): string;
    function GetValue(const Name: string): string;
    procedure SetValue(const Name, Value: string);
    function GetValueFromIndex(Index: longint): string;
    procedure SetValueFromIndex(Index: longint; const Value: string);
    procedure SetTextStr(const Value: string);
  protected
    function GetTextStr: string; virtual;
    procedure Error(const Msg: string; Data: longint);
    function Get(Index: longint): string; virtual; abstract;
    function GetCapacity: longint; virtual;
    function GetCount: longint; virtual; abstract;
    function GetObject(Index: longint): TObject; virtual;
    procedure Put(Index: longint; const S: string); virtual;
    procedure PutObject(Index: longint; AObject: TObject); virtual;
    procedure SetCapacity(NewCapacity: longint); virtual;
    function DoCompareText(const s1, s2: string): longint; virtual;
    procedure SetUpdateState(Updating: boolean); virtual;
    property UpdateCount: longint read FUpdateCount;
  public
    function Add(const S: string): longint; virtual;
    function AddObject(const S: string; AObject: TObject): longint; virtual;
    function AddPair(const Name, Value: string): longint;
    procedure Append(const S: string);
    procedure AddStrings(TheStrings: TStrings); overload; virtual;
    procedure AddStrings(const TheStrings: array of string); overload;
    procedure Assign(Source: TPersistent); override;
    procedure BeginUpdate;
    procedure EndUpdate;
    procedure Clear; virtual; abstract;
    procedure Delete(Index: longint); virtual; abstract;
    function Equals(TheStrings: TStrings): boolean;
    procedure Exchange(Index1, Index2: longint); virtual;
    function IndexOf(const S: string): longint; virtual;
    function IndexOfName(const Name: string): longint; virtual;
    function IndexOfObject(AObject: TObject): longint; virtual;
    procedure Insert(Index: longint; const S: string); virtual; abstract;
    procedure InsertObject(Index: longint; const S: string; AObject: TObject);
    procedure LoadFromFile(const FileName: string); virtual;
    { from the stream's position to its end }
    procedure LoadFromStream(Stream: TStream); virtual;
    procedure SaveToStream(Stream: TStream); virtual;
    procedure Move(CurIndex, NewIndex: longint); virtual;
    procedure SaveToFile(const FileName: string); virtual;
    property Capacity: longint read GetCapacity write SetCapacity;
    property CommaText: string read GetCommaText write SetCommaText;
    property Count: longint read GetCount;
    property DelimitedText: string read GetDelimitedText write SetDelimitedText;
    property Delimiter: char read GetDelimiter write SetDelimiter;
    property Names[Index: longint]: string read GetName;
    property NameValueSeparator: char read GetNameValueSeparator write SetNameValueSeparator;
    property Objects[Index: longint]: TObject read GetObject write PutObject;
    property QuoteChar: char read GetQuoteChar write SetQuoteChar;
    property StrictDelimiter: boolean read FStrictDelimiter write FStrictDelimiter;
    property Strings[Index: longint]: string read Get write Put; default;
    property Text: string read GetTextStr write SetTextStr;
    property ValueFromIndex[Index: longint]: string read GetValueFromIndex write SetValueFromIndex;
    property Values[const Name: string]: string read GetValue write SetValue;
  end;

  TStringItem = record
    FStr: string;
    FObject: TObject;
  end;
  TStringItemList = array[0..MaxListSize - 1] of TStringItem;
  PStringItemList = ^TStringItemList;

  TStringList = class;
  TStringListSortCompare = function(List: TStringList; Index1, Index2: longint): longint;

  TStringList = class(TStrings)
  private
    FList: PStringItemList;
    FCount, FCapacity: longint;
    FDuplicates: TDuplicates;
    FCaseSensitive, FSorted, FOwnsObjects: boolean;
    FOnChange, FOnChanging: TNotifyEvent;
    procedure CheckIndex(Index: longint);
    procedure Grow;
    procedure ClearFrom(Index: longint);
    procedure InsertItem(Index: longint; const S: string; AObject: TObject);
    procedure ExchangeItems(Index1, Index2: longint);
    procedure QuickSort(L, R: longint; Compare: TStringListSortCompare);
    procedure IntroSort(L, R, depth: longint; Compare: TStringListSortCompare);
    procedure InsertionSort(L, R: longint; Compare: TStringListSortCompare);
    procedure HeapSort(L, R: longint; Compare: TStringListSortCompare);
    procedure SetSorted(Value: boolean);
    procedure SetCaseSensitive(Value: boolean);
  protected
    function Get(Index: longint): string; override;
    function GetCapacity: longint; override;
    function GetCount: longint; override;
    function GetObject(Index: longint): TObject; override;
    procedure Put(Index: longint; const S: string); override;
    procedure PutObject(Index: longint; AObject: TObject); override;
    procedure SetCapacity(NewCapacity: longint); override;
    function DoCompareText(const s1, s2: string): longint; override;
    function SameClassCompare(const s1, s2: string): longint;
    function GetTextStr: string; override;
    procedure SetUpdateState(Updating: boolean); override;
    procedure Changed; virtual;
    procedure Changing; virtual;
  public
    destructor Destroy; override;
    function Add(const S: string): longint; override;
    procedure Clear; override;
    procedure CustomSort(Compare: TStringListSortCompare);
    procedure Delete(Index: longint); override;
    procedure Exchange(Index1, Index2: longint); override;
    function Find(const S: string; var Index: longint): boolean; virtual;
    function IndexOf(const S: string): longint; override;
    function IndexOfName(const Name: string): longint; override;
    procedure Insert(Index: longint; const S: string); override;
    procedure Sort; virtual;
    property CaseSensitive: boolean read FCaseSensitive write SetCaseSensitive;
    property Duplicates: TDuplicates read FDuplicates write FDuplicates;
    property OnChange: TNotifyEvent read FOnChange write FOnChange;
    property OnChanging: TNotifyEvent read FOnChanging write FOnChanging;
    property OwnsObjects: boolean read FOwnsObjects write FOwnsObjects;
    property Sorted: boolean read FSorted write SetSorted;
  end;

{$ENDIF}

implementation

{$IFDEF P3_OBJFPC}

uses sysutils;

type
  { 16 bytes of a text at once (SIMD: SSE2, NEON) }
  TTextScan16 = vector[16] of byte;

{ The first LF or CR of p[i, n) (0-based), or n: 16 bytes at a time, then
  one by one }
function findLineBreak(const s: specialize TReadOnlySpan<char>; i, n: longint): longint;
var
  v: TTextScan16;
  mask: QWord;
begin
  while i <= n - 16 do
  begin
    v := VectorLoad(TTextScan16, s, i);
    mask := VectorMask((v = 10) or (v = 13));
    if mask <> 0 then
    begin
      findLineBreak := i + CountTrailingZeros(mask);
      exit;
    end;
    i := i + 16;
  end;
  while (i < n) and (s[i] <> #10) and (s[i] <> #13) do
    i := i + 1;
  findLineBreak := i;
end;

const
  SListIndexError = 'List index (';
  SOutOfBounds = ') out of bounds';
  SCapacityError = 'List capacity (';
  SExceeded = ') exceeded.';
  SSortedListError = 'Operation not allowed on sorted list';
  SDuplicateString = 'String list does not allow duplicates';
  SFindNeedsSortedList = 'Cannot use find on unsorted list';

type
  TByteArray = array[0..high(longint) - 1] of char;
  PByteArray = ^TByteArray;
  { C's size_t and ssize_t }
  TCSize = {$IFDEF CPU32} longint {$ELSE} int64 {$ENDIF};

function c_fopen(name, mode: pchar): pointer; cdecl; external name 'fopen';
function c_fclose(f: pointer): longint; cdecl; external name 'fclose';
function c_fread(p: pointer; size, n: TCSize; f: pointer): TCSize; cdecl; external name 'fread';
function c_fwrite(p: pointer; size, n: TCSize; f: pointer): TCSize; cdecl; external name 'fwrite';
function sys_strerror: pchar; cdecl; external name '__pas_sys_strerror';

{ TFileStream works on the descriptor of a FILE it never reads or writes
  through, so nothing is buffered. }
{$IFDEF MSWINDOWS}
function c_fileno(f: pointer): longint; cdecl; external name '_fileno';
function c_read(fd: longint; p: pointer; n: cardinal): longint; cdecl; external name '_read';
function c_write(fd: longint; p: pointer; n: cardinal): longint; cdecl; external name '_write';
function c_lseek(fd: longint; offset: int64; whence: longint): int64; cdecl; external name '_lseeki64';
function c_truncate(fd: longint; size: int64): longint; cdecl; external name '_chsize_s';
{ its share flags have the values of fmShareExclusive .. fmShareDenyNone }
function c_fsopen(name, mode: pchar; share: longint): pointer; cdecl; external name '_fsopen';
{$ELSE}
function c_fileno(f: pointer): longint; cdecl; external name 'fileno';
function c_read(fd: longint; p: pointer; n: TCSize): TCSize; cdecl; external name 'read';
function c_write(fd: longint; p: pointer; n: TCSize): TCSize; cdecl; external name 'write';
function c_lseek(fd: longint; offset: int64; whence: longint): int64; cdecl; external name 'lseek';
function c_truncate(fd: longint; size: int64): longint; cdecl; external name 'ftruncate';
function c_flock(fd, operation: longint): longint; cdecl; external name 'flock';
{$ENDIF}

{ The methods named Move and Delete hide the system's routines. }
procedure moveBytes(src, dst: pointer; n: int64);
begin
  unsafe
  if n > 0 then
    move(PByteArray(src)^[0], PByteArray(dst)^[0], n);
end;
end;

{ TStream }

const
  SReadError = 'Stream read error';
  SWriteError = 'Stream write error';
  CopyBlock = 65536;

function TStream.GetPosition: int64;
begin
  Result := Seek(int64(0), soCurrent);
end;

procedure TStream.SetPosition(const Value: int64);
begin
  Seek(Value, soBeginning);
end;

function TStream.GetSize: int64;
var
  at: int64;
begin
  at := Seek(int64(0), soCurrent);
  Result := Seek(int64(0), soEnd);
  Seek(at, soBeginning);
end;

procedure TStream.SetSize(const NewSize: int64);
begin
end;

function TStream.Read(var Buffer; Count: longint): longint;
begin
  Result := 0;
end;

function TStream.Write(const Buffer; Count: longint): longint;
begin
  Result := 0;
end;

function TStream.Seek(const Offset: int64; Origin: TSeekOrigin): int64;
begin
  Result := 0;
  raise EStreamError.Create(ClassName + ' cannot seek');
end;

function TStream.Seek(Offset: longint; Origin: word): longint;
var
  o: TSeekOrigin;
begin
  case Origin of
    soFromCurrent: o := soCurrent;
    soFromEnd: o := soEnd;
  else
    o := soBeginning;
  end;
  Result := Seek(int64(Offset), o);
end;

procedure TStream.ReadBuffer(var Buffer; Count: longint);
var
  p: PChar;
  done, n: longint;
begin
  p := PChar(@Buffer);
  done := 0;
  unsafe
    while done < Count do
    begin
      n := Read(p[done], Count - done);
      if n <= 0 then
        raise EReadError.Create(SReadError);
      done := done + n;
    end
  end;
end;

procedure TStream.WriteBuffer(const Buffer; Count: longint);
var
  p: PChar;
  done, n: longint;
begin
  p := PChar(@Buffer);
  done := 0;
  unsafe
    while done < Count do
    begin
      n := Write(p[done], Count - done);
      if n <= 0 then
        raise EWriteError.Create(SWriteError);
      done := done + n;
    end
  end;
end;

function TStream.CopyFrom(Source: TStream; Count: int64): int64;
var
  buf: array of byte;
  left: int64;
  n: longint;
begin
  if Count = 0 then
  begin
    Source.Position := 0;
    Count := Source.Size;
  end;
  Result := Count;
  buf := nil;
  SetLength(buf, CopyBlock);
  left := Count;
  while left > 0 do
  begin
    if left > CopyBlock then
      n := CopyBlock
    else
      n := longint(left);
    Source.ReadBuffer(buf[0], n);
    WriteBuffer(buf[0], n);
    left := left - n;
  end;
end;

function TStream.ReadByte: byte;
begin
  Result := 0;
  ReadBuffer(Result, sizeof(Result));
end;

function TStream.ReadWord: word;
begin
  Result := 0;
  ReadBuffer(Result, sizeof(Result));
end;

function TStream.ReadDWord: cardinal;
begin
  Result := 0;
  ReadBuffer(Result, sizeof(Result));
end;

function TStream.ReadQWord: QWord;
begin
  Result := 0;
  ReadBuffer(Result, sizeof(Result));
end;

procedure TStream.WriteByte(b: byte);
begin
  WriteBuffer(b, sizeof(b));
end;

procedure TStream.WriteWord(w: word);
begin
  WriteBuffer(w, sizeof(w));
end;

procedure TStream.WriteDWord(d: cardinal);
begin
  WriteBuffer(d, sizeof(d));
end;

procedure TStream.WriteQWord(q: QWord);
begin
  WriteBuffer(q, sizeof(q));
end;

function TStream.ReadAnsiString: string;
var
  len: longint;
begin
  ReadBuffer(len, sizeof(len));
  Result := '';
  if len > 0 then
  begin
    { before the allocation: a length that is not there }
    if len > Size - Position then
      raise EReadError.Create(SReadError);
    SetLength(Result, len);
    ReadBuffer(Result[1], len);
  end;
end;

procedure TStream.WriteAnsiString(const S: string);
var
  len: longint;
begin
  len := length(S);
  WriteBuffer(len, sizeof(len));
  if len > 0 then
    WriteBuffer(S[1], len);
end;

{ TCustomMemoryStream }

function TCustomMemoryStream.GetMemory: pointer;
begin
  if FCapacity = 0 then
    Result := nil
  else
    Result := @FData[0];
end;

function TCustomMemoryStream.GetSize: int64;
begin
  Result := FSize;
end;

procedure TCustomMemoryStream.Reserve(NewCapacity: int64);
var
  cap: int64;
begin
  cap := FCapacity;
  if NewCapacity <= cap then
    exit;
  if cap < 256 then
    cap := 256;
  while cap < NewCapacity do
    cap := cap * 2;
  SetLength(FData, cap);
  FCapacity := cap;
end;

function TCustomMemoryStream.Read(var Buffer; Count: longint): longint;
var
  n: int64;
begin
  Result := 0;
  if (FPosition < 0) or (FPosition >= FSize) or (Count <= 0) then
    exit;
  n := FSize - FPosition;
  if n > Count then
    n := Count;
  moveBytes(@FData[FPosition], @Buffer, n);
  FPosition := FPosition + n;
  Result := longint(n);
end;

function TCustomMemoryStream.WriteData(const Buffer; Count: longint): longint;
var
  last: int64;
begin
  Result := 0;
  if (FPosition < 0) or (Count <= 0) then
    exit;
  last := FPosition + Count;
  Reserve(last);
  unsafe
    { written past the end: zeros between }
    if FPosition > FSize then
      fillchar(FData[FSize], FPosition - FSize, 0);
  end;
  moveBytes(@Buffer, @FData[FPosition], Count);
  FPosition := last;
  if last > FSize then
    FSize := last;
  Result := Count;
end;

procedure TCustomMemoryStream.Resize(NewSize: int64);
var
  used: int64;
begin
  if NewSize < 0 then
    raise EStreamError.Create('Invalid stream size ' + IntToStr(NewSize));
  { the room that Reserve adds is zeros already }
  used := FCapacity;
  if used > NewSize then
    used := NewSize;
  Reserve(NewSize);
  unsafe
    if used > FSize then
      fillchar(FData[FSize], used - FSize, 0);
  end;
  FSize := NewSize;
  if FPosition > FSize then
    FPosition := FSize;
end;

function TCustomMemoryStream.Seek(const Offset: int64; Origin: TSeekOrigin): int64;
begin
  case Origin of
    soBeginning: FPosition := Offset;
    soCurrent: FPosition := FPosition + Offset;
    soEnd: FPosition := FSize + Offset;
  end;
  Result := FPosition;
end;

procedure TCustomMemoryStream.SaveToStream(Stream: TStream);
var
  done: int64;
  n: longint;
begin
  done := 0;
  while done < FSize do
  begin
    if FSize - done > CopyBlock then
      n := CopyBlock
    else
      n := longint(FSize - done);
    Stream.WriteBuffer(FData[done], n);
    done := done + n;
  end;
end;

procedure TCustomMemoryStream.SaveToFile(const FileName: string);
var
  f: TFileStream;
begin
  f := TFileStream.Create(FileName, fmCreate);
  try
    SaveToStream(f);
  finally
    f.Free;
  end;
end;

{ TMemoryStream }

procedure TMemoryStream.SetSize(const NewSize: int64);
begin
  Resize(NewSize);
end;

function TMemoryStream.Write(const Buffer; Count: longint): longint;
begin
  Result := WriteData(Buffer, Count);
end;

procedure TMemoryStream.Clear;
begin
  FData := nil;
  FCapacity := 0;
  FSize := 0;
  FPosition := 0;
end;

procedure TMemoryStream.LoadFromStream(Stream: TStream);
var
  n: int64;
  done: int64;
  part: longint;
begin
  if Stream = self then
    exit;
  Stream.Position := 0;
  n := Stream.Size;
  Resize(n);
  done := 0;
  while done < n do
  begin
    if n - done > CopyBlock then
      part := CopyBlock
    else
      part := longint(n - done);
    Stream.ReadBuffer(FData[done], part);
    done := done + part;
  end;
end;

procedure TMemoryStream.LoadFromFile(const FileName: string);
var
  f: TFileStream;
begin
  f := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    LoadFromStream(f);
  finally
    f.Free;
  end;
end;

{ TStringStream }

constructor TStringStream.Create(const AString: string);
begin
  WriteString(AString);
  FPosition := 0;
end;

procedure TStringStream.SetSize(const NewSize: int64);
begin
  Resize(NewSize);
end;

function TStringStream.Write(const Buffer; Count: longint): longint;
begin
  Result := WriteData(Buffer, Count);
end;

function TStringStream.GetDataString: string;
begin
  Result := '';
  if FSize > maxint then
    raise EStreamError.Create('A stream of ' + IntToStr(FSize) + ' bytes does not fit in a string');
  if FSize > 0 then
  begin
    SetLength(Result, FSize);
    moveBytes(@FData[0], @Result[1], FSize);
  end;
end;

function TStringStream.ReadString(Count: longint): string;
var
  n: int64;
begin
  Result := '';
  n := FSize - FPosition;
  if n > Count then
    n := Count;
  if (FPosition < 0) or (n <= 0) then
    exit;
  SetLength(Result, n);
  Read(Result[1], longint(n));
end;

procedure TStringStream.WriteString(const AString: string);
begin
  if length(AString) > 0 then
    WriteBuffer(AString[1], length(AString));
end;

procedure TStringStream.WriteAnsiString(const S: string);
begin
  WriteString(S);
end;

{ TFileStream }

constructor TFileStream.Create(const AFileName: string; Mode: word);
var
  how, why: string;
  share: longint;
  creating: boolean;
{$IFNDEF MSWINDOWS}
  lock: longint;
{$ENDIF}

  procedure Fail;
  begin
    why := StrPas(sys_strerror);
    unsafe
      if FFile <> nil then
        c_fclose(FFile);
    end;
    FFile := nil;
    if creating then
      raise EFCreateError.Create('Unable to create file "' + AFileName + '": ' + why);
    raise EFOpenError.Create('Unable to open file "' + AFileName + '": ' + why);
  end;

begin
  unsafe
  FFileName := AFileName;
  FHandle := -1;
  FFile := nil;
  FMode := Mode and 3;
  share := Mode and $F0;
  creating := Mode and fmCreate = fmCreate;
  if creating then
  begin
    FMode := fmOpenReadWrite;
    how := 'w+b';
  end
  else if FMode = fmOpenRead then
    how := 'rb'
  else
    how := 'r+b';
  if (how = 'rb') and DirectoryExists(AFileName) then
    raise EFOpenError.Create('Unable to open file "' + AFileName + '": it is a directory');
{$IFDEF MSWINDOWS}
  { a refused open, creating or not, leaves the file as it was }
  if share = 0 then
    share := fmShareDenyNone;
  FFile := c_fsopen(pchar(AFileName), pchar(how), share);
  if FFile = nil then
    Fail;
  FHandle := c_fileno(FFile);
{$ELSE}
  lock := 0;
  if (share = fmShareExclusive) or
     ((share = fmShareDenyWrite) and (FMode <> fmOpenRead)) then
    lock := 2                              { LOCK_EX }
  else if share = fmShareDenyWrite then
    lock := 1;                             { LOCK_SH }
  if creating and (lock <> 0) then
  begin
    { not truncated before the lock is ours: create it if missing ('ab'
      keeps what is there), and empty it afterwards }
    FFile := c_fopen(pchar(AFileName), 'ab');
    if FFile = nil then
      Fail;
    c_fclose(FFile);
    how := 'r+b';
  end;
  FFile := c_fopen(pchar(AFileName), pchar(how));
  if FFile = nil then
    Fail;
  FHandle := c_fileno(FFile);
  if lock <> 0 then
  begin
    if c_flock(FHandle, lock or 4) <> 0 then   { LOCK_NB: refused, not waited for }
      Fail;
    if creating and (c_truncate(FHandle, 0) <> 0) then
      Fail;
  end;
{$ENDIF}
end;
end;

destructor TFileStream.Destroy;
begin
  unsafe
    if FFile <> nil then
      c_fclose(FFile);
  end;
  inherited Destroy;
end;

function TFileStream.Read(var Buffer; Count: longint): longint;
begin
  Result := 0;
  if (Count <= 0) or (FMode = fmOpenWrite) then
    exit;
  unsafe
    Result := longint(c_read(FHandle, @Buffer, Count));
  end;
  if Result < 0 then
    Result := 0;
end;

function TFileStream.Write(const Buffer; Count: longint): longint;
begin
  Result := 0;
  if (Count <= 0) or (FMode = fmOpenRead) then
    exit;
  unsafe
    Result := longint(c_write(FHandle, @Buffer, Count));
  end;
  if Result < 0 then
    Result := 0;
end;

{ -1, and the position unchanged, for one before the start of the file }
function TFileStream.Seek(const Offset: int64; Origin: TSeekOrigin): int64;
begin
  unsafe
  Result := c_lseek(FHandle, Offset, ord(Origin));
end;
end;

{ The position becomes the new size, as in Free Pascal }
procedure TFileStream.SetSize(const NewSize: int64);
begin
  unsafe
    if (NewSize < 0) or (FMode = fmOpenRead) or (c_truncate(FHandle, NewSize) <> 0) then
      raise EStreamError.Create('Unable to set the size of "' + FFileName + '"');
  end;
  Seek(NewSize, soBeginning);
end;

{ TPersistent }

procedure TPersistent.AssignError(Source: TPersistent);
var
  name: string;
begin
  if Source = nil then
    name := 'Nil'
  else
    name := Source.ClassName;
  raise EConvertError.Create('Cannot assign a ' + name + ' to a ' + ClassName + '.');
end;

procedure TPersistent.AssignTo(Dest: TPersistent);
begin
  Dest.AssignError(Self);
end;

procedure TPersistent.Assign(Source: TPersistent);
begin
  if Source <> nil then
    Source.AssignTo(Self)
  else
    AssignError(nil);
end;

{ TList }

destructor TList.Destroy;
begin
  Clear;
  unsafe
    freemem(FList);
  end;
  inherited Destroy;
end;

procedure TList.Notify(Ptr: pointer; Action: TListNotification);
begin
end;

procedure TList.CheckIndex(Index: longint);
begin
  if (Index < 0) or (Index >= FCount) then
    raise EListError.Create(SListIndexError + IntToStr(Index) + SOutOfBounds);
end;

procedure TList.SetCapacity(NewCapacity: longint);
begin
  if (NewCapacity < FCount) or (NewCapacity > MaxListSize) then
    raise EListError.Create(SCapacityError + IntToStr(NewCapacity) + SExceeded);
  if NewCapacity = FCapacity then
    exit;
  unsafe
    reallocmem(FList, int64(NewCapacity) * sizeof(pointer));
  end;
  FCapacity := NewCapacity;
end;

procedure TList.Grow;
var
  step: longint;
begin
  if FCapacity > 127 then
    step := FCapacity shr 2
  else if FCapacity > 8 then
    step := 16
  else
    step := 4;
  SetCapacity(FCapacity + step);
end;

function TList.Expand: TList;
begin
  if FCount = FCapacity then
    Grow;
  Result := Self;
end;

procedure TList.SetCount(NewCount: longint);
var
  i: longint;
begin
  if NewCount > MaxListSize then
    raise EListError.Create('List count (' + IntToStr(NewCount) + SOutOfBounds);
  if NewCount > FCount then
  begin
    if NewCount > FCapacity then
      SetCapacity(NewCount);
    for i := FCount to NewCount - 1 do
      FList^[i] := nil;
    FCount := NewCount;
  end
  else
    for i := FCount - 1 downto NewCount do
      Delete(i);
end;

function TList.Get(Index: longint): pointer;
begin
  CheckIndex(Index);
  Result := FList^[Index];
end;

procedure TList.Put(Index: longint; Item: pointer);
var
  old: pointer;
begin
  CheckIndex(Index);
  old := FList^[Index];
  FList^[Index] := Item;
  if old <> nil then
    Notify(old, lnDeleted);
  if Item <> nil then
    Notify(Item, lnAdded);
end;

procedure TList.Insert(Index: longint; Item: pointer);
begin
  if (Index < 0) or (Index > FCount) then
    raise EListError.Create(SListIndexError + IntToStr(Index) + SOutOfBounds);
  if FCount = FCapacity then
    Grow;
  if Index < FCount then
    moveBytes(@FList^[Index], @FList^[Index + 1], int64(FCount - Index) * sizeof(pointer));
  FList^[Index] := Item;
  FCount := FCount + 1;
  if Item <> nil then
    Notify(Item, lnAdded);
end;

function TList.Add(Item: pointer): longint;
begin
  Result := FCount;
  Insert(FCount, Item);
end;

{ Takes the item out, without a notification. }
procedure TList.RemoveAt(Index: longint);
begin
  FCount := FCount - 1;
  if Index < FCount then
    moveBytes(@FList^[Index + 1], @FList^[Index], int64(FCount - Index) * sizeof(pointer));
  if (FCapacity > 256) and (FCount < FCapacity shr 2) then
    SetCapacity(FCapacity shr 1);
end;

procedure TList.Delete(Index: longint);
var
  item: pointer;
begin
  CheckIndex(Index);
  item := FList^[Index];
  RemoveAt(Index);
  if item <> nil then
    Notify(item, lnDeleted);
end;

{ From the last item down: each is taken out (Count is its index) and then
  notified, as Delete does; the capacity shrinks once at the end to what the
  halvings in RemoveAt would have left. }
procedure TList.Clear;
var
  item: pointer;
  cap: longint;
begin
  while FCount > 0 do
  begin
    FCount := FCount - 1;
    item := FList^[FCount];
    if item <> nil then
      Notify(item, lnDeleted);
  end;
  cap := FCapacity;
  while (cap > 256) and (FCount < cap shr 2) do
    cap := cap shr 1;
  SetCapacity(cap);
end;

procedure TList.Exchange(Index1, Index2: longint);
var
  t: pointer;
begin
  CheckIndex(Index1);
  CheckIndex(Index2);
  t := FList^[Index1];
  FList^[Index1] := FList^[Index2];
  FList^[Index2] := t;
end;

function TList.IndexOf(Item: pointer): longint;
var
  i: longint;
begin
  for i := 0 to FCount - 1 do
    if FList^[i] = Item then
      exit(i);
  Result := -1;
end;

function TList.Extract(Item: pointer): pointer;
var
  i: longint;
begin
  Result := nil;
  i := IndexOf(Item);
  if i >= 0 then
  begin
    Result := Item;
    RemoveAt(i);
    Notify(Item, lnExtracted);
  end;
end;

function TList.Remove(Item: pointer): longint;
begin
  Result := IndexOf(Item);
  if Result >= 0 then
    Delete(Result);
end;

function TList.First: pointer;
begin
  if FCount = 0 then
    Result := nil
  else
    Result := FList^[0];
end;

function TList.Last: pointer;
begin
  if FCount = 0 then
    Result := nil
  else
    Result := FList^[FCount - 1];
end;

procedure TList.Move(CurIndex, NewIndex: longint);
var
  item: pointer;
begin
  CheckIndex(CurIndex);
  CheckIndex(NewIndex);
  item := FList^[CurIndex];
  if NewIndex > CurIndex then
    moveBytes(@FList^[CurIndex + 1], @FList^[CurIndex], int64(NewIndex - CurIndex) * sizeof(pointer))
  else if NewIndex < CurIndex then
    moveBytes(@FList^[NewIndex], @FList^[NewIndex + 1], int64(CurIndex - NewIndex) * sizeof(pointer));
  FList^[NewIndex] := item;
end;

procedure TList.Pack;
var
  i, n: longint;
begin
  n := 0;
  for i := 0 to FCount - 1 do
    if FList^[i] <> nil then
    begin
      FList^[n] := FList^[i];
      n := n + 1;
    end;
  FCount := n;
end;

procedure quickSortPointers(List: PPointerList; L, R: longint; Compare: TListSortCompare);
var
  i, j: longint;
  p, t: pointer;
begin
  repeat
    i := L;
    j := R;
    p := List^[(L + R) div 2];
    repeat
      while Compare(p, List^[i]) > 0 do
        i := i + 1;
      while Compare(p, List^[j]) < 0 do
        j := j - 1;
      if i <= j then
      begin
        t := List^[i];
        List^[i] := List^[j];
        List^[j] := t;
        i := i + 1;
        j := j - 1;
      end;
    until i > j;
    if j - L < R - i then
    begin
      if L < j then
        quickSortPointers(List, L, j, Compare);
      L := i;
    end
    else
    begin
      if i < R then
        quickSortPointers(List, i, R, Compare);
      R := j;
    end;
  until L >= R;
end;

procedure TList.Sort(Compare: TListSortCompare);
begin
  if FCount > 1 then
    quickSortPointers(FList, 0, FCount - 1, Compare);
end;

{ TStrings }

procedure TStrings.Error(const Msg: string; Data: longint);
begin
  raise EStringListError.Create(Msg + IntToStr(Data) + SOutOfBounds);
end;

procedure TStrings.CheckSpecialChars;
begin
  if not FSpecialCharsInited then
  begin
    FQuoteChar := '"';
    FDelimiter := ',';
    FNameValueSeparator := '=';
    FSpecialCharsInited := true;
  end;
end;

function TStrings.GetDelimiter: char;
begin
  CheckSpecialChars;
  Result := FDelimiter;
end;

procedure TStrings.SetDelimiter(c: char);
begin
  CheckSpecialChars;
  FDelimiter := c;
end;

function TStrings.GetQuoteChar: char;
begin
  CheckSpecialChars;
  Result := FQuoteChar;
end;

procedure TStrings.SetQuoteChar(c: char);
begin
  CheckSpecialChars;
  FQuoteChar := c;
end;

function TStrings.GetNameValueSeparator: char;
begin
  CheckSpecialChars;
  Result := FNameValueSeparator;
end;

procedure TStrings.SetNameValueSeparator(c: char);
begin
  CheckSpecialChars;
  FNameValueSeparator := c;
end;

function TStrings.GetCapacity: longint;
begin
  Result := Count;
end;

procedure TStrings.SetCapacity(NewCapacity: longint);
begin
end;

function TStrings.GetObject(Index: longint): TObject;
begin
  Result := nil;
end;

procedure TStrings.PutObject(Index: longint; AObject: TObject);
begin
end;

procedure TStrings.Put(Index: longint; const S: string);
var
  obj: TObject;
begin
  obj := Objects[Index];
  Delete(Index);
  InsertObject(Index, S, obj);
end;

function TStrings.DoCompareText(const s1, s2: string): longint;
begin
  Result := CompareText(s1, s2);
end;

function TStrings.Add(const S: string): longint;
begin
  Result := Count;
  Insert(Result, S);
end;

function TStrings.AddObject(const S: string; AObject: TObject): longint;
begin
  Result := Add(S);
  Objects[Result] := AObject;
end;

function TStrings.AddPair(const Name, Value: string): longint;
begin
  CheckSpecialChars;
  Result := AddObject(Name + FNameValueSeparator + Value, nil);
end;

procedure TStrings.Append(const S: string);
begin
  Add(S);
end;

procedure TStrings.AddStrings(TheStrings: TStrings);
var
  i: longint;
begin
  BeginUpdate;
  try
    if Capacity < Count + TheStrings.Count then
      Capacity := Count + TheStrings.Count;
    for i := 0 to TheStrings.Count - 1 do
      AddObject(TheStrings[i], TheStrings.Objects[i]);
  finally
    EndUpdate;
  end;
end;

procedure TStrings.AddStrings(const TheStrings: array of string);
var
  i: longint;
begin
  BeginUpdate;
  try
    if Capacity < Count + length(TheStrings) then
      Capacity := Count + length(TheStrings);
    for i := 0 to high(TheStrings) do
      Add(TheStrings[i]);
  finally
    EndUpdate;
  end;
end;

procedure TStrings.Assign(Source: TPersistent);
var
  from: TStrings;
begin
  if Source is TStrings then
  begin
    from := TStrings(Source);
    BeginUpdate;
    try
      Clear;
      AddStrings(from);
    finally
      EndUpdate;
    end;
    from.CheckSpecialChars;
    FSpecialCharsInited := true;
    FQuoteChar := from.FQuoteChar;
    FDelimiter := from.FDelimiter;
    FNameValueSeparator := from.FNameValueSeparator;
    FStrictDelimiter := from.FStrictDelimiter;
  end
  else
    inherited Assign(Source);
end;

procedure TStrings.SetUpdateState(Updating: boolean);
begin
end;

procedure TStrings.BeginUpdate;
begin
  if FUpdateCount = 0 then
    SetUpdateState(true);
  FUpdateCount := FUpdateCount + 1;
end;

procedure TStrings.EndUpdate;
begin
  if FUpdateCount > 0 then
    FUpdateCount := FUpdateCount - 1;
  if FUpdateCount = 0 then
    SetUpdateState(false);
end;

function TStrings.Equals(TheStrings: TStrings): boolean;
var
  i: longint;
begin
  Result := Count = TheStrings.Count;
  if Result then
    for i := 0 to Count - 1 do
      if Strings[i] <> TheStrings[i] then
        exit(false);
end;

procedure TStrings.Exchange(Index1, Index2: longint);
var
  obj: TObject;
  s: string;
begin
  BeginUpdate;
  try
    obj := Objects[Index1];
    s := Strings[Index1];
    Objects[Index1] := Objects[Index2];
    Strings[Index1] := Strings[Index2];
    Objects[Index2] := obj;
    Strings[Index2] := s;
  finally
    EndUpdate;
  end;
end;

function TStrings.IndexOf(const S: string): longint;
var
  i: longint;
begin
  for i := 0 to Count - 1 do
    if DoCompareText(Strings[i], S) = 0 then
      exit(i);
  Result := -1;
end;

function TStrings.IndexOfName(const Name: string): longint;
var
  i, p: longint;
  s: string;
begin
  CheckSpecialChars;
  for i := 0 to Count - 1 do
  begin
    s := Strings[i];
    p := pos(FNameValueSeparator, s);
    if (p > 0) and (DoCompareText(copy(s, 1, p - 1), Name) = 0) then
      exit(i);
  end;
  Result := -1;
end;

function TStrings.IndexOfObject(AObject: TObject): longint;
var
  i: longint;
begin
  for i := 0 to Count - 1 do
    if Objects[i] = AObject then
      exit(i);
  Result := -1;
end;

procedure TStrings.InsertObject(Index: longint; const S: string; AObject: TObject);
begin
  Insert(Index, S);
  Objects[Index] := AObject;
end;

procedure TStrings.Move(CurIndex, NewIndex: longint);
var
  obj: TObject;
  s: string;
begin
  if CurIndex <> NewIndex then
  begin
    BeginUpdate;
    try
      s := Strings[CurIndex];
      obj := Objects[CurIndex];
      Delete(CurIndex);
      InsertObject(NewIndex, s, obj);
    finally
      EndUpdate;
    end;
  end;
end;

function TStrings.GetName(Index: longint): string;
var
  s: string;
  p: longint;
begin
  CheckSpecialChars;
  s := Strings[Index];
  p := pos(FNameValueSeparator, s);
  if p > 0 then
    Result := copy(s, 1, p - 1)
  else
    Result := '';
end;

function TStrings.GetValueFromIndex(Index: longint): string;
var
  s: string;
  p: longint;
begin
  CheckSpecialChars;
  s := Strings[Index];
  p := pos(FNameValueSeparator, s);
  if p > 0 then
    Result := copy(s, p + 1, high(longint))
  else
    Result := s;
end;

procedure TStrings.SetValueFromIndex(Index: longint; const Value: string);
begin
  if Value = '' then
    Delete(Index)
  else
  begin
    if Index < 0 then
      Index := Add('');
    CheckSpecialChars;
    Strings[Index] := GetName(Index) + FNameValueSeparator + Value;
  end;
end;

function TStrings.GetValue(const Name: string): string;
var
  i: longint;
begin
  i := IndexOfName(Name);
  if i < 0 then
    Result := ''
  else
    Result := GetValueFromIndex(i);
end;

procedure TStrings.SetValue(const Name, Value: string);
var
  i: longint;
begin
  CheckSpecialChars;
  i := IndexOfName(Name);
  if i < 0 then
    Add(Name + FNameValueSeparator + Value)
  else
    Strings[i] := Name + FNameValueSeparator + Value;
end;

function TStrings.GetTextStr: string;
var
  i, n, total, le, p, len: longint;
  s, eol: string;
  buf: array of char;
begin
  n := Count;
  Result := '';
  eol := LineEnding;
  le := length(eol);
  total := 0;
  for i := 0 to n - 1 do
    total := total + length(Strings[i]) + le;
  if total = 0 then
    exit;
  SetLength(buf, total);
  p := 0;
  for i := 0 to n - 1 do
  begin
    s := Strings[i];
    len := length(s);
    if len > 0 then
      SpanCopy(s, buf[p..p + len - 1]);
    p := p + len;
    if le > 0 then
      SpanCopy(eol, buf[p..p + le - 1]);
    p := p + le;
  end;
  Result := SpanToString(buf);
end;

{ Lines end with LF, CR or CR LF; a last end of line makes no empty line. }
procedure TStrings.SetTextStr(const Value: string);
var
  i, start: longint;
begin
  BeginUpdate;
  try
    Clear;
    i := 1;
    while i <= length(Value) do
    begin
      start := i;
      i := findLineBreak(Value, i - 1, length(Value)) + 1;
      Add(copy(Value, start, i - start));
      if (i <= length(Value)) and (Value[i] = #13) then
        i := i + 1;
      if (i <= length(Value)) and (Value[i] = #10) and
         ((i = 1) or (Value[i - 1] <> #13) or (i - 1 >= start)) then
        i := i + 1;
    end;
  finally
    EndUpdate;
  end;
end;

function TStrings.GetDelimited(d, q: char; strict: boolean): string;
var
  breaks: set of char;
  i, j, k, n, total, qs, slen: longint;
  s: string;
  quote: array of boolean;
  buf: array of char;
begin
  if strict then
    breaks := [#0, q, d]
  else
    breaks := [#0..' ', q, d];
  n := Count;
  { pass 1: which items need quotes, and the size of the result }
  quote := nil;
  SetLength(quote, n);
  total := 0;
  for i := 0 to n - 1 do
  begin
    s := Strings[i];
    qs := 0;
    for j := 1 to length(s) do
    begin
      if s[j] in breaks then
        quote[i] := true;
      if s[j] = q then
        qs := qs + 1;
    end;
    total := total + length(s);
    if quote[i] then
      total := total + 2 + qs;
  end;
  if n > 1 then
    total := total + n - 1;
  if (total = 0) and (n = 1) then
  begin
    Result := q + q;
    exit;
  end;
  if total = 0 then
  begin
    Result := '';
    exit;
  end;
  { pass 2: written once }
  SetLength(buf, total);
  k := 0;
  for i := 0 to n - 1 do
  begin
    s := Strings[i];
    if quote[i] then
    begin
      buf[k] := q;
      k := k + 1;
      for j := 1 to length(s) do
      begin
        buf[k] := s[j];
        k := k + 1;
        if s[j] = q then
        begin
          buf[k] := q;
          k := k + 1;
        end;
      end;
      buf[k] := q;
      k := k + 1;
    end
    else
    begin
      slen := length(s);
      if slen > 0 then
      begin
        SpanCopy(s, buf[k..k + slen - 1]);
        k := k + slen;
      end;
    end;
    if i < n - 1 then
    begin
      buf[k] := d;
      k := k + 1;
    end;
  end;
  Result := SpanToString(buf);
end;

procedure TStrings.SetDelimited(const AValue: string; d, q: char; strict: boolean);
var
  i, j, n: longint;
  notFirst: boolean;
begin
  BeginUpdate;
  try
  Clear;
  n := length(AValue);
  i := 1;
  notFirst := false;
  while i <= n do
  begin
    if notFirst and (AValue[i] = d) then
      i := i + 1;
    if not strict then
      while (i <= n) and (AValue[i] <= ' ') do
        i := i + 1;
    if i > n then
    begin
      if notFirst then
        Add('');
    end
    else if AValue[i] = q then
    begin
      j := i + 1;
      while (j <= n) and ((AValue[j] <> q) or ((j < n) and (AValue[j + 1] = q))) do
        if AValue[j] = q then
          j := j + 2
        else
          j := j + 1;
      Add(StringReplace(copy(AValue, i + 1, j - i - 1), q + q, q, [rfReplaceAll]));
      i := j + 1;
    end
    else
    begin
      j := i;
      while (j <= n) and (AValue[j] <> d) and (strict or (AValue[j] > ' ')) do
        j := j + 1;
      Add(copy(AValue, i, j - i));
      i := j;
    end;
    if not strict then
      while (i <= n) and (AValue[i] <= ' ') do
        i := i + 1;
    notFirst := true;
  end;
  finally
    EndUpdate;
  end;
end;

function TStrings.GetDelimitedText: string;
begin
  CheckSpecialChars;
  Result := GetDelimited(FDelimiter, FQuoteChar, FStrictDelimiter);
end;

procedure TStrings.SetDelimitedText(const AValue: string);
begin
  CheckSpecialChars;
  SetDelimited(AValue, FDelimiter, FQuoteChar, FStrictDelimiter);
end;

function TStrings.GetCommaText: string;
begin
  Result := GetDelimited(',', '"', false);
end;

procedure TStrings.SetCommaText(const AValue: string);
begin
  SetDelimited(AValue, ',', '"', false);
end;

{ Read in blocks (fgetc would take the file's lock for every character),
  each line ending with LF, CR or CR LF, as SetTextStr splits them: a last
  end of line makes no empty line. A line begun in one block and ended in
  a later one is carried in part. }
procedure TStrings.LoadFromFile(const FileName: string);
const
  BlockSize = 65536;
var
  f: pointer;
  buf: array of char;
  got, i, j, start: int64;
  part: string;
  pendingLine, afterCR: boolean;
  c: char;

  { buf[start .. upto - 1], after what part holds }
  function piece(upto: int64): string;
  begin
    if upto > start then
      Result := SpanToString(buf[start..upto - 1])
    else
      Result := '';
    if part <> '' then
      Result := part + Result;
  end;

begin
  unsafe
  f := c_fopen(pchar(FileName), 'rb');
  if f = nil then
    raise EFOpenError.Create('Unable to open file "' + FileName + '": ' + StrPas(sys_strerror));
  buf := nil;
  BeginUpdate;
  try
    Clear;
    SetLength(buf, BlockSize);
    part := '';
    pendingLine := false;
    afterCR := false;
    got := c_fread(@buf[0], 1, BlockSize, f);
    while got > 0 do
    begin
      start := 0;
      i := 0;
      while i < got do
      begin
        if afterCR and (buf[i] = #10) then
        begin
          afterCR := false;
          i := i + 1;
          start := i;
          continue;
        end;
        { the next line break (16 bytes at a time) }
        j := findLineBreak(buf, longint(i), longint(got));
        if j > i then
        begin
          afterCR := false;
          pendingLine := true;
        end;
        if j >= got then
          i := got
        else
        begin
          c := buf[j];
          Add(piece(j));
          part := '';
          pendingLine := false;
          afterCR := c = #13;
          start := j + 1;
          i := j + 1;
        end;
      end;
      if start < got then
        part := piece(got);
      got := c_fread(@buf[0], 1, BlockSize, f);
    end;
    if pendingLine then
      Add(part);
  finally
    c_fclose(f);
    EndUpdate;
  end;
end;
end;

{ The lines are joined into one block of 64 KiB (from getmem, a task's
  coroutine stack may not hold it) and written whole: one c_fwrite for a
  full block, instead of a string and a locked write per line. The
  written bytes are the same: every line, then LineEnding
  (docs/classes-review.md CL-10). }
procedure TStrings.SaveToFile(const FileName: string);
const
  BlockSize = 65536;
var
  f: pointer;
  buf, src, pe: PChar;
  eol: string;
  i, at, len, le, n, j: longint;
  s: string;
begin
  unsafe
  f := c_fopen(pchar(FileName), 'wb');
  if f = nil then
    raise EFCreateError.Create('Unable to create file "' + FileName + '": ' + StrPas(sys_strerror));
  buf := nil;
  try
    getmem(buf, BlockSize);
    eol := LineEnding;
    le := length(eol);
    pe := PChar(eol);
    at := 0;
    for i := 0 to Count - 1 do
    begin
      s := Strings[i];
      len := length(s);
      src := PChar(s);
      j := 0;
      while j < len do
      begin
        n := BlockSize - at;
        if n > len - j then
          n := len - j;
        moveBytes(PChar(src + j), PChar(buf + at), n);
        at := at + n;
        j := j + n;
        if at = BlockSize then
        begin
          c_fwrite(buf, 1, BlockSize, f);
          at := 0;
        end;
      end;
      for j := 1 to le do
      begin
        buf[at] := pe[j - 1];
        at := at + 1;
        if at = BlockSize then
        begin
          c_fwrite(buf, 1, BlockSize, f);
          at := 0;
        end;
      end;
    end;
    if at > 0 then
      c_fwrite(buf, 1, at, f);
  finally
    freemem(buf);
    c_fclose(f);
  end;
end;
end;

{ TStringList }

procedure TStrings.LoadFromStream(Stream: TStream);
var
  data: string;
  chunk: array of char;
  n: longint;
begin
  data := '';
  chunk := nil;
  SetLength(chunk, CopyBlock);
  n := Stream.Read(chunk[0], CopyBlock);
  while n > 0 do
  begin
    data := data + SpanToString(chunk[0..n - 1]);
    n := Stream.Read(chunk[0], CopyBlock);
  end;
  SetTextStr(data);
end;

procedure TStrings.SaveToStream(Stream: TStream);
var
  data: string;
begin
  data := Text;
  if length(data) > 0 then
    Stream.WriteBuffer(data[1], length(data));
end;

destructor TStringList.Destroy;
begin
  ClearFrom(0);
  unsafe
    freemem(FList);
  end;
  inherited Destroy;
end;

procedure TStringList.CheckIndex(Index: longint);
begin
  if (Index < 0) or (Index >= FCount) then
    Error(SListIndexError, Index);
end;

{ Frees the items from Index on. }
procedure TStringList.ClearFrom(Index: longint);
var
  i: longint;
begin
  for i := Index to FCount - 1 do
  begin
    FList^[i].FStr := '';
    if FOwnsObjects then
      FList^[i].FObject.Free;
  end;
  if Index < FCount then
    FCount := Index;
end;

procedure TStringList.SetCapacity(NewCapacity: longint);
begin
  if (NewCapacity < 0) or (NewCapacity > MaxListSize) then
    raise EStringListError.Create(SCapacityError + IntToStr(NewCapacity) + SExceeded);
  if NewCapacity < FCount then
    ClearFrom(NewCapacity);
  unsafe
    reallocmem(FList, int64(NewCapacity) * sizeof(TStringItem));
  end;
  FCapacity := NewCapacity;
end;

procedure TStringList.Grow;
begin
  if FCapacity >= 256 then
    SetCapacity(FCapacity + FCapacity div 4)
  else if FCapacity = 0 then
    SetCapacity(4)
  else
    SetCapacity(FCapacity * 4);
end;

function TStringList.GetCapacity: longint;
begin
  Result := FCapacity;
end;

function TStringList.GetCount: longint;
begin
  Result := FCount;
end;

function TStringList.Get(Index: longint): string;
begin
  CheckIndex(Index);
  Result := FList^[Index].FStr;
end;

procedure TStringList.Put(Index: longint; const S: string);
begin
  if FSorted then
    raise EStringListError.Create(SSortedListError);
  CheckIndex(Index);
  Changing;
  FList^[Index].FStr := S;
  Changed;
end;

function TStringList.GetObject(Index: longint): TObject;
begin
  CheckIndex(Index);
  Result := FList^[Index].FObject;
end;

procedure TStringList.PutObject(Index: longint; AObject: TObject);
begin
  CheckIndex(Index);
  Changing;
  FList^[Index].FObject := AObject;
  Changed;
end;

function TStringList.SameClassCompare(const s1, s2: string): longint;
begin
  if FCaseSensitive then
    Result := CompareStr(s1, s2)
  else
    Result := CompareText(s1, s2);
end;

function TStringList.DoCompareText(const s1, s2: string): longint;
begin
  Result := SameClassCompare(s1, s2);
end;

procedure TStringList.Changed;
begin
  if (FUpdateCount = 0) and Assigned(FOnChange) then
    FOnChange(Self);
end;

procedure TStringList.Changing;
begin
  if (FUpdateCount = 0) and Assigned(FOnChanging) then
    FOnChanging(Self);
end;

procedure TStringList.SetUpdateState(Updating: boolean);
begin
  if Updating then
    Changing
  else
    Changed;
end;

procedure TStringList.InsertItem(Index: longint; const S: string; AObject: TObject);
begin
  Changing;
  if FCount = FCapacity then
    Grow;
  unsafe
    if Index < FCount then
      moveBytes(@FList^[Index], @FList^[Index + 1], int64(FCount - Index) * sizeof(TStringItem));
    { the slot holds a moved or never-used item: it owns nothing }
    fillchar(FList^[Index], sizeof(TStringItem), 0);
    FList^[Index].FStr := S;
    FList^[Index].FObject := AObject;
  end;
  FCount := FCount + 1;
  Changed;
end;

function TStringList.Find(const S: string; var Index: longint): boolean;
var
  L, R, I, c: longint;
begin
  Result := false;
  Index := -1;
  if not FSorted then
    raise EListError.Create(SFindNeedsSortedList);
  L := 0;
  R := FCount - 1;
  while L <= R do
  begin
    I := L + (R - L) div 2;
    if ClassType = TStringList then
      c := SameClassCompare(S, FList^[I].FStr)
    else
      c := DoCompareText(S, FList^[I].FStr);
    if c > 0 then
      L := I + 1
    else
    begin
      R := I - 1;
      if c = 0 then
      begin
        Result := true;
        if FDuplicates <> dupAccept then
          L := I;
      end;
    end;
  end;
  Index := L;
end;

{ Unsorted: a scan of the items themselves, not of Strings[i] (a virtual
  call and a copy of each string, as TStrings.IndexOf does). }
function TStringList.IndexOf(const S: string): longint;
var
  i: longint;
begin
  if not FSorted then
  begin
    for i := 0 to FCount - 1 do
      if ClassType = TStringList then
      begin
        if SameClassCompare(FList^[i].FStr, S) = 0 then
          exit(i);
      end
      else if DoCompareText(FList^[i].FStr, S) = 0 then
        exit(i);
    Result := -1;
  end
  else if not Find(S, Result) then
    Result := -1;
end;

{ Scans the items themselves (not Strings[i]). A TStringList itself
  compares in place: a name is Name when the separator first comes right
  after length(Name) characters and those are Name (case-sensitively or
  not), which is when CompareStr / CompareText of copy(s, 1, p - 1) and
  Name is 0, without the copy. A descendant may override DoCompareText:
  it gets the copy, as in TStrings. }
{ The lines are added up and copied in place (docs/classes-review.md CL-3),
  now through PChars made once (CL-8); a descendant takes TStrings' way,
  through Strings[i]. }
function TStringList.GetTextStr: string;
var
  i, total, le, p, len: longint;
  eol: string;
  buf: array of char;
begin
  if ClassType <> TStringList then
    exit(inherited GetTextStr);
  eol := LineEnding;
  le := length(eol);
  total := 0;
  for i := 0 to FCount - 1 do
    total := total + length(FList^[i].FStr) + le;
  if total = 0 then
    exit('');
  SetLength(buf, total);
  p := 0;
  for i := 0 to FCount - 1 do
  begin
    len := length(FList^[i].FStr);
    if len > 0 then
      SpanCopy(FList^[i].FStr, buf[p..p + len - 1]);
    p := p + len;
    if le > 0 then
      SpanCopy(eol, buf[p..p + le - 1]);
    p := p + le;
  end;
  Result := SpanToString(buf);
end;

function TStringList.IndexOfName(const Name: string): longint;
var
  i, k, n: longint;
  sep, a, b: char;
  same: boolean;
begin
  CheckSpecialChars;
  sep := FNameValueSeparator;
  if ClassType <> TStringList then
  begin
    for i := 0 to FCount - 1 do
    begin
      k := pos(sep, FList^[i].FStr);
      if (k > 0) and (DoCompareText(copy(FList^[i].FStr, 1, k - 1), Name) = 0) then
        exit(i);
    end;
    exit(-1);
  end;
  n := length(Name);
  for i := 0 to FCount - 1 do
    if (length(FList^[i].FStr) > n) and (FList^[i].FStr[n + 1] = sep) then
    begin
      same := true;
      for k := 1 to n do
      begin
        a := FList^[i].FStr[k];
        b := Name[k];
        if a = sep then
          same := false
        else if a <> b then
        begin
          if not FCaseSensitive then
          begin
            if (a >= 'A') and (a <= 'Z') then
              a := chr(ord(a) + 32);
            if (b >= 'A') and (b <= 'Z') then
              b := chr(ord(b) + 32);
          end;
          if a <> b then
            same := false;
        end;
        if not same then
          break;
      end;
      if same then
        exit(i);
    end;
  Result := -1;
end;

function TStringList.Add(const S: string): longint;
begin
  Result := FCount;
  if FSorted and Find(S, Result) then
    case FDuplicates of
      dupIgnore: exit;
      dupError: raise EStringListError.Create(SDuplicateString);
      dupAccept: ;
    end;
  InsertItem(Result, S, nil);
end;

procedure TStringList.Insert(Index: longint; const S: string);
begin
  if FSorted then
    raise EStringListError.Create(SSortedListError);
  if (Index < 0) or (Index > FCount) then
    Error(SListIndexError, Index);
  InsertItem(Index, S, nil);
end;

procedure TStringList.Delete(Index: longint);
begin
  CheckIndex(Index);
  Changing;
  FList^[Index].FStr := '';
  if FOwnsObjects then
    FList^[Index].FObject.Free;
  FCount := FCount - 1;
  if Index < FCount then
    moveBytes(@FList^[Index + 1], @FList^[Index], int64(FCount - Index) * sizeof(TStringItem));
  Changed;
end;

procedure TStringList.Clear;
begin
  if FCount = 0 then
  begin
    SetCapacity(0);
    exit;
  end;
  Changing;
  ClearFrom(0);
  SetCapacity(0);
  Changed;
end;

{ The two items' bytes trade places: each slot's string moves, whole, to
  the other, so no reference count changes (a TStringItem copy would add
  and release references three times). }
procedure TStringList.ExchangeItems(Index1, Index2: longint);
var
  t: record { TStringItem's layout, uncounted }
    FStr, FObject: pointer;
  end;
begin
  moveBytes(@FList^[Index1], @t, sizeof(TStringItem));
  moveBytes(@FList^[Index2], @FList^[Index1], sizeof(TStringItem));
  moveBytes(@t, @FList^[Index2], sizeof(TStringItem));
end;

procedure TStringList.Exchange(Index1, Index2: longint);
begin
  CheckIndex(Index1);
  CheckIndex(Index2);
  Changing;
  ExchangeItems(Index1, Index2);
  Changed;
end;

{ Items L..R in order. Hoare's partition around the first item (the median of
  three moved there), stopping on equal items, so many equal keys split the
  range in halves (the old partition made them O(n^2)); the larger side is
  looped on, the smaller recursed into; ranges of 12 or fewer are sorted by
  insertion; past 2 log2(n) levels the range is heap sorted. }
procedure TStringList.QuickSort(L, R: longint; Compare: TStringListSortCompare);
var
  depth, n: longint;
begin
  n := R - L + 1;
  depth := 0;
  while n > 1 do
  begin
    depth := depth + 2;
    n := n shr 1;
  end;
  IntroSort(L, R, depth, Compare);
end;

procedure TStringList.InsertionSort(L, R: longint; Compare: TStringListSortCompare);
var
  i, j: longint;
begin
  for i := L + 1 to R do
  begin
    j := i;
    while (j > L) and (Compare(Self, j - 1, j) > 0) do
    begin
      ExchangeItems(j - 1, j);
      j := j - 1;
    end;
  end;
end;

procedure TStringList.HeapSort(L, R: longint; Compare: TStringListSortCompare);
var
  n, i, root, child: longint;

  procedure sift(start, count: longint);
  begin
    root := start;
    while true do
    begin
      child := 2 * root + 1;
      if child >= count then
        break;
      if (child + 1 < count) and (Compare(Self, L + child, L + child + 1) < 0) then
        child := child + 1;
      if Compare(Self, L + root, L + child) >= 0 then
        break;
      ExchangeItems(L + root, L + child);
      root := child;
    end;
  end;

begin
  n := R - L + 1;
  for i := (n - 2) div 2 downto 0 do
    sift(i, n);
  for i := n - 1 downto 1 do
  begin
    ExchangeItems(L, L + i);
    sift(0, i);
  end;
end;

procedure TStringList.IntroSort(L, R, depth: longint; Compare: TStringListSortCompare);
var
  m, i, j: longint;
begin
  while R - L > 12 do
  begin
    if depth = 0 then
    begin
      HeapSort(L, R, Compare);
      exit;
    end;
    depth := depth - 1;
    { the median of the first, middle and last items goes first }
    m := L + (R - L) div 2;
    if Compare(Self, m, L) < 0 then ExchangeItems(m, L);
    if Compare(Self, R, m) < 0 then
    begin
      ExchangeItems(R, m);
      if Compare(Self, m, L) < 0 then ExchangeItems(m, L);
    end;
    ExchangeItems(L, m);
    i := L;
    j := R + 1;
    while true do
    begin
      i := i + 1;
      while (i <= R) and (Compare(Self, i, L) < 0) do
        i := i + 1;
      j := j - 1;
      while (j > L) and (Compare(Self, j, L) > 0) do
        j := j - 1;
      if i >= j then
        break;
      ExchangeItems(i, j);
    end;
    ExchangeItems(L, j);
    if j - L < R - j then
    begin
      IntroSort(L, j - 1, depth, Compare);
      L := j + 1;
    end
    else
    begin
      IntroSort(j + 1, R, depth, Compare);
      R := j - 1;
    end;
  end;
  InsertionSort(L, R, Compare);
end;

procedure TStringList.CustomSort(Compare: TStringListSortCompare);
begin
  if (not FSorted) and (FCount > 1) then
  begin
    Changing;
    QuickSort(0, FCount - 1, Compare);
    Changed;
  end;
end;

function compareItems(List: TStringList; Index1, Index2: longint): longint;
begin
  { (a plain TStringList: the compare is a direct call the compiler can see
    through, so the strings need no hold) }
  if List.ClassType = TStringList then
    Result := List.SameClassCompare(List.FList^[Index1].FStr, List.FList^[Index2].FStr)
  else
    Result := List.DoCompareText(List.FList^[Index1].FStr, List.FList^[Index2].FStr);
end;

procedure TStringList.Sort;
begin
  CustomSort(@compareItems);
end;

procedure TStringList.SetSorted(Value: boolean);
begin
  if FSorted <> Value then
  begin
    if Value then
      Sort;
    FSorted := Value;
  end;
end;

procedure TStringList.SetCaseSensitive(Value: boolean);
begin
  if FCaseSensitive <> Value then
  begin
    FCaseSensitive := Value;
    if FSorted then
    begin
      FSorted := false;
      Sort;
      FSorted := true;
    end;
  end;
end;

{$ENDIF}

end.
