{ VectorLookup16 and VectorDot. Lookup: every lane takes the table's lane
  its index names, an index of 16 or more gives 0 (also with the top bit set,
  where pshufb alone would zero by that bit and otherwise use the low four);
  the table lookup of a hex digit as a use. Dot: bytes against the scalar
  loop, signed and unsigned, wider integers, and reals in lane order. The
  same under -O2 and in --mode=tp.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/vector-lookup-dot.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/vector-lookup-dot.expected
  RUN: %p3 --mode=tp %s -o %t.tp
  RUN: %t.tp | diff - %S/vector-lookup-dot.expected
}
program vectorlookupdot;
type
  TB16 = vector[16] of Byte;
  TS16 = vector[16] of ShortInt;
  TI4 = vector[4] of LongInt;
  TW8 = vector[8] of Word;
  TF4 = vector[4] of Single;
  TD2 = vector[2] of Double;

var
  Tab, Idx, Res: array[0..15] of Byte;
  Hex: array[0..15] of Byte;
  Sb: array[0..15] of ShortInt;
  Sc: array[0..15] of ShortInt;
  I4a, I4b: array[0..3] of LongInt;
  W8a, W8b: array[0..7] of Word;
  F4a, F4b: array[0..3] of Single;
  D2a, D2b: array[0..1] of Double;
  I, N: Integer;
  Want, Got: Int64;
  UWant: QWord;
  FWant: Single;
  Bad: Integer;

procedure Check(What: Integer; Ok: Boolean);
begin
  if not Ok then
  begin
    WriteLn('FAIL ', What);
    Inc(Bad);
  end;
end;

begin
  Bad := 0;
  N := ParamCount; { 0: nothing is known at compile time }
  for I := 0 to 15 do
  begin
    Tab[I] := I * 7 + 3 + N;
    Idx[I] := (I * 5 + N) mod 24;
  end;
  Idx[3] := 200;
  Idx[9] := 255;
  Idx[12] := 128;
  Idx[13] := 15;
  VectorStore(@Res, VectorLookup16(VectorLoad(TB16, @Tab), VectorLoad(TB16, @Idx)));
  for I := 0 to 15 do
    if Idx[I] < 16 then
      Check(100 + I, Res[I] = Tab[Idx[I]])
    else
      Check(200 + I, Res[I] = 0);

  { hex digits: the nibble of a byte to its ASCII }
  for I := 0 to 15 do
    Hex[I] := Ord('0') + I + N;
  for I := 8 to 15 do
    Hex[I] := Ord('a') + I - 10 + N;
  for I := 0 to 15 do
    Idx[I] := I;
  VectorStore(@Res, VectorLookup16(VectorLoad(TB16, @Hex), VectorLoad(TB16, @Idx)));
  for I := 0 to 15 do
    Check(300 + I, Res[I] = Hex[I]);

  { dot, bytes: unsigned and signed }
  UWant := 0;
  Want := 0;
  for I := 0 to 15 do
  begin
    Tab[I] := 255 - I * 3 + N;
    Idx[I] := I * 17 + N;
    Sb[I] := I * 9 - 70 + N;
    Sc[I] := 100 - I * 11 + N;
    UWant := UWant + QWord(Tab[I]) * Idx[I];
    Want := Want + Sb[I] * Sc[I];
  end;
  Check(401, VectorDot(VectorLoad(TB16, @Tab), VectorLoad(TB16, @Idx)) = UWant);
  Check(402, VectorDot(VectorLoad(TS16, @Sb), VectorLoad(TS16, @Sc)) = Want);

  { dot, wider integers: products beyond 32 bits }
  for I := 0 to 3 do
  begin
    I4a[I] := 2000000000 - I * 100000000 + N;
    I4b[I] := -1000000000 + I * 70000000 + N;
  end;
  Want := 0;
  for I := 0 to 3 do
    Want := Want + Int64(I4a[I]) * I4b[I];
  Got := VectorDot(VectorLoad(TI4, @I4a), VectorLoad(TI4, @I4b));
  Check(403, Got = Want);
  UWant := 0;
  for I := 0 to 7 do
  begin
    W8a[I] := 65535 - I + N;
    W8b[I] := 60000 + I * 500 + N;
    UWant := UWant + QWord(W8a[I]) * W8b[I];
  end;
  Check(404, VectorDot(VectorLoad(TW8, @W8a), VectorLoad(TW8, @W8b)) = UWant);

  { dot, reals: in lane order }
  FWant := 0;
  for I := 0 to 3 do
  begin
    F4a[I] := 1.5 * (I + 1 + N);
    F4b[I] := 0.25 * (I - 2 + N);
    FWant := FWant + F4a[I] * F4b[I];
  end;
  Check(405, VectorDot(VectorLoad(TF4, @F4a), VectorLoad(TF4, @F4b)) = FWant);
  D2a[0] := 1.0e100; D2a[1] := 1.0;
  D2b[0] := 1.0e100; D2b[1] := -1.0e100 + N;
  Check(406, VectorDot(VectorLoad(TD2, @D2a), VectorLoad(TD2, @D2b)) = D2a[0] * D2b[0] + D2a[1] * D2b[1]);

  if Bad = 0 then
    WriteLn('ok');
end.
