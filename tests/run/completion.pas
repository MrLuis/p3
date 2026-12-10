{ TCompletion<T> (unit threading): a value that a callback, an event loop or
  a thread gives later; `await C.Task` waits for it in any number of tasks.
  SetResult gives the value, SetError makes the wait raise ECompletionError,
  Cancel makes it raise EOperationCancelled; a second completion is refused
  (Set raises, TrySet gives False). The waiting task is cancelled with its
  scope.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/completion.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/completion.expected
  RUN: %p3 --mode=objfpc -g %s -o %t.g
  RUN: %t.g | diff - %S/completion.expected
}
{$H+}
program completion;

uses sysutils, threading;

type
  TIntDone = specialize TCompletion<Integer>;
  TStrDone = specialize TCompletion<string>;
  TPoint = record
    X, Y: Integer;
  end;
  TPointDone = specialize TCompletion<TPoint>;
  TCount = specialize TAtomic<Integer>;
  TCallback = reference to procedure(Value: Integer);

{ what an event loop does: calls back later, on another thread }
function CallLater(Ms, Answer: Integer; const OnDone: TCallback): async;
begin
  Sleep(Ms);
  OnDone(Answer);
end;

function GiveString(C: TStrDone; Ms: Integer; const V: string): async;
begin
  Sleep(Ms);
  C.SetResult(V);
end;

function GivePoint(C: TPointDone; Ms: Integer; X, Y: Integer): async;
var
  P: TPoint;
begin
  Sleep(Ms);
  P.X := X;
  P.Y := Y;
  C.SetResult(P);
end;

function GiveError(C: TIntDone; Ms: Integer; const Msg: string): async;
begin
  Sleep(Ms);
  C.SetError(Msg);
end;

function GiveCancel(C: TIntDone; Ms: Integer): async;
begin
  Sleep(Ms);
  C.Cancel;
end;

function Operation(Ms, Answer: Integer): async Integer;
var
  C: TIntDone;
  Bg: async;
begin
  C := TIntDone.Create;
  Bg := Pool.Run(CallLater(Ms, Answer, procedure(V: Integer) => C.SetResult(V)));
  Result := await C.Task;
  await Bg;
  C.Free;
end;

function Later: async Integer;
begin
  Result := await Operation(5, 42) + await Operation(1, 8);
end;

function Early: async Integer;
var
  C: TIntDone;
begin
  C := TIntDone.Create;
  C.SetResult(7);
  Result := await C.Task + await C.Task;
  C.Free;
end;

function Strings: async string;
var
  C: TStrDone;
  Bg: async;
begin
  C := TStrDone.Create;
  Bg := Pool.Run(GiveString(C, 2, 'hello there'));
  Result := await C.Task;
  await Bg;
  C.Free;
end;

function Records: async Integer;
var
  C: TPointDone;
  Bg: async;
  P: TPoint;
begin
  C := TPointDone.Create;
  Bg := Pool.Run(GivePoint(C, 2, 3, 4));
  P := await C.Task;
  Result := P.X * P.Y;
  await Bg;
  C.Free;
end;

function Failing: async string;
var
  C: TIntDone;
  Bg: async;
begin
  C := TIntDone.Create;
  Bg := Pool.Run(GiveError(C, 2, 'the server said no'));
  try
    Result := IntToStr(await C.Task);
  except
    on E: ECompletionError do
      Result := E.ClassName + ': ' + E.Message;
  end;
  await Bg;
  C.Free;
end;

function Cancelling: async string;
var
  C: TIntDone;
  Bg: async;
begin
  C := TIntDone.Create;
  Bg := Pool.Run(GiveCancel(C, 2));
  try
    Result := IntToStr(await C.Task);
  except
    on E: EOperationCancelled do
      Result := 'cancelled';
  end;
  await Bg;
  C.Free;
end;

function Pick(Cond: Boolean; const Yes, No: string): string;
begin
  if Cond then
    Result := Yes
  else
    Result := No;
end;

function Twice: async string;
var
  C: TIntDone;
begin
  C := TIntDone.Create;
  Result := Pick(C.IsCompleted, 'done', 'pending');
  C.SetResult(1);
  Result := Result + ' ' + Pick(C.IsCompleted, 'done', 'pending');
  Result := Result + ' ' + Pick(C.TrySetResult(2), 'again', 'refused');
  Result := Result + ' ' + Pick(C.TrySetError('x'), 'again', 'refused');
  C.Cancel;
  try
    C.SetResult(3);
  except
    on E: ECompletionError do
      Result := Result + ' ' + E.Message;
  end;
  Result := Result + ' ' + IntToStr(await C.Task);
  C.Free;
end;

{ several tasks wait for the same completion }
function Waiters: async Integer;
var
  C: TIntDone;
  Total: TCount;
begin
  C := TIntDone.Create;
  Total := TCount.Create(0);
  scope nil
    for var I := 1 to 3 do
      spawn begin
        Total.Add(await C.Task);
      end;
    spawn begin
      Sleep(5);
      C.SetResult(10);
    end;
  end;
  Result := Total.Load;
  Total.Free;
  C.Free;
end;

{ a cancelled scope ends the wait for a completion nobody gives }
function Abandoned(K: TCancelToken): async string;
var
  C: TIntDone;
begin
  C := TIntDone.Create;
  Result := 'finished';
  try
    scope K
      spawn begin
        var X := await C.Task;
        WriteLn('never ', X);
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
  C.Free;
end;

procedure Show(const Name, Value: string);
begin
  WriteLn(Name, ': ', Value);
end;

var
  K: TCancelToken;
begin
  Show('later', IntToStr(Wait(Later)));
  Show('early', IntToStr(Wait(Early)));
  Show('strings', Wait(Strings));
  Show('records', IntToStr(Wait(Records)));
  Show('failing', Wait(Failing));
  Show('cancelling', Wait(Cancelling));
  Show('twice', Wait(Twice));
  Show('waiters', IntToStr(Wait(Waiters)));
  K := TCancelToken.Create;
  Show('abandoned', Wait(Abandoned(K)));
end.
