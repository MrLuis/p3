{ On 32-bit Windows, an external routine declared stdcall is called as the
  Windows API is: the callee takes its parameters off the stack, and the
  linker's name has their size (_MulDiv@12). Called in a loop, with a cdecl one
  between: a stack that is not kept level would end the program.
  REQUIRES: run-i386
  RUN: %p3 --mode=objfpc --target=i686-w64-mingw32 %s -o %t
  RUN: %run-i386 %t | tr -d '\r' | diff - %S/stdcall-x86.expected
  RUN: %p3 --mode=objfpc --target=i686-w64-mingw32 -O2 %s -o %t.fast
  RUN: %run-i386 %t.fast | tr -d '\r' | diff - %S/stdcall-x86.expected
}
program StdcallX86;

type
  TPoint = record X, Y: LongInt end;
  TRect = record Left, Top, Right, Bottom: LongInt end;

function MulDiv(a, b, c: LongInt): LongInt; stdcall; external 'kernel32';
function lstrlenA(p: PChar): LongInt; stdcall; external 'kernel32';
function abs32(i: LongInt): LongInt; cdecl; external 'c' name 'abs';
procedure SetLastError(code: LongWord); stdcall; external 'kernel32';
function GetLastError: LongWord; stdcall; external 'kernel32';
{ a record by value, and one by address }
function PtInRect(constref r: TRect; p: TPoint): LongInt; stdcall; external 'user32';

var
  i, total: LongInt;
  r: TRect;
  p: TPoint;
begin
  total := 0;
  for i := 1 to 100000 do
    total := total + MulDiv(i, 6, 3) mod 7 - abs32(-2) + lstrlenA('hello');
  writeln('total ', total);
  SetLastError(1234);
  writeln('error ', GetLastError);
  r.Left := 10; r.Top := 20; r.Right := 30; r.Bottom := 40;
  p.X := 15; p.Y := 25;
  writeln('in ', PtInRect(r, p) <> 0);
  p.Y := 40;
  writeln('in ', PtInRect(r, p) <> 0);
end.
