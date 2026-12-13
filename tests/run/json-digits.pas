{ unit json reads numbers 8 digits at a time: the value of every number
  (integer part and fraction of any length, leading zeros, exponents, the
  19-digit and 64-bit limits, bytes that only look like digits) is what the
  digit-by-digit reader gave. The expected output was made with that reader.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/json-digits.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/json-digits.expected
}
program jsondigits;
{$H+}{$Q-}{$R-}
uses sysutils, json;

var
  Seed: QWord = 88172645463325252;
  Hash: QWord = 14695981039346656037;

function Rnd(N: Integer): Integer;
begin
  Seed := Seed xor (Seed shl 13);
  Seed := Seed xor (Seed shr 7);
  Seed := Seed xor (Seed shl 17);
  Result := Integer((Seed shr 11) mod QWord(N));
end;

procedure Mix(V: QWord);
begin
  Hash := (Hash xor V) * 1099511628211;
end;

function Describe(const S: string): string;
var
  R: TJsonReader;
  D: Double;
  Q: QWord;
begin
  try
    R := TJsonReader.Create(S);
    try
      R.Read;
      case R.NumberKind of
        jnInt64:
          begin
            Result := 'i' + IntToStr(R.AsInt64);
            Mix(QWord(R.AsInt64));
          end;
        jnUInt64:
          begin
            Result := 'u' + UIntToStr(R.AsUInt64);
            Mix(R.AsUInt64);
          end;
      else
        D := R.AsDouble;
        Move(D, Q, 8);
        Result := 'd' + IntToHex(Int64(Q), 16);
        Mix(Q);
      end;
    finally
      R.Free;
    end;
  except
    on E: EJsonError do
    begin
      Result := 'error';
      Mix(7);
    end;
  end;
end;

function Digits(N: Integer; Zeros: Boolean): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to N do
    if Zeros and (Rnd(3) = 0) then
      Result := Result + '0'
    else
      Result := Result + Chr(48 + Rnd(10));
end;

const
  Edge: array[0..39] of string = (
    '0', '-0', '7', '12345678', '123456789', '1234567890123456', '12345678901234567',
    '1234567890123456789', '12345678901234567890', '18446744073709551615',
    '18446744073709551616', '9223372036854775807', '9223372036854775808',
    '-9223372036854775808', '-9223372036854775809', '0.5', '0.00000001',
    '0.000000012345678', '0.12345678', '0.123456789', '1.12345678', '1.1234567',
    '65.613616999999977', '-122.87216299999997', '0.00000000000000000001',
    '1.0000000000000000000001', '123456789.12345678901234567890',
    '99999999999999999999.99999999', '1e5', '1.5e300', '1.5e-300', '12345678e-9',
    '0.12345678e2', '1234567812345678', '12345678.', '1.2345678a', '1.2345678:',
    '1.2345678/', '1.234567/9', '00000000.5');
var
  I, Kind: Integer;
  S: string;
begin
  for I := 0 to High(Edge) do
    Writeln(Edge[I], ' ', Describe(Edge[I]));
  for I := 1 to 40000 do
  begin
    S := '';
    if Rnd(4) = 0 then
      S := '-';
    S := S + Chr(49 + Rnd(9)) + Digits(Rnd(24), False);
    Kind := Rnd(8);
    if Kind < 6 then
      S := S + '.' + Digits(1 + Rnd(26), Kind = 0);
    if Rnd(6) = 0 then
      S := S + 'e' + IntToStr(Rnd(60) - 30);
    if Rnd(50) = 0 then
      S := S + Chr(33 + Rnd(14));  { a stray byte after the number }
    Mix(Length(S));
    Describe(S);
  end;
  Writeln('hash ', IntToHex(Int64(Hash), 16));
end.
