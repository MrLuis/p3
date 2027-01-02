{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's SysUtils: Free Pascal's names and results, on ansistrings. Written
  in the Turbo dialect so that every mode with units can use it. In --mode=objfpc conversion failures
  raise EConvertError (predeclared, as Exception is); in --mode=tp, where
  there are no exceptions, they are runtime errors. The two-parameter
  BoolToStr needs --mode=objfpc (overloading). What differs between
  operating systems is in the runtime (runtime/sys.c). }
unit sysutils;

{$H+}

interface

{ (cpu and simdscan: for the 32-byte AVX2 passes inside; the library lists
  every unit it needs here, for programs compiled with -fseparate-units) }
uses cpu, simdscan;

const
{$IFDEF MSWINDOWS}
  PathDelim = '\';
  DirectorySeparator = '\';
  DriveDelim = ':';
  DriveSeparator = ':';
  PathSep = ';';
  PathSeparator = ';';
  LineEnding = #13#10;
  sLineBreak = #13#10;
{$ELSE}
  PathDelim = '/';
  DirectorySeparator = '/';
  DriveDelim = '';
  DriveSeparator = '';
  PathSep = ':';
  PathSeparator = ':';
  LineEnding = #10;
  sLineBreak = #10;
{$ENDIF}

type
  TSysCharSet = set of char;
  TReplaceFlag = (rfReplaceAll, rfIgnoreCase);
  TReplaceFlags = set of TReplaceFlag;
  TDateTime = double;
{$IFDEF P3_OBJFPC}
  TBytes = array of Byte;
{$ENDIF}

{ integers }
function IntToStr(value: int64): string;
{$IFDEF P3_OBJFPC}
function IntToStr(value: qword): string;
{$ENDIF}
function UIntToStr(value: qword): string;
function IntToHex(value: int64; digits: longint): string;
{$IFDEF P3_OBJFPC}
function IntToHex(value: longint; digits: longint): string;
{$ENDIF}
function StrToInt(const s: string): longint;
function StrToInt64(const s: string): int64;
function StrToIntDef(const s: string; def: longint): longint;
function StrToInt64Def(const s: string; def: int64): int64;
function TryStrToInt(const s: string; var value: longint): boolean;
function TryStrToInt64(const s: string; var value: int64): boolean;
function StrToQWord(const s: string): qword;
function StrToQWordDef(const s: string; def: qword): qword;
function TryStrToQWord(const s: string; var value: qword): boolean;

{ floating point }
function FloatToStr(value: double): string;
function StrToFloat(const s: string): double;
function StrToFloatDef(const s: string; def: double): double;
function TryStrToFloat(const s: string; var value: double): boolean;

{ booleans }
function BoolToStr(b: boolean): string;
{$IFDEF P3_OBJFPC}
function BoolToStr(b, useBoolStrs: boolean): string;
{$ENDIF}

{ strings }
function Trim(const s: string): string;
function TrimLeft(const s: string): string;
function TrimRight(const s: string): string;
function UpperCase(const s: string): string;
function LowerCase(const s: string): string;
function CompareStr(const a, b: string): longint;
function CompareText(const a, b: string): longint;
function SameText(const a, b: string): boolean;
function QuotedStr(const s: string): string;
function StringReplace(const s, from, into: string; flags: TReplaceFlags): string;
function IsDelimiter(const delimiters, s: string; index: longint): boolean;
function LastDelimiter(const delimiters, s: string): longint;
function StrPas(p: pchar): string;
function Format(const fmt: string; const args: array of const): string;

{ file names }
function ExtractFilePath(const name: string): string;
function ExtractFileDir(const name: string): string;
function ExtractFileName(const name: string): string;
function ExtractFileExt(const name: string): string;
function ChangeFileExt(const name, ext: string): string;
function IncludeTrailingPathDelimiter(const path: string): string;
function ExcludeTrailingPathDelimiter(const path: string): string;

{ SetLength for a string that is then written whole: the new bytes are not
  zeroed first (a builder otherwise writes every byte twice) }
procedure SetLengthRaw(var s: string; n: longint); cdecl; external name '__pas_astr_setlength_raw';

{ files and directories }
function FileExists(const name: string): boolean;
function DirectoryExists(const name: string): boolean;
function DeleteFile(const name: string): boolean;
function RenameFile(const oldName, newName: string): boolean;
function CreateDir(const name: string): boolean;
function RemoveDir(const name: string): boolean;
function ForceDirectories(const name: string): boolean;
function GetCurrentDir: string;
function SetCurrentDir(const name: string): boolean;
function GetEnvironmentVariable(const name: string): string;

{ dates and times }
function EncodeDate(year, month, day: word): TDateTime;
function EncodeTime(hour, minute, second, ms: word): TDateTime;
procedure DecodeDate(d: TDateTime; var year, month, day: word);
procedure DecodeTime(d: TDateTime; var hour, minute, second, ms: word);
function IsLeapYear(year: word): boolean;
function DayOfWeek(d: TDateTime): longint;
function Now: TDateTime;
function Date: TDateTime;
function Time: TDateTime;
function GetTickCount64: int64;
procedure Sleep(ms: longint);

{ The heap, as Free Pascal's System unit reports it (here, as SysUtils).
  What is counted is what the program can free itself: new, getmem,
  reallocmem and class instances; not strings, dynamic arrays or the
  runtime's own blocks. The sizes are what the C library says each block
  holds, which is a little more than was asked, and what it keeps beyond the
  live blocks (the address space, the free lists) is not known: those fields
  are 0, or the bytes in use. The counters cost about 1.6 ns for each
  allocation or free, so they start off: a program that reads them says
  heapstats on, in a directive (anywhere in the program, it counts from the
  start). With heapstats report the program also says, at its end, how many
  blocks are still there, and with heapstats debug it checks every block
  (double and invalid frees, writes past the end or after the free). }
type
  THeapStatus = record
    TotalAddrSpace: Cardinal;
    TotalUncommitted: Cardinal;
    TotalCommitted: Cardinal;
    TotalAllocated: Cardinal;
    TotalFree: Cardinal;
    FreeSmall: Cardinal;
    FreeBig: Cardinal;
    Unused: Cardinal;
    Overhead: Cardinal;
    HeapErrorCode: Cardinal;
  end;

  TFPCHeapStatus = record
    MaxHeapSize: PtrUInt;
    MaxHeapUsed: PtrUInt;
    CurrHeapSize: PtrUInt;
    CurrHeapUsed: PtrUInt;
    CurrHeapFree: PtrUInt;
  end;

function GetHeapStatus: THeapStatus;
function GetFPCHeapStatus: TFPCHeapStatus;
{ The bytes a block from getmem or new holds (0 for nil) }
function MemSize(p: pointer): PtrUInt;
{ getmem, zeroed }
function AllocMem(Size: PtrUInt): pointer;
{ With heapstats debug: checks every block now (the guard bytes after each live
  one, the poison of each freed one still queued) and stops with a runtime
  error naming the first that was written past its end or into, instead of
  when it is freed or leaves the queue. Nothing without debug mode. }
procedure ScanMemoryPoolForCorruptions;
{ A block that the program leaves allocated on purpose (a singleton, what lives
  until the process ends), which the leak report of heapstats report and
  heapstats debug does not count or list. P is the start of a block from new,
  getmem or an object (Pointer(Obj)). The result is True if it is marked now;
  False for nil, without heapstats, and, in debug mode, for a pointer that is
  not a live block. The mark ends when the block is freed, and goes along when
  reallocmem moves it. }
function RegisterExpectedMemoryLeak(P: pointer): Boolean;
{ Takes the mark off: True if the block had it }
function UnregisterExpectedMemoryLeak(P: pointer): Boolean;

{ Dates and times as text, with Free Pascal's and Delphi's format letters:
    yy yyyy         year
    m mm mmm mmmm   month, or its short or long English name
    d dd ddd dddd   day, or the name of the weekday
    ddddd dddddd    short date (yyyy-mm-dd), long date (5 March 2026)
    h hh            hour; n nn minute (m mm too, after an hour and before a
                    space or another field)
    s ss            second; z zzz millisecond
    t tt            short time (hh:nn), long time (hh:nn:ss)
    am/pm a/p ampm  12-hour clock
    c               short date and long time (no time at midnight)
    / :             the date and time separators, - and :
  Text in single or double quotes, and any other character, is copied as
  written (Free Pascal 3.2.2 upper-cases it outside quotes); an empty format
  is c. The formats and names are fixed: there are no locale settings, which
  in Free Pascal give c, t and ddddd other defaults. }
function FormatDateTime(const fmt: string; d: TDateTime): string;
function DateTimeToStr(d: TDateTime): string;
function DateToStr(d: TDateTime): string;
function TimeToStr(d: TDateTime): string;

(* GUIDs (TGUID is predeclared): the text form is
   '{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}', upper case when written, either
   case when read. CreateGUID makes a random (version 4) one and returns 0,
   or nonzero if the system has no random bytes. StringToGUID raises
   EConvertError (in --mode=tp, a runtime error) for text that is not a
   GUID. *)
function CreateGUID(var g: TGUID): longint;
function GUIDToString(const g: TGUID): string;
function StringToGUID(const s: string): TGUID;
function TryStringToGUID(const s: string; var g: TGUID): boolean;
function IsEqualGUID(const a, b: TGUID): boolean;

{$IFDEF P3_OBJFPC}
type
  { Mutable, doubling string buffer with fluent Append/Insert/Remove methods.
    Indexes into Chars, Insert, Remove and ToString(StartIndex, Len) are
    0-based, matching Delphi and Free Pascal. }
  TStringBuilder = class
  private
    FBuf: string;
    FLength: Integer;
    FCapacity: Integer;
    procedure Grow(MinCap: Integer);
    function GetChar(Index: Integer): Char;
    procedure SetChar(Index: Integer; C: Char);
    procedure SetLengthProp(NewLen: Integer);
    procedure SetCapacity(NewCap: Integer);
  public
    constructor Create(aCapacity: Integer = 16);
    procedure EnsureCapacity(MinCap: Integer);
    function Append(const s: string): TStringBuilder; overload;
    function Append(c: Char): TStringBuilder; overload;
    function Append(v: Integer): TStringBuilder; overload;
    function Append(v: Int64): TStringBuilder; overload;
    function Append(v: Double): TStringBuilder; overload;
    function Append(v: Boolean): TStringBuilder; overload;
    function AppendLine: TStringBuilder; overload;
    function AppendLine(const s: string): TStringBuilder; overload;
    function Insert(Index: Integer; const s: string): TStringBuilder;
    function Remove(StartIndex, Len: Integer): TStringBuilder;
    function Clear: TStringBuilder;
    function ToString: string; overload;
    function ToString(StartIndex, Len: Integer): string; overload;
    property Length: Integer read FLength write SetLengthProp;
    property Capacity: Integer read FCapacity write SetCapacity;
    property Chars[Index: Integer]: Char read GetChar write SetChar; default;
  end;
{$ENDIF}

implementation

type
  { 16 bytes of a string at once (SIMD: SSE2, NEON): the scans of long
    strings go 16 bytes at a time, and 32 at a time first where the
    processor has AVX2 (simdscan, for inputs of 128 bytes or more) }
  TScan16 = vector[16] of byte;

type
  TTimeFields = array[0..6] of longint;

function c_getenv(name: pchar): pchar; cdecl; external name 'getenv';
function c_rename(a, b: pchar): longint; cdecl; external name 'rename';
procedure rt_error(msg: pchar); cdecl; external name '__pas_runtime_error';
function sys_file_exists(p: pchar): longint; cdecl; external name '__pas_sys_file_exists';
function sys_dir_exists(p: pchar): longint; cdecl; external name '__pas_sys_dir_exists';
function sys_mkdir(p: pchar): longint; cdecl; external name '__pas_sys_mkdir';
function sys_rmdir(p: pchar): longint; cdecl; external name '__pas_sys_rmdir';
function sys_chdir(p: pchar): longint; cdecl; external name '__pas_sys_chdir';
function sys_unlink(p: pchar): longint; cdecl; external name '__pas_sys_unlink';
function sys_getcwd(buf: pchar; size: longint): longint; cdecl; external name '__pas_sys_getcwd';
procedure sys_format_double(buf: pchar; size: longint; value: double; precision: longint); cdecl; external name '__pas_sys_format_double';
function sys_parse_double(s: pchar; var value: double): longint; cdecl; external name '__pas_sys_parse_double';
procedure sys_localtime(var fields: TTimeFields); cdecl; external name '__pas_sys_localtime';
function sys_tick_ms: int64; cdecl; external name '__pas_sys_tick_ms';
procedure sys_sleep(ms: longint); cdecl; external name '__pas_sys_sleep';
function sys_random_bytes(var buf; n: longint): longint; cdecl; external name '__pas_sys_random_bytes';

procedure convertError(const msg: string);
{$IFDEF P3_OBJFPC}
begin
  raise EConvertError.Create(msg);
end;
{$ELSE}
begin
  rt_error(pchar(msg));
end;
{$ENDIF}

{ The digits are written from the end of a buffer (20 characters hold
  -9223372036854775808 and 2^64-1) and the string is made once from what
  was used (docs/sysutils-review.md SU-2). }
function IntToStr(value: int64): string;
  modifies nothing;
var
  buf: array[0..20] of char;
  digit, at: longint;
  negative: boolean;
begin
  negative := value < 0;
  at := 21;
  repeat
    { on the negative side, so that the lowest int64 works }
    digit := value mod 10;
    if digit < 0 then
      digit := -digit;
    at := at - 1;
    buf[at - 1] := chr(ord('0') + digit);
    value := value div 10;
  until value = 0;
  if negative then
  begin
    at := at - 1;
    buf[at - 1] := '-';
  end;
  IntToStr := SpanToString(buf[at - 1..19]);
end;

function UIntToStr(value: qword): string;
var
  buf: array[0..19] of char;
  at: longint;
begin
  at := 20;
  repeat
    at := at - 1;
    buf[at] := chr(ord('0') + value mod 10);
    value := value div 10;
  until value = 0;
  UIntToStr := SpanToString(buf[at..19]);
end;

{$IFDEF P3_OBJFPC}
function IntToStr(value: qword): string;
begin
  IntToStr := UIntToStr(value);
end;
{$ENDIF}

{ digits is a minimum: the value's own digits are never cut. The result is
  made once at its final length and filled from the end (docs/
  sysutils-review.md SU-5). }
function IntToHex(value: int64; digits: longint): string;
const
  hex: string[16] = '0123456789ABCDEF';
var
  buf: array[0..63] of char;
  dyn: array of char;
  i, used, total: longint;
begin
  used := 16;
  while (used > 1) and (((value shr (4 * (used - 1))) and 15) = 0) do
    used := used - 1;
  total := used;
  if digits > total then
    total := digits;
  if total <= 64 then
  begin
    if total > used then
      SpanFill(buf[0..total - used - 1], '0');
    for i := 0 to used - 1 do
      buf[total - 1 - i] := hex[((value shr (4 * i)) and 15) + 1];
    IntToHex := SpanToString(buf[0..total - 1]);
    exit;
  end;
  SetLength(dyn, total);
  SpanFill(dyn[0..total - used - 1], '0');
  for i := 0 to used - 1 do
    dyn[total - 1 - i] := hex[((value shr (4 * i)) and 15) + 1];
  IntToHex := SpanToString(dyn);
end;

{$IFDEF P3_OBJFPC}
function IntToHex(value: longint; digits: longint): string;
var
  v: int64;
begin
  v := value;
  IntToHex := IntToHex(v and $FFFFFFFF, digits);
end;
{$ENDIF}

function digitValue(c: char): longint;
begin
  if (c >= '0') and (c <= '9') then
    digitValue := ord(c) - ord('0')
  else if (c >= 'a') and (c <= 'f') then
    digitValue := ord(c) - ord('a') + 10
  else if (c >= 'A') and (c <= 'F') then
    digitValue := ord(c) - ord('A') + 10
  else
    digitValue := 99;
end;

{ As Free Pascal's Val: leading blanks, a sign, then decimal digits or a
  $ / 0x (hexadecimal), & (octal) or % (binary) prefix. The value is built
  on the negative side, so that the lowest int64 works. }
function parseInt(const s: string; var value: int64): boolean;
const
  lowest = -9223372036854775807 - 1;
var
  i, base, d: longint;
  negative: boolean;
  v: int64;
begin
  parseInt := false;
  i := 1;
  while (i <= length(s)) and (s[i] = ' ') do
    i := i + 1;
  negative := false;
  if (i <= length(s)) and ((s[i] = '-') or (s[i] = '+')) then
  begin
    negative := s[i] = '-';
    i := i + 1;
  end;
  base := 10;
  if i <= length(s) then
    if s[i] = '$' then
    begin
      base := 16;
      i := i + 1;
    end
    else if s[i] = '&' then
    begin
      base := 8;
      i := i + 1;
    end
    else if s[i] = '%' then
    begin
      base := 2;
      i := i + 1;
    end
    else if (s[i] = '0') and (i < length(s)) and ((s[i + 1] = 'x') or (s[i + 1] = 'X')) then
    begin
      base := 16;
      i := i + 2;
    end;
  if i > length(s) then
    exit;
  v := 0;
  while i <= length(s) do
  begin
    d := digitValue(s[i]);
    if d >= base then
      exit;
    if v < (lowest + d) div base then
      exit;
    v := v * base - d;
    i := i + 1;
  end;
  if negative then
    value := v
  else
  begin
    if v = lowest then
      exit;
    value := -v;
  end;
  parseInt := true;
end;

{ As in Free Pascal a failed conversion leaves 0. Unlike Free Pascal,
  TryStrToInt rejects values outside longint instead of wrapping them. }
function TryStrToInt64(const s: string; var value: int64): boolean;
begin
  value := 0;
  TryStrToInt64 := parseInt(s, value);
end;

{ 0 .. 2^64-1, with the prefixes of parseInt and no '-' }
function parseUInt(const s: string; var value: qword): boolean;
var
  i, base, d: longint;
  v: qword;
begin
  parseUInt := false;
  i := 1;
  while (i <= length(s)) and (s[i] = ' ') do
    i := i + 1;
  if (i <= length(s)) and (s[i] = '+') then
    i := i + 1;
  base := 10;
  if i <= length(s) then
    if s[i] = '$' then
    begin
      base := 16;
      i := i + 1;
    end
    else if s[i] = '&' then
    begin
      base := 8;
      i := i + 1;
    end
    else if s[i] = '%' then
    begin
      base := 2;
      i := i + 1;
    end
    else if (s[i] = '0') and (i < length(s)) and ((s[i + 1] = 'x') or (s[i + 1] = 'X')) then
    begin
      base := 16;
      i := i + 2;
    end;
  if i > length(s) then
    exit;
  v := 0;
  while i <= length(s) do
  begin
    d := digitValue(s[i]);
    if d >= base then
      exit;
    if v > (High(qword) - d) div base then
      exit;
    v := v * base + d;
    i := i + 1;
  end;
  value := v;
  parseUInt := true;
end;

function TryStrToQWord(const s: string; var value: qword): boolean;
begin
  value := 0;
  TryStrToQWord := parseUInt(s, value);
end;

function StrToQWord(const s: string): qword;
var
  v: qword;
begin
  v := 0;
  if not TryStrToQWord(s, v) then
    convertError('"' + s + '" is an invalid integer');
  StrToQWord := v;
end;

function StrToQWordDef(const s: string; def: qword): qword;
var
  v: qword;
begin
  v := 0;
  if TryStrToQWord(s, v) then
    StrToQWordDef := v
  else
    StrToQWordDef := def;
end;

function TryStrToInt(const s: string; var value: longint): boolean;
var
  v: int64;
begin
  TryStrToInt := false;
  value := 0;
  if not parseInt(s, v) or (v < -2147483647 - 1) or (v > 2147483647) then
    exit;
  value := v;
  TryStrToInt := true;
end;

function StrToInt(const s: string): longint;
var
  v: longint;
begin
  v := 0;
  if not TryStrToInt(s, v) then
    convertError('"' + s + '" is an invalid integer');
  StrToInt := v;
end;

function StrToInt64(const s: string): int64;
var
  v: int64;
begin
  v := 0;
  if not TryStrToInt64(s, v) then
    convertError('"' + s + '" is an invalid integer');
  StrToInt64 := v;
end;

function StrToIntDef(const s: string; def: longint): longint;
var
  v: longint;
begin
  v := 0;
  if TryStrToInt(s, v) then
    StrToIntDef := v
  else
    StrToIntDef := def;
end;

function StrToInt64Def(const s: string; def: int64): int64;
var
  v: int64;
begin
  v := 0;
  if TryStrToInt64(s, v) then
    StrToInt64Def := v
  else
    StrToInt64Def := def;
end;

{ Free Pascal's general format with 15 significant digits: fixed notation
  unless the decimal exponent is below -5 or at least 15. The C text
  (d.ddddde[+-]xx) is read in its buffer and the result is written into a
  second one, so only the result is made as a string (docs/
  sysutils-review.md SU-4). }
function FloatToStr(value: double): string;
const
  precision = 15;
var
  buf, outb: array[0..63] of char;
  dg: array[0..31] of char;
  r: string;
  at, p, q, e, nd, o, i, ae: longint;
  negative, negExp: boolean;
begin
  if value <> value then
  begin
    FloatToStr := 'Nan';
    exit;
  end;
  if (value <> 0.0) and (value / 2.0 = value) then
  begin
    if value > 0.0 then
      FloatToStr := '+Inf'
    else
      FloatToStr := '-Inf';
    exit;
  end;
  if value = 0.0 then
  begin
    FloatToStr := '0';
    exit;
  end;
  unsafe
    sys_format_double(@buf[0], 64, value, precision);
    negative := buf[0] = '-';
    at := 0;
    if negative then
      at := 1;
    { the digits: buf[at] and what follows the '.' up to the 'e' }
    p := at + 2;
    while buf[p] <> 'e' do
      p := p + 1;
    dg[0] := buf[at];
    nd := 1;
    for i := at + 2 to p - 1 do
    begin
      dg[nd] := buf[i];
      nd := nd + 1;
    end;
    { the exponent: a sign and the digits up to the end }
    negExp := buf[p + 1] = '-';
    e := 0;
    q := p + 2;
    while buf[q] <> #0 do
    begin
      e := e * 10 + (ord(buf[q]) - ord('0'));
      q := q + 1;
    end;
    if negExp then
      e := -e;
    while (nd > 1) and (dg[nd - 1] = '0') do
      nd := nd - 1;
    o := 0;
    if negative then
    begin
      outb[o] := '-';
      o := o + 1;
    end;
    if (e < -5) or (e >= precision) then
    begin
      outb[o] := dg[0];
      o := o + 1;
      if nd > 1 then
      begin
        outb[o] := '.';
        o := o + 1;
        for i := 1 to nd - 1 do
        begin
          outb[o] := dg[i];
          o := o + 1;
        end;
      end;
      outb[o] := 'E';
      o := o + 1;
      ae := e;
      if e < 0 then
      begin
        outb[o] := '-';
        o := o + 1;
        ae := -e;
      end;
      if ae >= 100 then
      begin
        outb[o] := chr(ord('0') + ae div 100);
        o := o + 1;
      end;
      if ae >= 10 then
      begin
        outb[o] := chr(ord('0') + (ae div 10) mod 10);
        o := o + 1;
      end;
      outb[o] := chr(ord('0') + ae mod 10);
      o := o + 1;
    end
    else if e < 0 then
    begin
      outb[o] := '0';
      outb[o + 1] := '.';
      o := o + 2;
      for i := 1 to -e - 1 do
      begin
        outb[o] := '0';
        o := o + 1;
      end;
      for i := 0 to nd - 1 do
      begin
        outb[o] := dg[i];
        o := o + 1;
      end;
    end
    else if nd <= e + 1 then
    begin
      for i := 0 to nd - 1 do
      begin
        outb[o] := dg[i];
        o := o + 1;
      end;
      for i := nd to e do
      begin
        outb[o] := '0';
        o := o + 1;
      end;
    end
    else
    begin
      for i := 0 to e do
      begin
        outb[o] := dg[i];
        o := o + 1;
      end;
      outb[o] := '.';
      o := o + 1;
      for i := e + 1 to nd - 1 do
      begin
        outb[o] := dg[i];
        o := o + 1;
      end;
    end;
    r := '';
    SetLengthRaw(r, o);
    move(outb[0], r[1], o);
  end;
  FloatToStr := r;
end;

function TryStrToFloat(const s: string; var value: double): boolean;
var
  tmp: string;
  i, first: longint;
  v: double;
  word: boolean;
begin
  TryStrToFloat := false;
  value := 0.0;
  tmp := Trim(s);
  if tmp = '' then
    exit;
  { a decimal number, Inf or NaN: not C's "infinity" and "0x1p3" }
  first := 1;
  if (tmp[1] = '-') or (tmp[1] = '+') then
    first := 2;
  word := false;
  if length(tmp) = first + 2 then
    word := ((tmp[first] in ['i', 'I']) and (tmp[first + 1] in ['n', 'N']) and
             (tmp[first + 2] in ['f', 'F'])) or
            ((tmp[first] in ['n', 'N']) and (tmp[first + 1] in ['a', 'A']) and
             (tmp[first + 2] in ['n', 'N']));
  if not word then
    for i := 1 to length(tmp) do
      if not (tmp[i] in ['0'..'9', '.', 'e', 'E', '+', '-']) then
        exit;
  unsafe
    if sys_parse_double(pchar(tmp), v) = 0 then
      exit;
  end;
  value := v;
  TryStrToFloat := true;
end;

function StrToFloat(const s: string): double;
var
  v: double;
begin
  v := 0.0;
  if not TryStrToFloat(s, v) then
    convertError('"' + s + '" is an invalid float');
  StrToFloat := v;
end;

function StrToFloatDef(const s: string; def: double): double;
var
  v: double;
begin
  v := 0.0;
  if TryStrToFloat(s, v) then
    StrToFloatDef := v
  else
    StrToFloatDef := def;
end;

function BoolToStr(b: boolean): string;
begin
  if b then
    BoolToStr := '-1'
  else
    BoolToStr := '0';
end;

{$IFDEF P3_OBJFPC}
function BoolToStr(b, useBoolStrs: boolean): string;
begin
  if not useBoolStrs then
    BoolToStr := BoolToStr(b)
  else if b then
    BoolToStr := 'True'
  else
    BoolToStr := 'False';
end;
{$ENDIF}

{ Each finds what to cut and makes one string; when nothing is cut it
  returns s itself, without a copy (docs/sysutils-review.md SU-6). }
function TrimLeft(const s: string): string;
var
  i: longint;
begin
  i := 1;
  while (i <= length(s)) and (s[i] <= ' ') do
    i := i + 1;
  if i = 1 then
    TrimLeft := s
  else
    TrimLeft := copy(s, i, high(longint));
end;

function TrimRight(const s: string): string;
var
  n: longint;
begin
  n := length(s);
  while (n > 0) and (s[n] <= ' ') do
    n := n - 1;
  if n = length(s) then
    TrimRight := s
  else
    TrimRight := copy(s, 1, n);
end;

function Trim(const s: string): string;
var
  i, n: longint;
begin
  n := length(s);
  while (n > 0) and (s[n] <= ' ') do
    n := n - 1;
  i := 1;
  while (i <= n) and (s[i] <= ' ') do
    i := i + 1;
  if (i = 1) and (n = length(s)) then
    Trim := s
  else
    Trim := copy(s, i, n - i + 1);
end;

{ UpperCase and LowerCase look for the first character to change; with
  none they return s itself, otherwise the first write makes the copy and
  the rest is written through a pointer (docs/sysutils-review.md SU-7). }
{ From index 1 of s (n bytes, 16 or more): the index of the first byte in
  lo..hi if it is in a whole block, else where the whole blocks end. The
  first 128 bytes are looked at 16 at a time; if they have none, the 32-byte
  passes take over where there are. }
[NoInline]
function firstInRange(const s: string; n: longint; lo, hi: byte): longint;
var
  i, lim: longint;
  v, w, x, y: TScan16;
  mask: QWord;
begin
  i := 1;
  lim := n;
  if lim > MinLength then
    lim := MinLength;
  while i <= lim - 15 do
  begin
    v := VectorLoad(TScan16, s, i);
    mask := VectorMask((v >= lo) and (v <= hi));
    if mask <> 0 then
    begin
      firstInRange := i + CountTrailingZeros(mask);
      exit;
    end;
    i := i + 16;
  end;
  if (i = MinLength + 1) and CpuHas(cfAVX2) then
    i := FindInRange32(s, i, n, lo, hi);
  while i <= n - 63 do
  begin
    v := VectorLoad(TScan16, s, i);
    w := VectorLoad(TScan16, s, i + 16);
    x := VectorLoad(TScan16, s, i + 32);
    y := VectorLoad(TScan16, s, i + 48);
    mask := VectorMask(((v >= lo) and (v <= hi)) or ((w >= lo) and (w <= hi)) or
                       ((x >= lo) and (x <= hi)) or ((y >= lo) and (y <= hi)));
    if mask <> 0 then
      break;
    i := i + 64;
  end;
  while i <= n - 15 do
  begin
    v := VectorLoad(TScan16, s, i);
    mask := VectorMask((v >= lo) and (v <= hi));
    if mask <> 0 then
    begin
      firstInRange := i + CountTrailingZeros(mask);
      exit;
    end;
    i := i + 16;
  end;
  firstInRange := i;
end;

{ r: UpperCase (down: the letters lo..hi lose 32) or LowerCase of s, a
  string of 32 bytes or more: the first letter to change is looked for 16
  bytes at a time (32 with AVX2 from 128 bytes on), then the rest is written
  16 at a time (the letters' lanes changed by 32) }
{$push}{$R-}{$Q-}
procedure changeCase(const s: string; lo, hi: byte; down: boolean;
                     var r: string);
var
  i, j, n: longint;
  stack: array[0..255] of char;
  buf: array of char;
  v: TScan16;
begin
  n := length(s);
  i := firstInRange(s, n, lo, hi);
  { (n can be maxint: i stops at it) }
  while (i < n) and not ((ord(s[i]) >= lo) and (ord(s[i]) <= hi)) do
    i := i + 1;
  if (i > n) or not ((ord(s[i]) >= lo) and (ord(s[i]) <= hi)) then
  begin
    r := s;
    exit;
  end;
  if n <= 256 then
  begin
    SpanCopy(s, stack[0..n - 1]);
    j := i - 1;
    if down then
      stack[j] := chr(ord(stack[j]) - 32)
    else
      stack[j] := chr(ord(stack[j]) + 32);
    j := j + 1;
    if (n - j >= MinLength) and CpuHas(cfAVX2) then
      j := ChangeCase32(stack, j, n, lo, hi, down);
    while j <= n - 16 do
    begin
      v := VectorLoad(TScan16, stack, j);
      if down then
        v := v - TScan16((v >= lo) and (v <= hi)) * 32
      else
        v := v + TScan16((v >= lo) and (v <= hi)) * 32;
      VectorStore(stack, j, v);
      j := j + 16;
    end;
    for j := j to n - 1 do
      if (ord(stack[j]) >= lo) and (ord(stack[j]) <= hi) then
        if down then
          stack[j] := chr(ord(stack[j]) - 32)
        else
          stack[j] := chr(ord(stack[j]) + 32);
    r := SpanToString(stack[0..n - 1]);
    exit;
  end;
  SetLength(buf, n);
  SpanCopy(s, buf);
  j := i - 1;
  if down then
    buf[j] := chr(ord(buf[j]) - 32)
  else
    buf[j] := chr(ord(buf[j]) + 32);
  j := j + 1;
  if (n - j >= MinLength) and CpuHas(cfAVX2) then
    j := ChangeCase32(buf, j, n, lo, hi, down);
  while j <= n - 16 do
  begin
    v := VectorLoad(TScan16, buf, j);
    if down then
      v := v - TScan16((v >= lo) and (v <= hi)) * 32
    else
      v := v + TScan16((v >= lo) and (v <= hi)) * 32;
    VectorStore(buf, j, v);
    j := j + 16;
  end;
  for j := j to n - 1 do
    if (ord(buf[j]) >= lo) and (ord(buf[j]) <= hi) then
      if down then
        buf[j] := chr(ord(buf[j]) - 32)
      else
        buf[j] := chr(ord(buf[j]) + 32);
  r := SpanToString(buf);
end;
{$pop}

function UpperCase(const s: string): string;
var
  i, n: longint;
  r: string;
  buf: array[0..30] of char;
begin
  n := length(s);
  if n >= 32 then
  begin
    changeCase(s, 97, 122, true, r);
    UpperCase := r;
    exit;
  end;
  i := 1;
  while (i <= n) and not ((s[i] >= 'a') and (s[i] <= 'z')) do
    i := i + 1;
  if i > n then
  begin
    UpperCase := s;
    exit;
  end;
  SpanCopy(s, buf[0..n - 1]);
  buf[i - 1] := chr(ord(buf[i - 1]) - 32);
  for i := i to n - 1 do
    if (buf[i] >= 'a') and (buf[i] <= 'z') then
      buf[i] := chr(ord(buf[i]) - 32);
  UpperCase := SpanToString(buf[0..n - 1]);
end;

function LowerCase(const s: string): string;
var
  i, n: longint;
  r: string;
  buf: array[0..30] of char;
begin
  n := length(s);
  if n >= 32 then
  begin
    changeCase(s, 65, 90, false, r);
    LowerCase := r;
    exit;
  end;
  i := 1;
  while (i <= n) and not ((s[i] >= 'A') and (s[i] <= 'Z')) do
    i := i + 1;
  if i > n then
  begin
    LowerCase := s;
    exit;
  end;
  SpanCopy(s, buf[0..n - 1]);
  buf[i - 1] := chr(ord(buf[i - 1]) + 32);
  for i := i to n - 1 do
    if (buf[i] >= 'A') and (buf[i] <= 'Z') then
      buf[i] := chr(ord(buf[i]) + 32);
  LowerCase := SpanToString(buf[0..n - 1]);
end;

{ (no range checks in these two: i stays within both strings) }
{$push}{$R-}{$Q-}
type
  PCompareBlock = ^QWord;

{ The index (from 0) of the first 8-byte block of a and b, both n bytes
  or longer, that differs, or the start of the last partial block: equal
  blocks are skipped a word at a time (unaligned loads). }
{ (from 32 bytes: 16 at a time, the first that differs; after 64 equal
  bytes the 32-byte passes take over where there are, and this goes on from
  where they stop) }
[NoInline]
function equalPrefixWide(const a, b: string; n, i: longint): longint;
begin
  if CpuHas(cfAVX2) then
    equalPrefixWide := EqualPrefix32(a, b, n, i)
  else
    equalPrefixWide := i;
end;

[NoInline]
function equalPrefixLong(const a, b: string; n: longint): longint;
var
  i, lim: longint;
  mask: QWord;
begin
  i := 0;
  lim := n;
  if lim > MinLength then
    lim := MinLength;
  while i <= lim - 16 do
  begin
    mask := VectorMask(VectorLoad(TScan16, a, 1 + i) <>
                       VectorLoad(TScan16, b, 1 + i));
    if mask <> 0 then
    begin
      equalPrefixLong := i + CountTrailingZeros(mask);
      exit;
    end;
    i := i + 16;
  end;
  if i = MinLength then
    i := equalPrefixWide(a, b, n, i);
  while i <= n - 32 do
  begin
    mask := VectorMask((VectorLoad(TScan16, a, 1 + i) <>
                        VectorLoad(TScan16, b, 1 + i)) or
                       (VectorLoad(TScan16, a, 17 + i) <>
                        VectorLoad(TScan16, b, 17 + i)));
    if mask <> 0 then
      break;
    i := i + 32;
  end;
  while i <= n - 16 do
  begin
    mask := VectorMask(VectorLoad(TScan16, a, 1 + i) <>
                       VectorLoad(TScan16, b, 1 + i));
    if mask <> 0 then
    begin
      equalPrefixLong := i + CountTrailingZeros(mask);
      exit;
    end;
    i := i + 16;
  end;
  equalPrefixLong := i;
end;

{ From the 0-based offset from, in blocks of 16 up to n: the offset where
  the blocks first differ after their ASCII capitals are made small (or
  where fewer than 16 are left). }
function equalFoldedFrom(const a, b: string; from, n: longint): longint;
var
  i: longint;
  va, vb: TScan16;
  mask: QWord;
begin
  i := from;
  while i <= n - 16 do
  begin
    va := VectorLoad(TScan16, a, 1 + i);
    vb := VectorLoad(TScan16, b, 1 + i);
    va := va + TScan16((va >= 65) and (va <= 90)) * 32;
    vb := vb + TScan16((vb >= 65) and (vb <= 90)) * 32;
    mask := VectorMask(va <> vb);
    if mask <> 0 then
    begin
      equalFoldedFrom := i + CountTrailingZeros(mask);
      exit;
    end;
    i := i + 16;
  end;
  equalFoldedFrom := i;
end;

{$inline on}
function equalPrefix(const a, b: string; n: longint): longint; inline;
begin
  if n >= 16 then
    equalPrefix := equalPrefixLong(a, b, n)
  else
    equalPrefix := 0;
end;

function CompareStr(const a, b: string): longint;
var
  i, n: longint;
begin
  n := length(a);
  if length(b) < n then
    n := length(b);
  for i := equalPrefix(a, b, n) + 1 to n do
    if a[i] <> b[i] then
    begin
      CompareStr := ord(a[i]) - ord(b[i]);
      exit;
    end;
  CompareStr := length(a) - length(b);
end;

{ CompareStr of the two uppercased (ASCII), without making them, as Free
  Pascal's CompareText orders them (the six characters between the capitals
  and the small letters come after the capitals): a character pair is
  uppercased only where it differs (and equal blocks,
  equal whatever the case, are skipped whole). }
function CompareText(const a, b: string): longint;
var
  i, n: longint;
  ca, cb: char;
begin
  n := length(a);
  if length(b) < n then
    n := length(b);
  i := equalPrefix(a, b, n);
  while i < n do
  begin
    i := i + 1;
    ca := a[i];
    cb := b[i];
    if ca <> cb then
    begin
      if (ca >= 'a') and (ca <= 'z') then
        ca := chr(ord(ca) - 32);
      if (cb >= 'a') and (cb <= 'z') then
        cb := chr(ord(cb) - 32);
      if ca <> cb then
      begin
        CompareText := ord(ca) - ord(cb);
        exit;
      end;
      { they differ only in case: on, 16 bytes at a time, in the folded text }
      if n - i >= 16 then
        i := equalFoldedFrom(a, b, i, n);
    end;
  end;
  CompareText := length(a) - length(b);
end;
{$pop}

function SameText(const a, b: string): boolean;
begin
  SameText := CompareText(a, b) = 0;
end;

{$push}
{$inline on}
{ n characters of src from position at to position to of dst (n >= 0) }
procedure putChars(const src: string; at: longint; var dst: array of char; to_, n: longint); inline;
begin
  if n > 0 then
    SpanCopy(src[at..at + n - 1], dst[to_..to_ + n - 1]);
end;
{$pop}

{ The quotes are counted, the result is made once at its final length, and
  the text between the quotes is copied in runs (docs/sysutils-review.md
  SU-3). }
function QuotedStr(const s: string): string;
var
  buf: array of char;
  i, n, quotes, start, d: longint;
begin
  n := length(s);
  quotes := 0;
  for i := 1 to n do
    if s[i] = '''' then
      quotes := quotes + 1;
  SetLength(buf, n + quotes + 2);
  buf[0] := '''';
  d := 1;
  start := 1;
  if quotes > 0 then
    for i := 1 to n do
      if s[i] = '''' then
      begin
        { the run up to and including this quote, then the quote again }
        putChars(s, start, buf, d, i - start + 1);
        d := d + (i - start + 1);
        buf[d] := '''';
        d := d + 1;
        start := i + 1;
      end;
  putChars(s, start, buf, d, n - start + 1);
  buf[n + quotes + 1] := '''';
  QuotedStr := SpanToString(buf);
end;

{ (no range checks in this one: the indexes stay within both strings) }
{$push}{$R-}{$Q-}
{ The position of the first sub in s at or after start; 0 if none. Kept
  in step with strutils' findFrom, which repeats it for its PosEx (ST-1,
  ST-14): this unit cannot use strutils, and no helper is exported. The
  search is in place through two PChars: first character, then the rest,
  no copy of the rest and no count or bounds work at a byte of s.
  (docs/sysutils-review.md SU-8) }
{ The starts from i to last, 16 at a time (first and last bytes) and then one
  by one; m is sub's length. }
{$inline on}
function posScan(const sub, s: string; m, i, last: longint): longint; inline;
var
  j, k: longint;
  mask: QWord;
  first, final: byte;
  fc: char;
begin
  posScan := 0;
  fc := sub[1];
  first := ord(fc);
  final := ord(sub[m]);
  { 16 starts at a time: those whose first and last bytes are sub's }
  while i <= last - 15 do
  begin
    mask := VectorMask((VectorLoad(TScan16, s, i) = first) and
                       (VectorLoad(TScan16, s, i + m - 1) = final));
    while mask <> 0 do
    begin
      k := i + CountTrailingZeros(mask);
      j := 1;
      while (j < m - 1) and (s[k + j] = sub[1 + j]) do
        j := j + 1;
      if j >= m - 1 then
      begin
        posScan := k;
        exit;
      end;
      mask := mask and (mask - 1);
    end;
    { (last can be maxint) }
    if last - i < 16 then
      exit;
    i := i + 16;
  end;
  { the last starts one by one }
  for i := i to last do
    if s[i] = fc then
    begin
      j := 1;
      while (j < m) and (s[i + j] = sub[1 + j]) do
        j := j + 1;
      if j = m then
      begin
        posScan := i;
        exit;
      end;
    end;
end;

{ From 64 starts on: the 32-byte passes where the processor has AVX2, then
  posScan. }
[NoInline]
function posAvx2Start(const sub, s: string; m, i, last: longint): longint;
var
  k: longint;
begin
  i := FindWide(sub, s, m, i, last, k);
  if k > 0 then
    posAvx2Start := k
  else
    posAvx2Start := posScan(sub, s, m, i, last);
end;

function posFrom(const sub, s: string; start: longint): longint;
var
  m, last: longint;
begin
  posFrom := 0;
  m := length(sub);
  if (m = 0) or (start < 1) then
    exit;
  last := length(s) - m + 1;
  { nowhere to start (and what follows can take from last without wrapping) }
  if start > last then
    exit;
  if last - start >= MinLength - 1 then
    posFrom := posAvx2Start(sub, s, m, start, last)
  else
    posFrom := posScan(sub, s, m, start, last);
end;

{ The same search without case: like CompareText, a pair is lowercased
  only where it differs, and the first character of sub, folded once,
  is scanned for in either case (docs/sysutils-review.md SU-8). }
function posFromText(const sub, s: string; start: longint): longint;
var
  i, j, last, m: longint;
  mask: QWord;
  lo, up, ca, cb, sc: char;
  ok: boolean;
begin
  posFromText := 0;
  m := length(sub);
  if (m = 0) or (start < 1) then
    exit;
  last := length(s) - m + 1;
  { nowhere to start (and what follows can take from last without wrapping) }
  if start > last then
    exit;
  lo := sub[1];
  if (lo >= 'A') and (lo <= 'Z') then
    lo := chr(ord(lo) + 32);
  up := lo;
  if (lo >= 'a') and (lo <= 'z') then
    up := chr(ord(lo) - 32);
  i := start;
  while i <= last do
  begin
    { the next place s has the first letter of sub, in either case: 16
      bytes at a time }
    while i <= last - 15 do
    begin
      mask := VectorMask((VectorLoad(TScan16, s, i) = Ord(lo)) or
                         (VectorLoad(TScan16, s, i) = Ord(up)));
      if mask <> 0 then
      begin
        i := i + CountTrailingZeros(mask);
        break;
      end;
      { (last can be maxint) }
      if last - i < 16 then
        exit;
      i := i + 16;
    end;
    if i > last then
      break;
    sc := s[i];
    if (sc = lo) or (sc = up) then
    begin
      ok := true;
      for j := 1 to m - 1 do
      begin
        ca := sub[1 + j];
        cb := s[i + j];
        if ca <> cb then
        begin
          if (ca >= 'A') and (ca <= 'Z') then
            ca := chr(ord(ca) + 32);
          if (cb >= 'A') and (cb <= 'Z') then
            cb := chr(ord(cb) + 32);
          if ca <> cb then
          begin
            ok := false;
            break;
          end;
        end;
      end;
      if ok then
      begin
        posFromText := i;
        exit;
      end;
    end;
    if i = last then
      exit;
    i := i + 1;
  end;
end;
{$pop}

{ The matches are counted, the result is made once at its final length,
  and the pieces are copied into it: no match moves the rest of the
  string (docs/sysutils-review.md SU-1). The search is in s itself: in
  place through posFrom, with a pair folded where it differs for
  rfIgnoreCase (SU-8), and the text copied is always s's. }
{$push}{$R-}{$Q-}
function StringReplace(const s, from, into: string; flags: TReplaceFlags): string;
var
  stack: array[0..255] of char;
  buf: array of char;
  p, m, k, count, last, d, first, rlen: longint;
  all, ignore: boolean;
begin
  if from = '' then
  begin
    StringReplace := s;
    exit;
  end;
  all := rfReplaceAll in flags;
  ignore := rfIgnoreCase in flags;
  m := length(from);
  count := 0;
  if ignore then
    p := posFromText(from, s, 1)
  else
    p := posFrom(from, s, 1);
  first := p;                   { (the copy below starts from it) }
  while p > 0 do
  begin
    count := count + 1;
    if all then
    begin
      if ignore then
        p := posFromText(from, s, p + m)
      else
        p := posFrom(from, s, p + m);
    end
    else
      p := 0;
  end;
  if count = 0 then
  begin
    StringReplace := s;
    exit;
  end;
  k := length(into);
  rlen := length(s) + count * (k - m);
  if rlen <= 256 then
  begin
    last := 1;
    d := 0;
    p := first;
    while count > 0 do
    begin
      putChars(s, last, stack, d, p - last);
      d := d + (p - last);
      putChars(into, 1, stack, d, k);
      d := d + k;
      last := p + m;
      count := count - 1;
      if count > 0 then
      begin
        if ignore then
          p := posFromText(from, s, last)
        else
          p := posFrom(from, s, last);
      end;
    end;
    putChars(s, last, stack, d, length(s) - last + 1);
    if rlen = 0 then
      StringReplace := ''
    else
      StringReplace := SpanToString(stack[0..rlen - 1]);
    exit;
  end;
  SetLength(buf, rlen);
  last := 1;
  d := 0;
  p := first;
  while count > 0 do
  begin
    putChars(s, last, buf, d, p - last);
    d := d + (p - last);
    putChars(into, 1, buf, d, k);
    d := d + k;
    last := p + m;
    count := count - 1;
    if count > 0 then
    begin
      if ignore then
        p := posFromText(from, s, last)
      else
        p := posFrom(from, s, last);
    end;
  end;
  putChars(s, last, buf, d, length(s) - last + 1);
  StringReplace := SpanToString(buf);
end;
{$pop}

function IsDelimiter(const delimiters, s: string; index: longint): boolean;
begin
  IsDelimiter := (index >= 1) and (index <= length(s)) and (pos(s[index], delimiters) > 0);
end;

function LastDelimiter(const delimiters, s: string): longint;
var
  i, j: longint;
  found: boolean;
begin
  i := length(s);
  found := false;
  while (i > 0) and not found do
  begin
    for j := 1 to length(delimiters) do
      if delimiters[j] = s[i] then
      begin
        found := true;
        break;
      end;
    if not found then
      i := i - 1;
  end;
  LastDelimiter := i;
end;

function StrPas(p: pchar): string;
begin
  StrPas := p;
end;

procedure pas_format(dst, fmt, args: pointer); cdecl; external name '__pas_format_to';

function Format(const fmt: string; const args: array of const): string;
var
  s: string;
begin
  unsafe
    pas_format(@s, pointer(fmt), pointer(args));
  end;
  Format := s;
end;

{ The directory separators, and on Windows the drive separator, that end
  the directory part of a file name. Both slashes count on every system,
  as in Free Pascal. }
function isNameDelim(c: char): boolean;
begin
  isNameDelim := (c = '/') or (c = '\')
  {$IFDEF MSWINDOWS} or (c = ':') {$ENDIF};
end;

function isPathDelim(c: char): boolean;
begin
  isPathDelim := (c = '/') or (c = '\');
end;

{ the position of the last character of the directory part; 0 if none }
function dirEnd(const name: string): longint;
var
  i: longint;
begin
  i := length(name);
  while (i > 0) and not isNameDelim(name[i]) do
    i := i - 1;
  dirEnd := i;
end;

function ExtractFilePath(const name: string): string;
begin
  ExtractFilePath := copy(name, 1, dirEnd(name));
end;

function ExtractFileDir(const name: string): string;
var
  n: longint;
begin
  n := dirEnd(name);
  { the separators after the last directory, but not a root's }
  while (n > 1) and isPathDelim(name[n]) and not isNameDelim(name[n - 1]) do
    n := n - 1;
  ExtractFileDir := copy(name, 1, n);
end;

function ExtractFileName(const name: string): string;
begin
  ExtractFileName := copy(name, dirEnd(name) + 1, high(longint));
end;

{ the position of the '.' that starts the extension; 0 if none }
function extStart(const name: string): longint;
var
  i: longint;
begin
  extStart := 0;
  i := length(name);
  while (i > 0) and not isNameDelim(name[i]) do
  begin
    if name[i] = '.' then
    begin
      { a name's first dot does not start an extension: .bashrc }
      if (i > 1) and not isNameDelim(name[i - 1]) then
        extStart := i;
      exit;
    end;
    i := i - 1;
  end;
end;

function ExtractFileExt(const name: string): string;
var
  p: longint;
begin
  p := extStart(name);
  if p = 0 then
    ExtractFileExt := ''
  else
    ExtractFileExt := copy(name, p, high(longint));
end;

function ChangeFileExt(const name, ext: string): string;
var
  p: longint;
begin
  p := extStart(name);
  if p = 0 then
    ChangeFileExt := name + ext
  else
    ChangeFileExt := copy(name, 1, p - 1) + ext;
end;

function IncludeTrailingPathDelimiter(const path: string): string;
begin
  if (path <> '') and isPathDelim(path[length(path)]) then
    IncludeTrailingPathDelimiter := path
  else
    IncludeTrailingPathDelimiter := path + PathDelim;
end;

function ExcludeTrailingPathDelimiter(const path: string): string;
begin
  if (path <> '') and isPathDelim(path[length(path)]) then
    ExcludeTrailingPathDelimiter := copy(path, 1, length(path) - 1)
  else
    ExcludeTrailingPathDelimiter := path;
end;

function FileExists(const name: string): boolean;
begin
  unsafe
  FileExists := sys_file_exists(pchar(name)) <> 0;
end;
end;

function DirectoryExists(const name: string): boolean;
begin
  unsafe
  DirectoryExists := sys_dir_exists(pchar(name)) <> 0;
end;
end;

function DeleteFile(const name: string): boolean;
begin
  unsafe
  DeleteFile := sys_unlink(pchar(name)) <> 0;
end;
end;

function RenameFile(const oldName, newName: string): boolean;
begin
  unsafe
  RenameFile := c_rename(pchar(oldName), pchar(newName)) = 0;
end;
end;

function CreateDir(const name: string): boolean;
begin
  unsafe
  CreateDir := sys_mkdir(pchar(name)) <> 0;
end;
end;

function RemoveDir(const name: string): boolean;
begin
  unsafe
  RemoveDir := sys_rmdir(pchar(name)) <> 0;
end;
end;

function ForceDirectories(const name: string): boolean;
var
  dir: string;
begin
  dir := ExcludeTrailingPathDelimiter(name);
  if (dir = '') or DirectoryExists(dir) then
  begin
    ForceDirectories := dir <> '';
    exit;
  end;
  if (ExtractFileDir(dir) <> dir) and (ExtractFileDir(dir) <> '') then
    if not ForceDirectories(ExtractFileDir(dir)) then
    begin
      ForceDirectories := false;
      exit;
    end;
  ForceDirectories := CreateDir(dir);
end;

function GetCurrentDir: string;
var
  buf: array[0..4095] of char;
begin
  unsafe
  if sys_getcwd(@buf[0], 4096) <> 0 then
    GetCurrentDir := StrPas(@buf[0])
  else
    GetCurrentDir := '';
end;
end;

function SetCurrentDir(const name: string): boolean;
begin
  unsafe
  SetCurrentDir := sys_chdir(pchar(name)) <> 0;
end;
end;

function GetEnvironmentVariable(const name: string): string;
begin
  unsafe
  GetEnvironmentVariable := StrPas(c_getenv(pchar(name)));
end;
end;

function IsLeapYear(year: word): boolean;
  ensures result = ((year mod 4 = 0) and ((year mod 100 <> 0) or (year mod 400 = 0)));
  modifies nothing;
begin
  IsLeapYear := (year mod 4 = 0) and ((year mod 100 <> 0) or (year mod 400 = 0));
end;

function daysInMonth(year, month: word): longint;
const
  days: array[1..12] of longint = (31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31);
begin
  if (month = 2) and IsLeapYear(year) then
    daysInMonth := 29
  else
    daysInMonth := days[month];
end;

function EncodeDate(year, month, day: word): TDateTime;
var
  y, m, era, yoe, doy, doe: int64;
begin
  if (year < 1) or (year > 9999) or (month < 1) or (month > 12) or (day < 1)
     or (day > daysInMonth(year, month)) then
  begin
    convertError('Invalid date');
    EncodeDate := 0.0;
    exit;
  end;
  { days from 1 March of year 0, then from TDateTime's 30 December 1899 }
  y := year;
  m := month;
  if m <= 2 then
    y := y - 1;
  era := y div 400;
  yoe := y - era * 400;
  if m > 2 then
    doy := (153 * (m - 3) + 2) div 5 + day - 1
  else
    doy := (153 * (m + 9) + 2) div 5 + day - 1;
  doe := yoe * 365 + yoe div 4 - yoe div 100 + doy;
  EncodeDate := era * 146097 + doe - 693899;
end;

function EncodeTime(hour, minute, second, ms: word): TDateTime;
begin
  if (hour > 23) or (minute > 59) or (second > 59) or (ms > 999) then
  begin
    convertError('Invalid time');
    EncodeTime := 0.0;
    exit;
  end;
  EncodeTime := (hour * 3600000.0 + minute * 60000.0 + second * 1000.0 + ms) / 86400000.0;
end;

procedure DecodeDate(d: TDateTime; var year, month, day: word);
var
  z, era, doe, yoe, doy, mp, y: int64;
begin
  z := trunc(d) + 693899;
  era := z div 146097;
  doe := z - era * 146097;
  yoe := (doe - doe div 1460 + doe div 36524 - doe div 146096) div 365;
  y := yoe + era * 400;
  doy := doe - (365 * yoe + yoe div 4 - yoe div 100);
  mp := (5 * doy + 2) div 153;
  day := doy - (153 * mp + 2) div 5 + 1;
  if mp < 10 then
    month := mp + 3
  else
    month := mp - 9;
  if month <= 2 then
    y := y + 1;
  year := y;
end;

procedure DecodeTime(d: TDateTime; var hour, minute, second, ms: word);
var
  total: int64;
begin
  total := round(abs(d - trunc(d)) * 86400000.0);
  if total >= 86400000 then
    total := 86399999;
  hour := total div 3600000;
  minute := (total div 60000) mod 60;
  second := (total div 1000) mod 60;
  ms := total mod 1000;
end;

function DayOfWeek(d: TDateTime): longint;
begin
  DayOfWeek := 1 + abs(trunc(d) - 1) mod 7;
end;

function Now: TDateTime;
var
  f: TTimeFields;
begin
  unsafe
    sys_localtime(f);
  end;
  Now := EncodeDate(f[0], f[1], f[2]) + EncodeTime(f[3], f[4], f[5], f[6]);
end;

function Date: TDateTime;
var
  f: TTimeFields;
begin
  unsafe
    sys_localtime(f);
  end;
  Date := EncodeDate(f[0], f[1], f[2]);
end;

function Time: TDateTime;
var
  f: TTimeFields;
begin
  unsafe
    sys_localtime(f);
  end;
  Time := EncodeTime(f[3], f[4], f[5], f[6]);
end;

{ whether fmt asks for a 12-hour clock: am/pm, a/p or ampm outside quotes }
function twelveHourClock(const fmt: string): boolean;
var
  i: longint;
  quote: char;
begin
  twelveHourClock := false;
  quote := #0;
  for i := 1 to length(fmt) do
    if quote <> #0 then
    begin
      if fmt[i] = quote then
        quote := #0;
    end
    else if (fmt[i] = '''') or (fmt[i] = '"') then
      quote := fmt[i]
    else if SameText(copy(fmt, i, 5), 'am/pm') or SameText(copy(fmt, i, 3), 'a/p')
            or SameText(copy(fmt, i, 4), 'ampm') then
      twelveHourClock := true;
end;

function FormatDateTime(const fmt: string; d: TDateTime): string;
const
  months: array[1..12] of string = ('January', 'February', 'March', 'April',
    'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December');
  days: array[1..7] of string = ('Sunday', 'Monday', 'Tuesday', 'Wednesday',
    'Thursday', 'Friday', 'Saturday');
var
  res: string;
  year, month, day, hour, minute, second, ms, h: word;
  i, n, k: longint;
  c, quote: char;
  clock12, afterHour, isMarker: boolean;

  { v with at least width digits }
  procedure number(v, width: longint);
  var
    s: string;
  begin
    s := IntToStr(v);
    while length(s) < width do
      s := '0' + s;
    res := res + s;
  end;

  { am or pm, in the case the marker was written in }
  procedure marker(const am, pm: string);
  begin
    if hour < 12 then
      res := res + am
    else
      res := res + pm;
  end;

begin
  if fmt = '' then
  begin
    FormatDateTime := FormatDateTime('c', d);
    exit;
  end;
  DecodeDate(d, year, month, day);
  DecodeTime(d, hour, minute, second, ms);
  clock12 := twelveHourClock(fmt);
  afterHour := false;
  res := '';
  i := 1;
  while i <= length(fmt) do
  begin
    c := LowerCase(copy(fmt, i, 1))[1];
    n := 1;
    while (i + n <= length(fmt)) and (LowerCase(copy(fmt, i + n, 1)) = c) do
      n := n + 1;
    isMarker := false;
    case c of
      'y':
        if n <= 2 then
          number(year mod 100, 2)
        else
          number(year, 4);
      'm':
        if afterHour and (n <= 2) then
          number(minute, n)
        else if n <= 2 then
          number(month, n)
        else if n = 3 then
          res := res + copy(months[month], 1, 3)
        else
          res := res + months[month];
      'd':
        case n of
          1, 2: number(day, n);
          3: res := res + copy(days[DayOfWeek(d)], 1, 3);
          4: res := res + days[DayOfWeek(d)];
          5: res := res + FormatDateTime('yyyy-mm-dd', d);
        else
          res := res + FormatDateTime('d mmmm yyyy', d);
        end;
      'h':
        begin
          h := hour;
          if clock12 then
          begin
            h := hour mod 12;
            if h = 0 then
              h := 12;
          end;
          if n = 1 then
            number(h, 1)
          else
            number(h, 2);
        end;
      'n':
        if n = 1 then
          number(minute, 1)
        else
          number(minute, 2);
      's':
        if n = 1 then
          number(second, 1)
        else
          number(second, 2);
      'z':
        if n < 3 then
          number(ms, 1)
        else
          number(ms, 3);
      't':
        if n = 1 then
          res := res + FormatDateTime('hh:nn', d)
        else
          res := res + FormatDateTime('hh:nn:ss', d);
      'c':
        begin
          n := 1;
          res := res + FormatDateTime('yyyy-mm-dd', d);
          if (hour <> 0) or (minute <> 0) or (second <> 0) then
            res := res + ' ' + FormatDateTime('hh:nn:ss', d);
        end;
      'a':
        if SameText(copy(fmt, i, 5), 'am/pm') then
        begin
          isMarker := true;
          n := 5;
          marker(copy(fmt, i, 2), copy(fmt, i + 3, 2));
        end
        else if SameText(copy(fmt, i, 3), 'a/p') then
        begin
          isMarker := true;
          n := 3;
          marker(copy(fmt, i, 1), copy(fmt, i + 2, 1));
        end
        else if SameText(copy(fmt, i, 4), 'ampm') then
        begin
          isMarker := true;
          n := 4;
          marker('AM', 'PM');
        end
        else
          res := res + copy(fmt, i, n);
      '/':
        for k := 1 to n do
          res := res + '-';
      '''', '"':
        begin
          quote := fmt[i];
          n := 1;
          while (i + n <= length(fmt)) and (fmt[i + n] <> quote) do
          begin
            res := res + fmt[i + n];
            n := n + 1;
          end;
          n := n + 1; { the closing quote }
        end;
    else
      res := res + copy(fmt, i, n);
    end;
    { an m after an hour is a minute; punctuation and quoted text between them
      keep it so, a space or another field does not }
    if c = 'h' then
      afterHour := true
    else if isMarker or (c in ['y', 'm', 'd', 'n', 's', 'z', 't', 'c', ' ']) then
      afterHour := false;
    i := i + n;
  end;
  FormatDateTime := res;
end;

function DateTimeToStr(d: TDateTime): string;
begin
  DateTimeToStr := FormatDateTime('c', d);
end;

function DateToStr(d: TDateTime): string;
begin
  DateToStr := FormatDateTime('ddddd', d);
end;

function TimeToStr(d: TDateTime): string;
begin
  TimeToStr := FormatDateTime('tt', d);
end;

function GetTickCount64: int64;
begin
  GetTickCount64 := sys_tick_ms;
end;

procedure rt_heap_stats(var out: Int64); cdecl; external name '__pas_heap_stats';
function rt_heap_memsize(p: pointer): PtrUInt; cdecl; external name '__pas_heap_memsize';
procedure rt_heap_scan; cdecl; external name '__pas_hd_scan';
function rt_heap_expect(p: pointer): longint; cdecl; external name '__pas_heap_expect';
function rt_heap_unexpect(p: pointer): longint; cdecl; external name '__pas_heap_unexpect';

function GetFPCHeapStatus: TFPCHeapStatus;
var
  st: array[0..3] of Int64;
  r: TFPCHeapStatus;
begin
  rt_heap_stats(st[0]);
  r.MaxHeapSize := PtrUInt(st[2]);
  r.MaxHeapUsed := PtrUInt(st[2]);
  r.CurrHeapSize := PtrUInt(st[1]);
  r.CurrHeapUsed := PtrUInt(st[1]);
  r.CurrHeapFree := 0;
  GetFPCHeapStatus := r;
end;

function GetHeapStatus: THeapStatus;
var
  st: array[0..3] of Int64;
  r: THeapStatus;
begin
  rt_heap_stats(st[0]);
  FillChar(r, SizeOf(r), 0);
  r.TotalAddrSpace := Cardinal(st[1]);
  r.TotalCommitted := Cardinal(st[1]);
  r.TotalAllocated := Cardinal(st[1]);
  GetHeapStatus := r;
end;

function MemSize(p: pointer): PtrUInt;
begin
  MemSize := rt_heap_memsize(p);
end;

procedure ScanMemoryPoolForCorruptions;
begin
  rt_heap_scan;
end;

function RegisterExpectedMemoryLeak(P: pointer): Boolean;
begin
  RegisterExpectedMemoryLeak := rt_heap_expect(P) <> 0;
end;

function UnregisterExpectedMemoryLeak(P: pointer): Boolean;
begin
  UnregisterExpectedMemoryLeak := rt_heap_unexpect(P) <> 0;
end;

function AllocMem(Size: PtrUInt): pointer;
var
  p: pointer;
  c: PChar;
begin
  unsafe
    GetMem(p, Size);
    c := PChar(p);
    if Size > 0 then
      FillChar(c^, Size, 0);
  end;
  AllocMem := p;
end;

procedure Sleep(ms: longint);
begin
  unsafe
  sys_sleep(ms);
end;
end;

{ GUIDs }

function CreateGUID(var g: TGUID): longint;
var
  ok: longint;
begin
  unsafe
  ok := sys_random_bytes(g, SizeOf(TGUID));
  end;
  if ok = 0 then
    CreateGUID := 1
  else
  begin
    g.D3 := (g.D3 and $0FFF) or $4000; { version 4 }
    g.D4[0] := (g.D4[0] and $3F) or $80; { variant 10 }
    CreateGUID := 0;
  end;
end;

function GUIDToString(const g: TGUID): string;
const
  digits: string = '0123456789ABCDEF';
var
  s: string;
  i, k: longint;
  v: longword;
  procedure put(value: longword; count: longint);
  var
    j: longint;
  begin
    for j := count - 1 downto 0 do
    begin
      i := i + 1;
      s[i] := digits[((value shr (4 * j)) and 15) + 1];
    end;
  end;
begin
  SetLength(s, 38);
  i := 0;
  i := i + 1;
  s[i] := '{';
  put(g.D1, 8);
  i := i + 1;
  s[i] := '-';
  put(g.D2, 4);
  i := i + 1;
  s[i] := '-';
  put(g.D3, 4);
  i := i + 1;
  s[i] := '-';
  put(g.D4[0], 2);
  put(g.D4[1], 2);
  i := i + 1;
  s[i] := '-';
  for k := 2 to 7 do
  begin
    v := g.D4[k];
    put(v, 2);
  end;
  i := i + 1;
  s[i] := '}';
  GUIDToString := s;
end;

function hexValue(c: char): longint;
begin
  if (c >= '0') and (c <= '9') then
    hexValue := ord(c) - ord('0')
  else if (c >= 'A') and (c <= 'F') then
    hexValue := ord(c) - ord('A') + 10
  else if (c >= 'a') and (c <= 'f') then
    hexValue := ord(c) - ord('a') + 10
  else
    hexValue := -1;
end;

function TryStringToGUID(const s: string; var g: TGUID): boolean;
var
  r: TGUID;
  k: longint;
  bad: boolean;
  { the hex digits at position p of s, count of them }
  function number(p, count: longint): longword;
  var
    j, x: longint;
    n: longword;
  begin
    n := 0;
    for j := p to p + count - 1 do
    begin
      x := hexValue(s[j]);
      if x < 0 then
        bad := true
      else
        n := (n shl 4) or longword(x);
    end;
    number := n;
  end;
begin
  TryStringToGUID := false;
  if (Length(s) <> 38) or (s[1] <> '{') or (s[38] <> '}') or (s[10] <> '-') or
     (s[15] <> '-') or (s[20] <> '-') or (s[25] <> '-') then
    exit;
  bad := false;
  r.D1 := number(2, 8);
  r.D2 := number(11, 4);
  r.D3 := number(16, 4);
  r.D4[0] := number(21, 2);
  r.D4[1] := number(23, 2);
  for k := 2 to 7 do
    r.D4[k] := number(26 + 2 * (k - 2), 2);
  if bad then
    exit;
  g := r;
  TryStringToGUID := true;
end;

function StringToGUID(const s: string): TGUID;
var
  g: TGUID;
begin
  if not TryStringToGUID(s, g) then
    convertError('"' + s + '" is not a valid GUID value');
  StringToGUID := g;
end;

function IsEqualGUID(const a, b: TGUID): boolean;
var
  i: longint;
begin
  IsEqualGUID := false;
  if (a.D1 <> b.D1) or (a.D2 <> b.D2) or (a.D3 <> b.D3) then
    exit;
  for i := 0 to 7 do
    if a.D4[i] <> b.D4[i] then
      exit;
  IsEqualGUID := true;
end;

{$IFDEF P3_OBJFPC}
{ ---- TStringBuilder ---- }

function sbStrLen(const s: string): Integer;
begin
  sbStrLen := Length(s);
end;

constructor TStringBuilder.Create(aCapacity: Integer);
begin
  inherited Create;
  FLength := 0;
  if aCapacity < 0 then
    raise Exception.Create('TStringBuilder capacity cannot be negative');
  FCapacity := aCapacity;
  if FCapacity > 0 then
    SetLengthRaw(FBuf, FCapacity);
end;

procedure TStringBuilder.Grow(MinCap: Integer);
var
  NewCap: Integer;
begin
  if MinCap <= FCapacity then
    exit;
  if FCapacity = 0 then
    NewCap := 16
  else if FCapacity > High(Integer) div 2 then
    NewCap := High(Integer)
  else
    NewCap := FCapacity * 2;
  if NewCap < MinCap then
    NewCap := MinCap;
  SetLengthRaw(FBuf, NewCap);
  FCapacity := NewCap;
end;

procedure TStringBuilder.EnsureCapacity(MinCap: Integer);
begin
  if MinCap > FCapacity then
    Grow(MinCap);
end;

function TStringBuilder.GetChar(Index: Integer): Char;
begin
  if (Index < 0) or (Index >= FLength) then
    raise Exception.Create('TStringBuilder index out of bounds');
  Result := FBuf[Index + 1];
end;

procedure TStringBuilder.SetChar(Index: Integer; C: Char);
begin
  if (Index < 0) or (Index >= FLength) then
    raise Exception.Create('TStringBuilder index out of bounds');
  FBuf[Index + 1] := C;
end;

procedure TStringBuilder.SetLengthProp(NewLen: Integer);
begin
  if NewLen < 0 then
    raise Exception.Create('TStringBuilder length cannot be negative');
  if NewLen > FCapacity then
    Grow(NewLen);
  FLength := NewLen;
end;

procedure TStringBuilder.SetCapacity(NewCap: Integer);
begin
  if NewCap < FLength then
    raise Exception.Create('TStringBuilder capacity cannot be less than Length');
  if NewCap <> FCapacity then
  begin
    SetLengthRaw(FBuf, NewCap);
    FCapacity := NewCap;
  end;
end;

function TStringBuilder.Append(const s: string): TStringBuilder;
var
  N, I: Integer;
begin
  N := sbStrLen(s);
  if N > 0 then
  begin
    if FLength + N > FCapacity then
      Grow(FLength + N);
    for I := 1 to N do
      FBuf[FLength + I] := s[I];
    Inc(FLength, N);
  end;
  Result := Self;
end;

function TStringBuilder.Append(c: Char): TStringBuilder;
begin
  if FLength + 1 > FCapacity then
    Grow(FLength + 1);
  Inc(FLength);
  FBuf[FLength] := c;
  Result := Self;
end;

function TStringBuilder.Append(v: Integer): TStringBuilder;
begin
  Result := Append(IntToStr(v));
end;

function TStringBuilder.Append(v: Int64): TStringBuilder;
begin
  Result := Append(IntToStr(v));
end;

function TStringBuilder.Append(v: Double): TStringBuilder;
begin
  Result := Append(FloatToStr(v));
end;

function TStringBuilder.Append(v: Boolean): TStringBuilder;
begin
  if v then
    Result := Append('True')
  else
    Result := Append('False');
end;

function TStringBuilder.AppendLine: TStringBuilder;
begin
  Result := Append(LineEnding);
end;

function TStringBuilder.AppendLine(const s: string): TStringBuilder;
begin
  Append(s);
  Result := Append(LineEnding);
end;

function TStringBuilder.Insert(Index: Integer; const s: string): TStringBuilder;
var
  N, I: Integer;
begin
  if (Index < 0) or (Index > FLength) then
    raise Exception.Create('TStringBuilder index out of bounds');
  N := sbStrLen(s);
  if N > 0 then
  begin
    if FLength + N > FCapacity then
      Grow(FLength + N);
    for I := FLength downto Index + 1 do
      FBuf[I + N] := FBuf[I];
    for I := 1 to N do
      FBuf[Index + I] := s[I];
    Inc(FLength, N);
  end;
  Result := Self;
end;

function TStringBuilder.Remove(StartIndex, Len: Integer): TStringBuilder;
var
  I: Integer;
begin
  if (StartIndex < 0) or (Len < 0) or (StartIndex + Len > FLength) then
    raise Exception.Create('TStringBuilder range out of bounds');
  if Len > 0 then
  begin
    for I := StartIndex + 1 to FLength - Len do
      FBuf[I] := FBuf[I + Len];
    Dec(FLength, Len);
  end;
  Result := Self;
end;

function TStringBuilder.Clear: TStringBuilder;
begin
  FLength := 0;
  Result := Self;
end;

function TStringBuilder.ToString: string;
begin
  if FLength = 0 then
    Result := ''
  else
    Result := Copy(FBuf, 1, FLength);
end;

function TStringBuilder.ToString(StartIndex, Len: Integer): string;
begin
  if (StartIndex < 0) or (Len < 0) or (StartIndex + Len > FLength) then
    raise Exception.Create('TStringBuilder range out of bounds');
  if Len = 0 then
    Result := ''
  else
    Result := Copy(FBuf, StartIndex + 1, Len);
end;
{$ENDIF}

end.
