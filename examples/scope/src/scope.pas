{ `scope` and `borrowed` parameters.

  A `const scope` closure parameter promises the callback does not outlive the
  call, so a lambda passed for it keeps what it uses on the caller's stack: no
  heap frame, one indirect call. A `borrowed` parameter promises the object is
  only used during the call: the compiler rejects storing, returning or
  capturing it (see the commented-out mistakes at the end of Report).

  Build and run:  ../../p3 && bin/scope }
program scope;

uses sysutils;

type
  TVisit = reference to procedure(Index, Value: Integer);
  TPredicate = reference to function(Value: Integer): Boolean;

  TSeries = class
    Name: string;
    Data: array of Integer;
    constructor Create(const AName: string; const AData: array of Integer);
  end;

constructor TSeries.Create(const AName: string; const AData: array of Integer);
var
  I: Integer;
begin
  Name := AName;
  SetLength(Data, Length(AData));
  for I := 0 to High(AData) do
    Data[I] := AData[I];
end;

{ Calls Visit for each value. Visit is `scope`: it can be called, or passed on to
  another `scope` parameter, and nothing else. }
procedure ForEach(borrowed S: TSeries; const scope Visit: TVisit);
var
  I: Integer;
begin
  for I := 0 to High(S.Data) do
    Visit(I, S.Data[I]);
end;

function CountIf(borrowed S: TSeries; const scope Test: TPredicate): Integer;
begin
  Result := 0;
  ForEach(S, procedure(i, v) => if Test(v) then Inc(Result));
end;

procedure Report(borrowed S: TSeries);
var
  Sum, Largest, Evens: Integer;
  Alias: TSeries;
begin
  Sum := 0;
  Largest := Low(Integer);
  // These lambdas use Sum and Largest of Report. They are passed for `scope`
  // parameters, so they run on Report's stack frame; nothing is allocated.
  ForEach(S, procedure(i, v) => Inc(Sum, v));
  ForEach(S, procedure(i, v) => if v > Largest then Largest := v);
  Evens := CountIf(S, function(v) => v mod 2 = 0);
  Alias := S; // a local copy of a borrowed object is fine
  WriteLn(Alias.Name, ': sum=', Sum, ' largest=', Largest, ' even=', Evens);

  // Each of these is a compile error:
  //   Kept := S;                                  borrowed: cannot be stored
  //   Exit(S);                                    borrowed: cannot be returned
  //   Saved := Visit;       (in ForEach)          scope: cannot be copied
  //   Later := procedure => WriteLn(S.Name);      a closure would keep S
end;

var
  Prices, Counts: TSeries;
begin
  Prices := TSeries.Create('prices', [12, 7, 30, 4, 18]);
  Counts := TSeries.Create('counts', [3, 8, 2]);
  try
    Report(Prices);
    Report(Counts);
  finally
    Counts.Free;
    Prices.Free;
  end;
end.
