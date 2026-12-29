{ Typed and untyped files over 2 and 4 GB: FileSize, FilePos, Seek and Eof.
  On Windows their positions were cut to 32 bits: FileSize was -1988100096 for
  a file of 2.2 GB, and Seek past 2 GB stopped the program. The file is given
  its size and never written, so it is made at once.
  RUN: rm -rf %t.dir && mkdir -p %t.dir
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: cd %t.dir && %t | diff - %S/file-over-4gb.expected
  RUN: rm -rf %t.dir
  }
{$H+}
program fileover4gb;
uses sysutils;

{$IFDEF MSWINDOWS}
function CreateFileA(name: PChar; access, share: Cardinal; security: Pointer;
                     how, flags: Cardinal; template: Pointer): Pointer; stdcall;
  external 'kernel32' name 'CreateFileA';
function SetFilePointerEx(h: Pointer; distance: Int64; newPos: Pointer;
                          method: Cardinal): LongInt; stdcall;
  external 'kernel32' name 'SetFilePointerEx';
function SetEndOfFile(h: Pointer): LongInt; stdcall; external 'kernel32' name 'SetEndOfFile';
function CloseHandle(h: Pointer): LongInt; stdcall; external 'kernel32' name 'CloseHandle';

function MakeBig(const Name: string; Size: Int64): Boolean;
var
  h: Pointer;
begin
  h := CreateFileA(PChar(Name), $40000000 { write }, 0, nil, 2 { a new one }, 128, nil);
  Result := (SetFilePointerEx(h, Size, nil, 0) <> 0) and (SetEndOfFile(h) <> 0);
  CloseHandle(h);
end;
{$ELSE}
function c_truncate(name: PChar; size: Int64): LongInt; cdecl; external 'c' name 'truncate';

function MakeBig(const Name: string; Size: Int64): Boolean;
var
  t: text;
begin
  Assign(t, Name); Rewrite(t); Close(t);
  Result := c_truncate(PChar(Name), Size) = 0;
end;
{$ENDIF}

type
  TPair = record A, B: LongInt; end;

procedure Look(Size: Int64);
var
  bytes: file of Byte;
  pairs: file of TPair;
  blocks: file;
  b: Byte;
  p: TPair;
begin
  if not MakeBig('big.bin', Size) then
    Writeln('big.bin could not be made');
  Assign(bytes, 'big.bin'); Reset(bytes);
  Write('bytes ', FileSize(bytes), ' ', Eof(bytes));
  Seek(bytes, Size - 1);
  Write(' at ', FilePos(bytes), ' ', Eof(bytes));
  Read(bytes, b);
  Writeln(' read ', b, ' at ', FilePos(bytes), ' ', Eof(bytes));
  Close(bytes);
  Assign(pairs, 'big.bin'); Reset(pairs);
  Write('pairs ', FileSize(pairs));
  Seek(pairs, FileSize(pairs) - 1);
  Read(pairs, p);
  Writeln(' read ', p.A + p.B, ' at ', FilePos(pairs), ' ', Eof(pairs));
  Close(pairs);
  Assign(blocks, 'big.bin'); Reset(blocks, 1024);
  Write('blocks ', FileSize(blocks));
  Seek(blocks, FileSize(blocks));
  Writeln(' at ', FilePos(blocks), ' ', Eof(blocks));
  Close(blocks);
  DeleteFile('big.bin');
end;

begin
  Look(Int64(2200) * 1024 * 1024);
  Look(Int64(4400) * 1024 * 1024);
end.
