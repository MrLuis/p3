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
 * the bit of a feature is its position there). Nothing is cached here (the unit
 * keeps the answer; the SME routines below keep their own bits). x86 reads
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


/* The SME support routines of the AAPCS64 (its SME section), which LLVM
 * calls from [NewZA], [SharesZA] and [StreamingCompatible] routines:
 * __arm_tpidr2_save, __arm_tpidr2_restore, __arm_za_disable, __arm_sme_state
 * and __arm_get_current_vg. Linux has them in libgcc (GCC 14 on) or
 * compiler-rt; macOS's compiler-rt (libclang_rt.osx.a) and older libgcc do
 * not, and a program with an SME routine did not link. They are weak, so
 * that they do not clash with a toolchain's own.
 *
 * Assembly, because they keep registers the C calling convention does not
 * (__arm_tpidr2_save keeps X0-X13, __arm_sme_state X2-X15, ...): they use
 * only X14-X17 (and X0-X1 for results). The SME and SVE instructions are
 * written as words, for assemblers without SME. __arm_sme_state,
 * __arm_get_current_vg and __arm_za_disable may be called on processors
 * without SME, and must not touch its registers there: they test
 * pas_sme_features, which a constructor sets (the runtime's one variable).
 * __arm_tpidr2_save and __arm_tpidr2_restore run only where ZA is in use. */
#if defined(__aarch64__) && (defined(__APPLE__) || defined(__linux__))

/* bit 0: SME, bit 1: SVE */
__attribute__((used)) static unsigned char pas_sme_features;

__attribute__((constructor)) static void pas_sme_init(void) {
  uint64_t f = __pas_cpu_features();
  pas_sme_features = (unsigned char)(((f & CPU_SME) ? 1 : 0) |
                                     ((f & CPU_SVE) ? 2 : 0));
}

#if defined(__APPLE__)
#define PAS_FN(s)                                                            \
  ".globl _" s "\n.weak_definition _" s "\n.p2align 2\n_" s ":\n"
#define PAS_FN_END(s) ""
#define PAS_CALL(s) "bl _" s "\n"
#define PAS_JUMP(s) "b _" s "\n"
#define PAS_LOAD_FEATURES                                                    \
  "adrp x16, _pas_sme_features@PAGE\n"                                       \
  "ldrb w16, [x16, _pas_sme_features@PAGEOFF]\n"
#else
#define PAS_FN(s)                                                            \
  ".weak " s "\n.type " s ", %function\n.p2align 2\n" s ":\n"
#define PAS_FN_END(s) ".size " s ", .-" s "\n"
#define PAS_CALL(s) "bl " s "\n"
#define PAS_JUMP(s) "b " s "\n"
#define PAS_LOAD_FEATURES                                                    \
  "adrp x16, pas_sme_features\n"                                             \
  "ldrb w16, [x16, :lo12:pas_sme_features]\n"
#endif
#define PAS_BTI_C "hint #34\n"                      /* bti c */
#define PAS_MRS_TPIDR2(r) "mrs " r ", s3_3_c13_c0_5\n" /* TPIDR2_EL0 */
#define PAS_MSR_TPIDR2_ZERO "msr s3_3_c13_c0_5, xzr\n"
#define PAS_MRS_SVCR_X16 "mrs x16, s3_3_c4_c2_2\n"    /* SVCR */
#define PAS_STR_ZA ".inst 0xe1206200\n"   /* str za[w15, 0], [x16] */
#define PAS_LDR_ZA ".inst 0xe1006200\n"   /* ldr za[w15, 0], [x16] */
#define PAS_ADDSVL ".inst 0x04305830\n"   /* addsvl x16, x16, #1 */
#define PAS_SMSTOP_ZA ".inst 0xd503447f\n" /* smstop za */
#define PAS_CNTD_X0 ".inst 0x04e0e3e0\n"  /* cntd x0 */

__asm__(
    ".text\n"
    /* __arm_tpidr2_save: if TPIDR2_EL0 names a TPIDR2 block with a save
     * buffer, store num_za_save_slices rows of ZA there. A block with
     * nonzero reserved bytes (10-15) aborts. */
    PAS_FN("__arm_tpidr2_save")
    PAS_BTI_C
    PAS_MRS_TPIDR2("x16")
    "cbz x16, 1f\n"
    "ldrh w14, [x16, #10]\n"
    "cbnz w14, 2f\n"
    "ldr w14, [x16, #12]\n"
    "cbnz w14, 2f\n"
    "ldrh w14, [x16, #8]\n"
    "ldr x16, [x16]\n"
    "cbz x16, 1f\n"
    "cbz w14, 1f\n"
    "mov x15, xzr\n"
    "0:\n"
    PAS_STR_ZA
    PAS_ADDSVL
    "add x15, x15, #1\n"
    "cmp x14, x15\n"
    "b.ne 0b\n"
    "1:\n"
    "ret\n"
    "2:\n"
    PAS_JUMP("abort")
    PAS_FN_END("__arm_tpidr2_save")

    /* __arm_tpidr2_restore (X0: a TPIDR2 block): load the rows of ZA the
     * block's buffer holds. TPIDR2_EL0 must be 0 (the caller has cleared it),
     * the reserved bytes 0. */
    PAS_FN("__arm_tpidr2_restore")
    PAS_BTI_C
    PAS_MRS_TPIDR2("x14")
    "cbnz x14, 2f\n"
    "ldrh w14, [x0, #10]\n"
    "cbnz w14, 2f\n"
    "ldr w14, [x0, #12]\n"
    "cbnz w14, 2f\n"
    "ldr x16, [x0]\n"
    "cbz x16, 1f\n"
    "ldrh w14, [x0, #8]\n"
    "cbz w14, 1f\n"
    "mov x15, xzr\n"
    "0:\n"
    PAS_LDR_ZA
    PAS_ADDSVL
    "add x15, x15, #1\n"
    "cmp x14, x15\n"
    "b.ne 0b\n"
    "1:\n"
    "ret\n"
    "2:\n"
    PAS_JUMP("abort")
    PAS_FN_END("__arm_tpidr2_restore")

    /* __arm_za_disable: save ZA for its lazy owner, clear TPIDR2_EL0 and turn
     * ZA off. Nothing without SME. */
    PAS_FN("__arm_za_disable")
    PAS_BTI_C
    PAS_LOAD_FEATURES
    "tbz w16, #0, 0f\n"
    "stp x29, x30, [sp, #-16]!\n"
    "mov x29, sp\n"
    PAS_CALL("__arm_tpidr2_save")
    PAS_MSR_TPIDR2_ZERO
    PAS_SMSTOP_ZA
    "ldp x29, x30, [sp], #16\n"
    "0:\n"
    "ret\n"
    PAS_FN_END("__arm_za_disable")

    /* __arm_sme_state: X0 = bit 63 if the processor has SME, with SVCR's
     * PSTATE.SM (bit 0) and PSTATE.ZA (bit 1); X1 = TPIDR2_EL0. Both 0
     * without SME. */
    PAS_FN("__arm_sme_state")
    PAS_BTI_C
    "mov x0, xzr\n"
    "mov x1, xzr\n"
    PAS_LOAD_FEATURES
    "tbz w16, #0, 0f\n"
    "mov x0, #0x8000000000000000\n"
    PAS_MRS_SVCR_X16
    "bfxil x0, x16, #0, #2\n"
    PAS_MRS_TPIDR2("x1")
    "0:\n"
    "ret\n"
    PAS_FN_END("__arm_sme_state")

    /* __arm_get_current_vg: X0 = the vector granule (vector length / 8) of
     * the current mode: SVE's, or in streaming mode the streaming one; 0
     * when the current mode has no scalable vectors. */
    PAS_FN("__arm_get_current_vg")
    PAS_BTI_C
    PAS_LOAD_FEATURES
    "tbnz w16, #1, 1f\n"
    "tbz w16, #0, 2f\n"
    PAS_MRS_SVCR_X16
    "tbz x16, #0, 2f\n"
    "1:\n"
    PAS_CNTD_X0
    "ret\n"
    "2:\n"
    "mov x0, xzr\n"
    "ret\n"
    PAS_FN_END("__arm_get_current_vg"));
#endif
