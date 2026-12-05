/* SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception */
/*
 * The processor's features (the cpu unit): which instruction set extensions
 * the CPU running the program has.
 *
 * This file is in the library (libpascalrt.a) and NOT in libpascalrt.ll, the
 * runtime's IR that p3 links into optimized programs: the x86 code holds
 * inline assembly (xgetbv), and the self-hosted compiler's LLVM has no
 * assembly parser to emit it from a program's module (see runtime/CMakeLists.txt).
 */
#include "pascalrt.h"

#include <stddef.h>
#include <stdint.h>
#if defined(__x86_64__) || defined(__i386__)
#include <cpuid.h>
#elif defined(__aarch64__) && defined(__linux__)
#include <sys/auxv.h>
#elif defined(__aarch64__) && defined(__APPLE__)
#include <sys/sysctl.h>
#endif

/* The CPU features the running processor has (the cpu unit, TCpuFeature:
 * the bit of a feature is its position there). Nothing is cached here (the
 * runtime has no static variables): the unit keeps the answer. x86 reads
 * cpuid, and trusts a vector register file only where the operating system
 * saves it (XGETBV); AArch64 reads the auxiliary vector (Linux) or sysctl
 * (macOS). Other targets: none. */
#define CPU_SSE42 (1ULL << 0)
#define CPU_POPCNT (1ULL << 1)
#define CPU_AVX (1ULL << 2)
#define CPU_AVX2 (1ULL << 3)
#define CPU_FMA (1ULL << 4)
#define CPU_BMI2 (1ULL << 5)
#define CPU_AVX512F (1ULL << 6)
#define CPU_AVX512BW (1ULL << 7)
#define CPU_AVX512VL (1ULL << 8)
#define CPU_NEON (1ULL << 9)
#define CPU_AES (1ULL << 10)
#define CPU_CRC32 (1ULL << 11)
#define CPU_LSE (1ULL << 12)
#define CPU_DOTPROD (1ULL << 13)
#define CPU_SVE (1ULL << 14)
#define CPU_SVE2 (1ULL << 15)
#define CPU_SME (1ULL << 16)
#define CPU_SME2 (1ULL << 17)

#if defined(__aarch64__) && defined(__APPLE__)
static int cpu_sysctl_flag(const char *name) {
  int v = 0;
  size_t n = sizeof v;
  return sysctlbyname(name, &v, &n, NULL, 0) == 0 && v != 0;
}
#endif

uint64_t __pas_cpu_features(void) {
  uint64_t f = 0;
#if defined(__x86_64__) || defined(__i386__)
  unsigned int eax, ebx, ecx, edx;
  unsigned int xcr0lo = 0, xcr0hi = 0;
  int ymm = 0, zmm = 0;
  if (!__get_cpuid(1, &eax, &ebx, &ecx, &edx))
    return 0;
  if (ecx & (1u << 20))
    f |= CPU_SSE42;
  if (ecx & (1u << 23))
    f |= CPU_POPCNT;
  /* AVX needs the operating system to save the ymm registers (OSXSAVE, then
   * XCR0 bits 1 and 2), AVX-512 also the opmask and zmm state (bits 5-7) */
  if (ecx & (1u << 27)) {
    __asm__ volatile(".byte 0x0f, 0x01, 0xd0" /* xgetbv */
                     : "=a"(xcr0lo), "=d"(xcr0hi)
                     : "c"(0));
    ymm = (xcr0lo & 0x6u) == 0x6u;
    zmm = ymm && (xcr0lo & 0xe0u) == 0xe0u;
  }
  if (ymm && (ecx & (1u << 28)))
    f |= CPU_AVX;
  if (ymm && (ecx & (1u << 12)))
    f |= CPU_FMA;
  if (__get_cpuid_max(0, NULL) >= 7) {
    __cpuid_count(7, 0, eax, ebx, ecx, edx);
    if (ymm && (ebx & (1u << 5)))
      f |= CPU_AVX2;
    if (ebx & (1u << 8))
      f |= CPU_BMI2;
    if (zmm && (ebx & (1u << 16)))
      f |= CPU_AVX512F;
    if (zmm && (ebx & (1u << 30)))
      f |= CPU_AVX512BW;
    if (zmm && (ebx & (1u << 31)))
      f |= CPU_AVX512VL;
  }
#elif defined(__aarch64__)
  f |= CPU_NEON; /* part of AArch64 */
#if defined(__linux__)
  {
    unsigned long hw = getauxval(AT_HWCAP);
    if (hw & (1UL << 3))
      f |= CPU_AES;
    if (hw & (1UL << 7))
      f |= CPU_CRC32;
    if (hw & (1UL << 8))
      f |= CPU_LSE;
    if (hw & (1UL << 20))
      f |= CPU_DOTPROD;
    if (hw & (1UL << 22))
      f |= CPU_SVE;
    /* AT_HWCAP2: HWCAP2_SVE2 bit 1, HWCAP2_SME bit 23, HWCAP2_SME2 bit 37 */
    unsigned long hw2 = getauxval(AT_HWCAP2);
    if (hw2 & (1UL << 1))
      f |= CPU_SVE2;
    if (hw2 & (1UL << 23))
      f |= CPU_SME;
    if (hw2 & (1UL << 37))
      f |= CPU_SME2;
  }
#elif defined(__APPLE__)
  if (cpu_sysctl_flag("hw.optional.arm.FEAT_AES"))
    f |= CPU_AES;
  if (cpu_sysctl_flag("hw.optional.armv8_crc32"))
    f |= CPU_CRC32;
  if (cpu_sysctl_flag("hw.optional.arm.FEAT_LSE"))
    f |= CPU_LSE;
  if (cpu_sysctl_flag("hw.optional.arm.FEAT_DotProd"))
    f |= CPU_DOTPROD;
  if (cpu_sysctl_flag("hw.optional.arm.FEAT_SVE"))
    f |= CPU_SVE;
  if (cpu_sysctl_flag("hw.optional.arm.FEAT_SVE2"))
    f |= CPU_SVE2;
  if (cpu_sysctl_flag("hw.optional.arm.FEAT_SME"))
    f |= CPU_SME;
  if (cpu_sysctl_flag("hw.optional.arm.FEAT_SME2"))
    f |= CPU_SME2;
#endif
#endif
  return f;
}
