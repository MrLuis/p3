{ A cancelled await of an async routine that was called waits until the routine has
  left: it was cancelled too, and may still use what its caller frees next. An await
  used to raise EOperationCancelled at once, and the object was used after it was
  freed. The same for the tasks of a WhenAll. A result that is there is not lost. A
  task of the pool, and one that is not cancelled, are not waited for.

  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/await-cancelled.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/await-cancelled.expected
}
program awaitcancelled;
uses sysutils, threading;
type
  TThing = class
    destructor Destroy; override;
  end;
var
  Freed, Late: Integer;
  Go: specialize TAtomic<Integer>;

destructor TThing.Destroy;
begin
  Inc(Freed);
  inherited Destroy;
end;

{ computes: nothing in it that a cancellation ends }
function Work(Ms: Integer): async;
var
  T: Int64;
begin
  T := GetTickCount64;
  while GetTickCount64 - T < Ms do
    ;
end;

{ uses Thing until its end, which comes some time after it was cancelled }
function Uses_(Thing: TThing): async Integer;
begin
  Result := 1;
  try
    scope
      spawn Work(100);
      Sleep(60000);
    end;
  finally
    if Freed > 0 then
      Inc(Late);
  end;
end;

{ the same, one call further in }
function UsesInside(Thing: TThing): async Integer;
begin
  Result := await Uses_(Thing);
end;

function KeepsResult: async Integer;
begin
  Result := 0;
  try
    Sleep(60000);
  except
    on E: EOperationCancelled do
      Result := 7;
  end;
end;

function FailsLeaving: async Integer;
begin
  Result := 0;
  try
    Sleep(60000);
  finally
    raise Exception.Create('could not close');
  end;
end;

{ blocks its thread of the pool until Go }
function Blocks: async Integer;
begin
  while Go.Load = 0 do
    ;
  Result := 1;
end;

function Single_: async Integer;
begin
  Result := 0;
  scope TCancelToken.Create.WithTimeout(20)
    var Thing := TThing.Create;
    try
      Result := await Uses_(Thing);
    finally
      Thing.Free;
    end;
  end;
end;

function Nested: async Integer;
begin
  Result := 0;
  scope TCancelToken.Create.WithTimeout(20)
    var Thing := TThing.Create;
    try
      Result := await UsesInside(Thing);
    finally
      Thing.Free;
    end;
  end;
end;

{ cancelled before the await }
function Already(K: TCancelToken): async Integer;
begin
  Result := 0;
  scope K
    var Thing := TThing.Create;
    try
      var T := Uses_(Thing);
      K.Cancel;
      Result := await T;
    finally
      Thing.Free;
    end;
  end;
end;

{ the first ends at once, the others take longer }
function All_: async Integer;
begin
  Result := 0;
  scope TCancelToken.Create.WithTimeout(20)
    var Thing := TThing.Create;
    try
      var Ts: array of async Integer;
      SetLength(Ts, 4);
      Ts[0] := FailsLeaving;
      for var I := 1 to 3 do
        Ts[I] := Uses_(Thing);
      await WhenAll(Ts);
    finally
      Thing.Free;
    end;
  end;
end;

function GetsResult: async Integer;
begin
  Result := 0;
  scope TCancelToken.Create.WithTimeout(20)
    Result := await KeepsResult;
  end;
end;

function GetsFailure: async Integer;
begin
  Result := 0;
  scope TCancelToken.Create.WithTimeout(20)
    Result := await FailsLeaving;
  end;
end;

function OfThePool: async Integer;
begin
  Result := 0;
  scope TCancelToken.Create.WithTimeout(20)
    Result := await Pool.Run(Blocks);
  end;
end;

function Value(Ms: Integer): async Integer;
begin
  Sleep(Ms);
  Result := 5;
end;

{ T was started outside the scope, and goes on }
function NotCancelled: async Integer;
begin
  Result := 0;
  var T := Value(300);
  try
    scope TCancelToken.Create.WithTimeout(20)
      Result := await T;
    end;
  except
    on E: EOperationCancelled do
      Write('not waited for, then ');
  end;
  Result := await T;
end;

procedure Show(const What: string; T: async Integer);
var
  R: string;
begin
  try
    R := IntToStr(Wait(T));
  except
    on E: Exception do
      R := E.ClassName + ': ' + E.Message;
  end;
  { (time for a task that was left behind) }
  Wait(Value(250));
  WriteLn(What, ': ', R, ', freed ', Freed, ', used after that ', Late);
  Freed := 0;
  Late := 0;
end;

begin
  Go := specialize TAtomic<Integer>.Create(0);
  Show('one', Single_);
  Show('nested', Nested);
  Show('already cancelled', Already(TCancelToken.Create));
  Show('all', All_);
  Show('result', GetsResult);
  Show('failure', GetsFailure);
  Show('pool', OfThePool);
  Go.Store(1);
  Show('not cancelled', NotCancelled);
end.
