program sme;
{ C := A * B for two 256 x 256 matrices of singles, four ways:

    1. scalar: three loops.
    2. vector[4] of Single: four columns of a row of C at a time. Every
       x86-64 and AArch64 processor has it.
    3. SVE (AArch64): vector[*] of Single, as many columns as the register
       holds, masks for the tail. The routine is marked [Target('sve')], so
       the program needs no option; CpuHas(cfSVE) tells if it may run.
    4. SME (AArch64): one outer product per step. A tile of ZA is a block of
       C, VL x VL singles (VL = 4 to 16 at the streaming vector lengths
       there are); step K adds column K of A times row K of B to it. A column
       of A is a vector when A is stored transposed, so that is done first.
       The routine is [LocallyStreaming, NewZA, Target('sme')]: it switches
       to streaming mode itself, so it is called as any other; CpuHas(cfSME)
       tells if it may be.

  The data are small whole numbers, so every sum is exact and the ways agree
  exactly. The program prints which ways this processor can run, whether
  they agree, and how long each takes. Nothing to pass; try
      p3 -O2 && bin/sme
  and, to see the choice the program makes without SME or SVE on a machine
  that has them,
      bin/sme off }
uses sysutils, cpu;

const
  Size = 256;

type
  PSingle = ^Single;
  TMatrix = array[0..Size * Size - 1] of Single;
  TS4 = vector[4] of Single;
{$IFDEF CPUAARCH64}
  TSX = vector[*] of Single;
  TMX = vector[* 4] of Boolean;
{$ENDIF}
  TKernel = procedure;

var
  A, AT, B, C, Ref: TMatrix;

function c_clock: Int64; cdecl; external 'c' name 'clock';

function Now: Double;
begin
  Now := c_clock / 1000000;
end;

procedure Fill;
var
  I, K: longint;
  Seed: QWord;
begin
  Seed := 88172645463325252; { xorshift64 }
  for I := 0 to Size * Size - 1 do
  begin
    Seed := Seed xor (Seed shl 13);
    Seed := Seed xor (Seed shr 7);
    Seed := Seed xor (Seed shl 17);
    A[I] := (Seed shr 20) and 3;
    B[I] := (Seed shr 40) and 3;
  end;
  for I := 0 to Size - 1 do
    for K := 0 to Size - 1 do
      AT[K * Size + I] := A[I * Size + K];
end;

{ 1. scalar }
procedure MulScalar;
var
  I, J, K: longint;
  S: Single;
begin
  for I := 0 to Size - 1 do
    for J := 0 to Size - 1 do
    begin
      S := 0;
      for K := 0 to Size - 1 do
        S := S + A[I * Size + K] * B[K * Size + J];
      C[I * Size + J] := S;
    end;
end;

{ 2. four columns at a time: row I of C is the sum over K of A[I,K] times
  row K of B }
procedure MulVector;
var
  I, J, K: longint;
  Acc, Row: TS4;
  Av: Single;
begin
  for I := 0 to Size - 1 do
    for J := 0 to Size div 4 - 1 do
    begin
      Acc := VectorLoad(TS4, @C[I * Size + J * 4]) * 0;
      for K := 0 to Size - 1 do
      begin
        Av := A[I * Size + K];
        Row := VectorLoad(TS4, @B[K * Size + J * 4]);
        Acc := VectorFma(Row, Av, Acc);
      end;
      VectorStore(@C[I * Size + J * 4], Acc);
    end;
end;

{$IFDEF CPUAARCH64}
{ 3. as many columns as the register holds }
[Target('sve')]
procedure MulSve;
var
  I, J, K: Int64;
  M: TMX;
  Acc: TSX;
begin
  for I := 0 to Size - 1 do
  begin
    J := 0;
    while J < Size do
    begin
      M := VectorWhile(TSX, J, Size);
      Acc := VectorLoad(TSX, @C[I * Size + J], M) * 0;
      for K := 0 to Size - 1 do
        Acc := VectorFma(VectorLoad(TSX, @B[K * Size + J], M),
                         A[I * Size + K], Acc);
      VectorStore(@C[I * Size + J], Acc, M);
      J := J + VectorLen(TSX);
    end;
  end;
end;

{ 4. one VL x VL block of C in a tile of ZA, an outer product per K }
[LocallyStreaming, NewZA, Target('sme')]
procedure MulSme;
var
  I0, J0, K, R, VL, Rows: Int64;
  MI, MJ: TMX;
begin
  VL := VectorLen(TSX);
  I0 := 0;
  while I0 < Size do
  begin
    MI := VectorWhile(TSX, I0, Size);
    J0 := 0;
    while J0 < Size do
    begin
      MJ := VectorWhile(TSX, J0, Size);
      TileZero;
      for K := 0 to Size - 1 do
        TileMopa(0, MI, MJ, VectorLoad(TSX, @AT[K * Size + I0], MI),
                 VectorLoad(TSX, @B[K * Size + J0], MJ));
      Rows := Size - I0;
      if Rows > VL then
        Rows := VL;
      for R := 0 to Rows - 1 do
        TileStoreRow(0, R, MJ, @C[(I0 + R) * Size + J0]);
      J0 := J0 + VL;
    end;
    I0 := I0 + VL;
  end;
end;
{$ENDIF}

function Same: boolean;
var
  I: longint;
begin
  Same := True;
  for I := 0 to Size * Size - 1 do
    if C[I] <> Ref[I] then
      Same := False;
end;

function TimeKernel(F: TKernel): Double;
var
  T, Best: Double;
  R: longint;
begin
  Best := 1e9;
  for R := 1 to 3 do
  begin
    T := Now;
    F;
    T := Now - T;
    if T < Best then
      Best := T;
  end;
  TimeKernel := Best * 1000;
end;

procedure Report(const Name: string; F: TKernel);
var
  I: longint;
begin
  for I := 0 to Size * Size - 1 do
    C[I] := -1;
  F;
  if Same then
    writeln(Name, ' agrees')
  else
    writeln(Name, ' DIFFERS');
  writeln('  ', Name, ': ', TimeKernel(F):0:2, ' ms');
end;

begin
  if (ParamCount > 0) and (ParamStr(1) = 'off') then
  begin
    CpuDisable(cfSVE);
    CpuDisable(cfSME);
  end;
  Fill;
  MulScalar;
  Move(C, Ref, SizeOf(C));
  write('matrix ', Size, ' x ', Size, ', ', CpuFamily, ': scalar, vector');
  if CpuHas(cfSVE) then
    write(', SVE');
  if CpuHas(cfSME) then
    write(', SME');
  writeln;
  Report('scalar', @MulScalar);
  Report('vector[4]', @MulVector);
{$IFDEF CPUAARCH64}
  if CpuHas(cfSVE) then
    Report('SVE', @MulSve);
  if CpuHas(cfSME) then
    Report('SME', @MulSme);
{$ENDIF}
end.
