{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Cpu: which instruction set extensions the processor running the
  program has, so that one executable can use AVX2 where it exists and run
  everywhere (see "SIMD vectors" in the README):

    if CpuHas(cfAVX2) then CountAvx2(p, n) else CountGeneric(p, n);

  where CountAvx2 is a routine marked [Target('avx2')]: the compiler lets it
  use AVX2 whatever the program is built for, and calling it on a processor
  without AVX2 is an illegal instruction, so only call it after CpuHas.

  The processor is asked once, when the program starts (the unit's
  first CpuHas; runtime/cpu.c, __pas_cpu_features: a few microseconds, more
  in some virtual machines, so a program that never asks never pays). x86
  features also need the operating system to save the wider registers,
  which is checked: a CPU with AVX in a system that does not save its
  registers says no. A feature of another family (cfNEON on x86-64) is
  always False, and the answer does not depend on how the program was built.

  CpuDisable and CpuReset are for tests and for comparing code paths: they
  change the answer CpuHas gives, not the processor. Call them while one
  thread runs (at the start of a program or a test). }
unit cpu;

{$H+}

interface

type
  { The order is the bit of each in __pas_cpu_features: do not change it. }
  TCpuFeature = (
    { x86-64 }
    cfSSE42, cfPOPCNT, cfAVX, cfAVX2, cfFMA, cfBMI2,
    cfAVX512F, cfAVX512BW, cfAVX512VL,
    { AArch64 }
    cfNEON, cfAES, cfCRC32, cfLSE, cfDOTPROD, cfSVE,
    cfSVE2, cfSME, cfSME2);

{ Whether the processor has f. }
function CpuHas(f: TCpuFeature): boolean;

{ Makes CpuHas(f) False from now on (the code paths of f's absence can be run
  and tested on a machine that has it). CpuReset asks the processor again. }
procedure CpuDisable(f: TCpuFeature);
procedure CpuReset;

{ The name the compiler knows f by, in [Target('...')] and -mattr: 'avx2',
  'avx512bw', 'neon', 'crc', ... }
function CpuFeatureName(f: TCpuFeature): string;

{ The features the processor has, by those names, separated by blanks:
  'sse4.2 popcnt avx avx2 fma bmi2'. }
function CpuFeatureList: string;

{ 'x86_64', 'x86' (32-bit), 'aarch64' or 'other': the processor family the program was
  built for. }
function CpuFamily: string;

implementation

[NoOwnerEffects]
function cpu_features: QWord; cdecl; external name '__pas_cpu_features';

var
  { 0 until the processor was asked; then the features, with the top bit
    set: one word, so that a thread reads both or neither }
  Mask: QWord;

function Detect: QWord;
begin
  Detect := cpu_features or (QWord(1) shl 63);
end;

function CpuHas(f: TCpuFeature): boolean;
var
  m: QWord;
begin
  m := Mask;
  if m = 0 then
  begin
    m := Detect;
    Mask := m;
  end;
  CpuHas := ((m shr Ord(f)) and 1) <> 0;
end;

procedure CpuDisable(f: TCpuFeature);
var
  m: QWord;
begin
  m := Mask;
  if m = 0 then
    m := Detect;
  Mask := m and not (QWord(1) shl Ord(f));
end;

procedure CpuReset;
begin
  Mask := 0;
end;

function CpuFeatureName(f: TCpuFeature): string;
begin
  case f of
    cfSSE42: CpuFeatureName := 'sse4.2';
    cfPOPCNT: CpuFeatureName := 'popcnt';
    cfAVX: CpuFeatureName := 'avx';
    cfAVX2: CpuFeatureName := 'avx2';
    cfFMA: CpuFeatureName := 'fma';
    cfBMI2: CpuFeatureName := 'bmi2';
    cfAVX512F: CpuFeatureName := 'avx512f';
    cfAVX512BW: CpuFeatureName := 'avx512bw';
    cfAVX512VL: CpuFeatureName := 'avx512vl';
    cfNEON: CpuFeatureName := 'neon';
    cfAES: CpuFeatureName := 'aes';
    cfCRC32: CpuFeatureName := 'crc';
    cfLSE: CpuFeatureName := 'lse';
    cfDOTPROD: CpuFeatureName := 'dotprod';
    cfSVE: CpuFeatureName := 'sve';
    cfSVE2: CpuFeatureName := 'sve2';
    cfSME: CpuFeatureName := 'sme';
    cfSME2: CpuFeatureName := 'sme2';
  end;
end;

function CpuFeatureList: string;
var
  f: TCpuFeature;
  r: string;
begin
  r := '';
  for f := cfSSE42 to cfSME2 do
    if CpuHas(f) then
    begin
      if r <> '' then
        r := r + ' ';
      r := r + CpuFeatureName(f);
    end;
  CpuFeatureList := r;
end;

function CpuFamily: string;
begin
  {$IFDEF CPUX86_64}
  CpuFamily := 'x86_64';
  {$ELSE}
  {$IFDEF CPUAARCH64}
  CpuFamily := 'aarch64';
  {$ELSE}
  CpuFamily := {$IFDEF CPUX86} 'x86' {$ELSE} 'other' {$ENDIF};
  {$ENDIF}
  {$ENDIF}
end;

end.
