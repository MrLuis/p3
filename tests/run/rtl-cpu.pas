{ The cpu unit: what is true of the answer on every machine, not what the
  machine is. Features of the other family are always False, a wider
  extension implies the narrower one it is built on, names are the ones the
  compiler takes in [Target('...')], the list is the features that are set,
  and the answer
  agrees with itself.
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/rtl-cpu.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/rtl-cpu.expected
  }
{$H+}
program rtl_cpu;
uses cpu;

var
  f: TCpuFeature;
  bad: longint;
  list: string;
begin
  writeln('family known: ',
    (CpuFamily = 'x86_64') or (CpuFamily = 'x86') or (CpuFamily = 'aarch64') or (CpuFamily = 'other'));

  { the other family is False }
  bad := 0;
  for f := cfSSE42 to cfBMI2 do
    if (CpuFamily <> 'x86_64') and (CpuFamily <> 'x86') and CpuHas(f) then
      bad := bad + 1;
  for f := cfAVX512F to cfAVX512VL do
    if (CpuFamily <> 'x86_64') and (CpuFamily <> 'x86') and CpuHas(f) then
      bad := bad + 1;
  for f := cfNEON to cfSME2 do
    if (CpuFamily <> 'aarch64') and CpuHas(f) then
      bad := bad + 1;
  writeln('other family false: ', bad = 0);

  { AVX2 needs AVX, AVX-512 needs AVX2, and AArch64 always has NEON }
  writeln('avx2 => avx: ', (not CpuHas(cfAVX2)) or CpuHas(cfAVX));
  writeln('avx512 => avx2: ', (not CpuHas(cfAVX512F)) or CpuHas(cfAVX2));
  writeln('avx512bw, vl => f: ',
    ((not CpuHas(cfAVX512BW)) and (not CpuHas(cfAVX512VL))) or CpuHas(cfAVX512F));
  writeln('aarch64 => neon: ', (CpuFamily <> 'aarch64') or CpuHas(cfNEON));
  writeln('sve2 => sve: ', (not CpuHas(cfSVE2)) or CpuHas(cfSVE));
  writeln('sme2 => sme: ', (not CpuHas(cfSME2)) or CpuHas(cfSME));

  { the list is exactly the features that are set, by name }
  list := CpuFeatureList;
  bad := 0;
  for f := cfSSE42 to cfSME2 do
  begin
    if CpuHas(f) <> (Pos(' ' + CpuFeatureName(f) + ' ', ' ' + list + ' ') > 0) then
      bad := bad + 1;
  end;
  writeln('list matches: ', bad = 0);

  { CpuDisable turns features off for CpuHas, CpuReset asks the processor again }
  for f := cfSSE42 to cfSME2 do
    CpuDisable(f);
  writeln('all disabled: ', (CpuFeatureList = '') and not CpuHas(cfAVX2) and
          not CpuHas(cfNEON));
  CpuReset;
  writeln('reset: ', CpuFeatureList = list);

  { the names }
  writeln(CpuFeatureName(cfAVX2), ' ', CpuFeatureName(cfAVX512BW), ' ',
          CpuFeatureName(cfNEON), ' ', CpuFeatureName(cfCRC32), ' ',
          CpuFeatureName(cfSSE42), ' ', CpuFeatureName(cfSVE2), ' ',
          CpuFeatureName(cfSME), ' ', CpuFeatureName(cfSME2));
end.
