{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Testing: the unit test framework behind `p3 test`. A test is a
  procedure without parameters marked [Test]; it fails by calling Fail or a
  Check routine (or by raising an exception). `p3 test` writes a program that
  calls RunTest for each, and prints one line per test. }
unit testing;

{$H+}

interface

uses sysutils;

type
  TTestProc = procedure;

{ Fails the running test. }
procedure Fail(const msg: string);
procedure Check(cond: boolean; const msg: string = '');
procedure CheckEquals(expected, actual: int64; const msg: string = ''); overload;
procedure CheckEquals(const expected, actual: string; const msg: string = ''); overload;
procedure CheckEquals(expected, actual: double; epsilon: double; const msg: string = ''); overload;

{ Runs one test (unless --filter or --list says otherwise). }
procedure RunTest(const name: string; proc: TTestProc);
{ After the last test: the summary line; the exit status (0 if all passed). }
function Finish: longint;

implementation

type
  ETestFailure = class(Exception);

var
  passed, failed, skipped: longint;
  filter: string;
  listOnly: boolean;
  inited: boolean;

function suffix(const msg: string): string;
begin
  if msg = '' then result := '' else result := ' (' + msg + ')';
end;

procedure Fail(const msg: string);
begin
  raise ETestFailure.Create(msg);
end;

procedure Check(cond: boolean; const msg: string);
begin
  if not cond then
  begin
    if msg = '' then Fail('check failed') else Fail(msg);
  end;
end;

procedure CheckEquals(expected, actual: int64; const msg: string);
begin
  if expected <> actual then
    Fail('expected ' + IntToStr(expected) + ' but got ' + IntToStr(actual) +
         suffix(msg));
end;

procedure CheckEquals(const expected, actual: string; const msg: string);
begin
  if expected <> actual then
    Fail('expected ''' + expected + ''' but got ''' + actual + '''' +
         suffix(msg));
end;

procedure CheckEquals(expected, actual: double; epsilon: double; const msg: string);
begin
  if abs(expected - actual) > epsilon then
    Fail('expected ' + FloatToStr(expected) + ' but got ' + FloatToStr(actual) +
         suffix(msg));
end;

procedure init;
var
  i: longint;
  a: string;
begin
  inited := true;
  for i := 1 to paramcount do
  begin
    a := paramstr(i);
    if a = '--list' then
      listOnly := true
    else if copy(a, 1, 9) = '--filter=' then
      filter := copy(a, 10, length(a));
  end;
end;

function oneLine(const s: string): string;
var
  i: longint;
begin
  result := s;
  for i := 1 to length(result) do
    if (result[i] = #10) or (result[i] = #13) then
      result[i] := ' ';
end;

procedure RunTest(const name: string; proc: TTestProc);
begin
  if not inited then
    init;
  if listOnly then
  begin
    writeln('p3test: test ', name);
    exit;
  end;
  if (filter <> '') and (pos(filter, name) = 0) then
  begin
    skipped := skipped + 1;
    exit;
  end;
  try
    proc;
    passed := passed + 1;
    writeln('p3test: ok ', name);
  except
    on e: Exception do
    begin
      failed := failed + 1;
      writeln('p3test: fail ', name, ': ', oneLine(e.Message));
    end;
  end;
end;

function Finish: longint;
begin
  if listOnly then
  begin
    result := 0;
    exit;
  end;
  writeln('p3test: ', passed, ' passed, ', failed, ' failed');
  if failed > 0 then result := 1 else result := 0;
end;

end.
