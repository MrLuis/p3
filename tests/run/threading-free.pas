{ A completion or a channel is freed right after the scope that waited for it was
  cancelled. The waits ended with EOperationCancelled at once, but the tasks in
  Task, Receive and Send are still on their way out of it then: they used its
  lock after it was freed, and the program crashed (at its end, on Windows,
  once in some hundred runs of completion.pas).

  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/threading-free.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/threading-free.expected
}
program threadingfree;
uses sysutils, threading;
type
  TIntDone = specialize TCompletion<Integer>;
  TWords = specialize TChannel<string>;

function OneCompletion(K: TCancelToken): async Integer;
var
  C: TIntDone;
begin
  Result := 0;
  C := TIntDone.Create;
  try
    scope K
      for var I := 1 to 4 do
        spawn begin
          var X := await C.Task;
          WriteLn('never ', X);
        end;
      spawn begin
        K.Cancel;
      end;
    end;
  except
    on E: EOperationCancelled do
      Result := 1;
  end;
  C.Free;
end;

function OneChannel(K: TCancelToken): async Integer;
var
  C, D: TWords;
begin
  Result := 0;
  C := TWords.Create;
  D := TWords.Create(1);
  await D.Send('full');
  try
    scope K
      for var I := 1 to 2 do
      begin
        spawn begin
          var V := await C.Receive;
          WriteLn('never ', V);
        end;
        spawn begin
          await D.Send('never');
        end;
      end;
      spawn begin
        var (V, Got) := await C.TryReceive;
        WriteLn('never ', V, Got);
      end;
      spawn begin
        K.Cancel;
      end;
    end;
  except
    on E: EOperationCancelled do
      Result := 1;
  end;
  C.Free;
  D.Free;
end;

{ the task that waited frees the completion while SetResult is still in it }
function OneResult: async Integer;
var
  C: TIntDone;
begin
  C := TIntDone.Create;
  scope nil
    spawn begin
      C.SetResult(1);
    end;
    Result := await C.Task;
    C.Free;
  end;
end;

var
  A, B, C: Integer;
begin
  A := 0;
  B := 0;
  C := 0;
  for var I := 1 to 1000 do
  begin
    A := A + Wait(OneCompletion(TCancelToken.Create));
    B := B + Wait(OneChannel(TCancelToken.Create));
    C := C + Wait(OneResult);
  end;
  WriteLn(A, ' ', B, ' ', C);
end.
