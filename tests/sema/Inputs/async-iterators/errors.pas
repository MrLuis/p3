program errors;
{$H+}
uses threading;

function Fetch: async Integer;
begin
  Result := 1;
end;

function Waits: async iterator Integer;
begin
  yield await Fetch;
end;

function Plain: iterator Integer;
begin
  yield 1;
end;

function SyncWaits: iterator Integer;
begin
  yield await Fetch; // await needs an async routine
end;

function Generic: async iterator Integer;
begin
  yield from Plain;                 // fine: a plain iterator
end;

function PlainFromAsync: iterator Integer;
begin
  yield from Waits;  // it cannot wait
end;

procedure Consumers;
var
  A: async iterator Integer;
  S: iterator Integer;
begin
  A := Waits;
  S := A;  // not the same type
  A := Plain;  // not the same type
  for var X in Waits do  // use for await
    WriteLn(X);
  while IteratorNext(A) do  // use for await
    WriteLn(IteratorValue(A));
  for await var Y in Waits do  // not in an async routine
    WriteLn(Y);
  var (V, Ok) := await S.TryReceive;  // only async iterators
end;

function Good: async Integer;
begin
  Result := 0;
  for await var X in Waits do
    Result := Result + X;
  var It := Waits;
  var (V, Ok) := await It.TryReceive;
  if Ok then
    Result := Result + V;
end;

begin
end.
