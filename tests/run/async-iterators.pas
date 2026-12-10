{ async iterator T (objfpc): an iterator whose body may await. The consumer,
  an async routine, reads it with for await (or await it.TryReceive); each
  time the body waits, the consumer's task waits with it, so other tasks run.
  Dropping it early runs its finally parts, an exception in its body comes
  out of the for await, and the consumer's token cancels its waits.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/async-iterators.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/async-iterators.expected
  RUN: %p3 --mode=objfpc -g %s -o %t.g
  RUN: %t.g | diff - %S/async-iterators.expected
}
{$H+}
program asynciterators;

uses sysutils, threading;

type
  TPoint = record
    X, Y: Integer;
  end;

  TFeed = class
    Base: Integer;
    function Numbers(Count: Integer): async iterator Integer;
  end;

function Fetch(I, Ms: Integer): async Integer;
begin
  Sleep(Ms);
  Result := I * 10;
end;

{ values that need a wait to make }
function Words(Count: Integer): async iterator string;
begin
  for var i := 1 to Count do
  begin
    var v := await Fetch(i, 3);
    yield `word${v}`;
  end;
end;

function Points(Count: Integer): async iterator TPoint;
var
  P: TPoint;
begin
  for var i := 1 to Count do
  begin
    P.X := await Fetch(i, 1);
    P.Y := -i;
    yield P;
  end;
end;

function TFeed.Numbers(Count: Integer): async iterator Integer;
begin
  for var i := 1 to Count do
  begin
    var n := await Fetch(i, 1);
    yield Base + n;
  end;
end;

{ its finally part runs when the consumer leaves early }
function Guarded: async iterator Integer;
begin
  try
    for var i := 1 to 100 do
    begin
      await Fetch(i, 1);
      yield i;
    end;
  finally
    WriteLn('  guarded: cleanup');
  end;
end;

function Failing: async iterator Integer;
begin
  yield 1;
  await Fetch(0, 1);
  raise Exception.Create('boom');
end;

{ an async iterator can yield from another }
function Both: async iterator string;
begin
  yield 'first';
  yield from Words(2);
  yield 'last';
end;

function Slow: async iterator Integer;
begin
  yield 1;
  Sleep(5000);
  yield 2;
end;

function Basic: async Integer;
begin
  Result := 0;
  for await var w in Words(3) do
  begin
    WriteLn('  ', w);
    Inc(Result);
  end;
end;

function Records: async Integer;
begin
  Result := 0;
  for await var P in Points(3) do
    Result := Result + P.X + P.Y;
end;

function Methods: async Integer;
var
  F: TFeed;
begin
  F := TFeed.Create;
  F.Base := 100;
  Result := 0;
  for await var N in F.Numbers(3) do
    Result := Result + N;
  F.Free;
end;

function Early: async Integer;
begin
  Result := 0;
  for await var N in Guarded do
  begin
    Result := N;
    if N = 3 then break;
  end;
  WriteLn('  left the loop');
end;

function Fails: async string;
begin
  Result := 'none';
  try
    for await var N in Failing do
      WriteLn('  got ', N);
  except
    on E: Exception do
      Result := E.Message;
  end;
end;

function Chained: async Integer;
begin
  Result := 0;
  for await var S in Both do
  begin
    WriteLn('  ', S);
    Inc(Result);
  end;
end;

{ the explicit form, as a channel's TryReceive }
function Explicit: async Integer;
var
  It: async iterator string;
begin
  It := Words(2);
  Result := 0;
  while true do
  begin
    var (S, Ok) := await It.TryReceive;
    if not Ok then break;
    WriteLn('  ', S);
    Inc(Result);
  end;
end;

{ two consumers wait on the same thread's tasks at once }
function Sum(Count, Ms: Integer): async Integer;
begin
  Result := 0;
  for await var P in Points(Count) do
    Result := Result + P.X;
end;

function Together: async Integer;
var
  A, B: async Integer;
begin
  scope nil
    A := spawn Sum(4, 1);
    B := spawn Sum(3, 1);
  end;
  Result := await A + await B;
end;

{ a cancelled token ends the consumer's wait inside the body }
function Cancelled(K: TCancelToken): async string;
begin
  Result := 'finished';
  try
    scope K
      spawn begin
        for await var N in Slow do
          WriteLn('  slow ', N);
      end;
      spawn begin
        Sleep(20);
        K.Cancel;
      end;
    end;
  except
    on E: EOperationCancelled do
      Result := 'cancelled';
  end;
end;

{ (what a routine prints comes before its line, not between its pieces) }
procedure Show(const Name: string; const Value: string);
begin
  WriteLn(Name, ': ', Value);
end;

var
  K: TCancelToken;
begin
  Show('basic', IntToStr(Wait(Basic)));
  Show('records', IntToStr(Wait(Records)));
  Show('methods', IntToStr(Wait(Methods)));
  Show('early', IntToStr(Wait(Early)));
  Show('fails', Wait(Fails));
  Show('chained', IntToStr(Wait(Chained)));
  Show('explicit', IntToStr(Wait(Explicit)));
  Show('together', IntToStr(Wait(Together)));
  K := TCancelToken.Create;
  Show('cancelled', Wait(Cancelled(K)));
end.
