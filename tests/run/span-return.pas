{ A function can return a span (TSpan<T>, TReadOnlySpan<T>) that views what a
  const or var parameter (or Self) holds; the compiler checks that it does not
  view a local, a by-value parameter or a temporary (tests/sema/span-return).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/span-return.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/span-return.expected
  RUN: %p3 --mode=objfpc --safe=verified -c %s -o %t.safe.o
}
program spanreturn;
{$H+}
uses sysutils;

type
  TText = specialize TReadOnlySpan<Char>;
  TBytes = specialize TSpan<Byte>;

  TBuffer = class
    Data: array of Byte;
    constructor Create(N: Integer);
    function Part(Lo, Hi: Integer): TBytes;
    function Whole: TBytes;
  end;

  TPair = record
    Items: array[0..3] of Integer;
  end;

constructor TBuffer.Create(N: Integer);
var
  I: Integer;
begin
  SetLength(Data, N);
  for I := 0 to N - 1 do
    Data[I] := I + 1;
end;

function TBuffer.Part(Lo, Hi: Integer): TBytes;
begin
  Result := Data[Lo..Hi];
end;

function TBuffer.Whole: TBytes;
begin
  Result := Part(0, High(Data));
end;

function Head(const S: string; N: Integer): TText;
begin
  Result := S[1..N];
end;

function Tail(const S: string; N: Integer): TText;
var
  All: TText;
begin
  All := S[1..Length(S)];        // a local span of S's data
  Result := All[N..High(All)];
end;

function Between(const S: string; Lo, Hi: Integer): TText;
begin
  if Lo > Hi then
    Exit(S[1..0]);
  Result := Head(S, Hi);
  Result := Result[Lo..High(Result)];
end;

function Pick(const A, B: string; First: Boolean): TText;
begin
  if First then
    Result := A[1..1]
  else
    Result := B[1..1];
end;

function FirstTwo(var P: TPair): specialize TSpan<Integer>;
begin
  Result := P.Items[0..1];
end;

function Words(const S: array of Integer; N: Integer): specialize TReadOnlySpan<Integer>;
begin
  Result := S[0..N - 1];
end;

procedure Show(T: TText);
var
  I: Integer;
begin
  for I := 0 to High(T) do
    Write(T[I]);
  WriteLn;
end;

procedure Run;
var
  Buf: TBuffer;
  B: TBytes;
  T: TText;
  I, Sum: Integer;
  Nums: array[0..4] of Integer;
  S: string;
  P: TPair;
  F: specialize TSpan<Integer>;
begin
  T := Head('hello world', 5);
  Show(T);
  Show(Tail('hello world', 6));
  Show(Between('hello world', 3, 7));
  Show(Between('abc', 3, 1));
  Show(Pick('x', 'y', True));
  Show(Pick('x', 'y', False));
  S := 'kept in a variable';
  T := Head(S, 4);               // the argument is a variable: fine
  Show(T);
  Show(Head(S + '!', 6));        // a temporary, used within the statement

  Buf := TBuffer.Create(8);
  try
    B := Buf.Part(2, 4);
    Sum := 0;
    for I := 0 to High(B) do
      Sum := Sum + B[I];
    WriteLn('part=', Length(B), ' sum=', Sum);
    B[0] := 100;                 // writes through to the buffer
    WriteLn('data[2]=', Buf.Data[2], ' whole=', Length(Buf.Whole));
  finally
    Buf.Free;
  end;

  for I := 0 to 4 do
    Nums[I] := I * I;
  WriteLn('words=', Length(Words(Nums, 3)), ' last=', Words(Nums, 3)[2]);

  for I := 0 to 3 do
    P.Items[I] := I + 10;
  F := FirstTwo(P);
  F[1] := 99;                    // writes through to the record
  WriteLn('pair=', P.Items[0], ',', P.Items[1], ',', P.Items[2]);
end;

begin
  Run;
end.
