/* SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception */
/*
 * The operating system side of p3's unit library (rtl/): what differs
 * between Linux, macOS and 64-bit Windows, behind one set of functions.
 * Paths are NUL-terminated; functions returning int32_t return 1 on success
 * and 0 on failure.
 */
#ifndef _WIN32
#define _POSIX_C_SOURCE 200809L
#define _DARWIN_C_SOURCE 1
#define _DEFAULT_SOURCE 1 /* getentropy */
#endif

#include "pascalrt.h"

#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#include <direct.h>
#include <io.h>
#include <sys/stat.h>
#include <windows.h>
#else
#include <sys/random.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#if defined(__x86_64__) || defined(__i386__)
#include <cpuid.h>
#elif defined(__aarch64__) && defined(__linux__)
#include <sys/auxv.h>
#elif defined(__aarch64__) && defined(__APPLE__)
#include <sys/sysctl.h>
#endif

#ifdef _WIN32
typedef struct _stat64 StatBuf;
#define STAT(p, b) _stat64((p), (b))
#define IS_DIR(m) (((m)&_S_IFMT) == _S_IFDIR)
#else
typedef struct stat StatBuf;
#define STAT(p, b) stat((p), (b))
#define IS_DIR(m) S_ISDIR(m)
#endif

#if defined(_WIN32) && defined(__x86_64__)
/* The _setjmp/_longjmp pair of compiled code and of the runtime on 64-bit
 * Windows, named __pas_setjmp/__pas_longjmp (MinGW's C library has a
 * _setjmp of its own): every callee-saved register of the Microsoft x64 convention, in
 * a buffer without alignment requirements. Control moves directly, without
 * structured exception unwinding. */
__asm__(".text\n"
        ".globl __pas_setjmp\n"
        ".def __pas_setjmp; .scl 2; .type 32; .endef\n"
        "__pas_setjmp:\n"
        "  movq %rbx, 0(%rcx)\n"
        "  movq %rbp, 8(%rcx)\n"
        "  movq %rdi, 16(%rcx)\n"
        "  movq %rsi, 24(%rcx)\n"
        "  movq %r12, 32(%rcx)\n"
        "  movq %r13, 40(%rcx)\n"
        "  movq %r14, 48(%rcx)\n"
        "  movq %r15, 56(%rcx)\n"
        "  leaq 8(%rsp), %rdx\n"
        "  movq %rdx, 64(%rcx)\n"
        "  movq (%rsp), %rdx\n"
        "  movq %rdx, 72(%rcx)\n"
        "  movups %xmm6, 80(%rcx)\n"
        "  movups %xmm7, 96(%rcx)\n"
        "  movups %xmm8, 112(%rcx)\n"
        "  movups %xmm9, 128(%rcx)\n"
        "  movups %xmm10, 144(%rcx)\n"
        "  movups %xmm11, 160(%rcx)\n"
        "  movups %xmm12, 176(%rcx)\n"
        "  movups %xmm13, 192(%rcx)\n"
        "  movups %xmm14, 208(%rcx)\n"
        "  movups %xmm15, 224(%rcx)\n"
        "  stmxcsr 240(%rcx)\n"
        "  fnstcw 244(%rcx)\n"
        "  xorl %eax, %eax\n"
        "  ret\n"
        ".globl __pas_longjmp\n"
        ".def __pas_longjmp; .scl 2; .type 32; .endef\n"
        "__pas_longjmp:\n"
        "  movl %edx, %eax\n"
        "  testl %eax, %eax\n"
        "  jnz 1f\n"
        "  movl $1, %eax\n"
        "1:\n"
        "  movq 0(%rcx), %rbx\n"
        "  movq 8(%rcx), %rbp\n"
        "  movq 16(%rcx), %rdi\n"
        "  movq 24(%rcx), %rsi\n"
        "  movq 32(%rcx), %r12\n"
        "  movq 40(%rcx), %r13\n"
        "  movq 48(%rcx), %r14\n"
        "  movq 56(%rcx), %r15\n"
        "  movups 80(%rcx), %xmm6\n"
        "  movups 96(%rcx), %xmm7\n"
        "  movups 112(%rcx), %xmm8\n"
        "  movups 128(%rcx), %xmm9\n"
        "  movups 144(%rcx), %xmm10\n"
        "  movups 160(%rcx), %xmm11\n"
        "  movups 176(%rcx), %xmm12\n"
        "  movups 192(%rcx), %xmm13\n"
        "  movups 208(%rcx), %xmm14\n"
        "  movups 224(%rcx), %xmm15\n"
        "  ldmxcsr 240(%rcx)\n"
        "  fldcw 244(%rcx)\n"
        "  movq 64(%rcx), %rsp\n"
        "  jmpq *72(%rcx)\n");
#endif

#if defined(_WIN32) || defined(__APPLE__)
/* round() compiles to llvm.roundeven, a call to this C23 function on CPUs
 * without the instruction; these C libraries do not have it. */
double roundeven(double x);
double roundeven(double x) { return rint(x); }
#endif

_Thread_local char __pas_strerror_buf[256]; /* (external: see gen-runtime-ir.py) */

const char *__pas_sys_strerror(void) {
  int err = errno;
#ifdef _WIN32
  if (strerror_s(__pas_strerror_buf, sizeof __pas_strerror_buf, err) != 0)
    snprintf(__pas_strerror_buf, sizeof __pas_strerror_buf,
             "unknown error %d", err);
  return __pas_strerror_buf;
#elif defined(__GLIBC__) && defined(_GNU_SOURCE)
  return strerror_r(err, __pas_strerror_buf, sizeof __pas_strerror_buf);
#else
  if (strerror_r(err, __pas_strerror_buf, sizeof __pas_strerror_buf) != 0)
    snprintf(__pas_strerror_buf, sizeof __pas_strerror_buf,
             "unknown error %d", err);
  return __pas_strerror_buf;
#endif
}

int32_t __pas_sys_file_exists(const char *path) {
  StatBuf st;
  return STAT(path, &st) == 0 && !IS_DIR(st.st_mode);
}

int32_t __pas_sys_dir_exists(const char *path) {
  StatBuf st;
  if (STAT(path, &st) == 0)
    return IS_DIR(st.st_mode);
#ifdef _WIN32
  /* The C library's stat does not find "dir/" or "dir\", which other
   * systems do; a root such as "C:\" works only with its separator, so it
   * is tried as given first. */
  size_t n = strlen(path);
  if (n > 1 && n < MAX_PATH && (path[n - 1] == '/' || path[n - 1] == '\\')) {
    char trimmed[MAX_PATH];
    while (n > 1 && (path[n - 1] == '/' || path[n - 1] == '\\'))
      n--;
    memcpy(trimmed, path, n);
    trimmed[n] = '\0';
    return STAT(trimmed, &st) == 0 && IS_DIR(st.st_mode);
  }
#endif
  return 0;
}

int32_t __pas_sys_mkdir(const char *path) {
#ifdef _WIN32
  return _mkdir(path) == 0;
#else
  return mkdir(path, 0777) == 0;
#endif
}

int32_t __pas_sys_rmdir(const char *path) {
#ifdef _WIN32
  return _rmdir(path) == 0;
#else
  return rmdir(path) == 0;
#endif
}

int32_t __pas_sys_chdir(const char *path) {
#ifdef _WIN32
  return _chdir(path) == 0;
#else
  return chdir(path) == 0;
#endif
}

int32_t __pas_sys_unlink(const char *path) {
#ifdef _WIN32
  return _unlink(path) == 0;
#else
  return unlink(path) == 0;
#endif
}

int32_t __pas_sys_getcwd(char *buf, int32_t size) {
#ifdef _WIN32
  return _getcwd(buf, size) != NULL;
#else
  return getcwd(buf, (size_t)size) != NULL;
#endif
}

void __pas_sys_format_double(char *buf, int32_t size, double value,
                             int32_t precision) {
  snprintf(buf, (size_t)size, "%.*e", precision - 1, value);
}

int32_t __pas_sys_parse_double(const char *s, double *value) {
  char *end;
  *value = strtod(s, &end);
  return end != s && *end == '\0';
}

void __pas_sys_localtime(int32_t *fields) {
  int32_t ms;
  struct tm tm;
#ifdef _WIN32
  SYSTEMTIME now;
  GetLocalTime(&now);
  fields[0] = now.wYear;
  fields[1] = now.wMonth;
  fields[2] = now.wDay;
  fields[3] = now.wHour;
  fields[4] = now.wMinute;
  fields[5] = now.wSecond;
  fields[6] = now.wMilliseconds;
  (void)ms;
  (void)tm;
#else
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  localtime_r(&ts.tv_sec, &tm);
  ms = (int32_t)(ts.tv_nsec / 1000000);
  fields[0] = tm.tm_year + 1900;
  fields[1] = tm.tm_mon + 1;
  fields[2] = tm.tm_mday;
  fields[3] = tm.tm_hour;
  fields[4] = tm.tm_min;
  fields[5] = tm.tm_sec;
  fields[6] = ms;
#endif
}

int64_t __pas_sys_tick_ms(void) {
#ifdef _WIN32
  /* Not GetTickCount64, which moves in steps of about 15.6 ms: the same
   * clock as the runtime's deadlines (clock_gettime, from QPC). The
   * frequency is asked each time: it is cheap, and the runtime has no
   * static variables (its IR is inlined into programs, gen-runtime-ir.py). */
  LARGE_INTEGER freq, c;
  QueryPerformanceFrequency(&freq);
  QueryPerformanceCounter(&c);
  return (int64_t)(c.QuadPart / freq.QuadPart * 1000 +
                   c.QuadPart % freq.QuadPart * 1000 / freq.QuadPart);
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}

/* Milliseconds since 1970-01-01 00:00:00 UTC (UUID version 7). */
int64_t __pas_sys_unix_ms(void) {
#ifdef _WIN32
  FILETIME ft;
  unsigned long long t;
  GetSystemTimeAsFileTime(&ft); /* 100 ns since 1601 */
  t = ((unsigned long long)ft.dwHighDateTime << 32) | ft.dwLowDateTime;
  return (int64_t)((t - 116444736000000000ULL) / 10000ULL);
#else
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}

/* n bytes of the operating system's random generator (for GUIDs and
 * UUIDs: SysUtils.CreateGUID, the uuid unit): 1 on success, 0 on failure.
 * No state is kept here (the runtime has no static variables). */
#ifdef _WIN32
/* RtlGenRandom, in advapi32 (which the Windows link has): no new library */
extern BOOLEAN NTAPI SystemFunction036(PVOID buffer, ULONG length);
#endif

int32_t __pas_sys_random_bytes(void *buf, int32_t n) {
  unsigned char *p = (unsigned char *)buf;
  while (n > 0) {
#ifdef _WIN32
    ULONG k = (ULONG)n;
    if (!SystemFunction036(p, k))
      return 0;
#else
    int32_t k = n > 256 ? 256 : n; /* getentropy takes at most 256 */
    if (getentropy(p, (size_t)k) != 0)
      return 0;
#endif
    p += k;
    n -= (int32_t)k;
  }
  return 1;
}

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

#if defined(__aarch64__) && defined(__APPLE__)
static int cpu_sysctl_flag(const char *name) {
  int v = 0;
  size_t n = sizeof v;
  return sysctlbyname(name, &v, &n, NULL, 0) == 0 && v != 0;
}
#endif

/* noinline: it holds inline assembly (xgetbv), which the self-hosted
 * compiler's LLVM cannot emit (no assembly parser). The runtime's IR is
 * inlined into optimized programs; this function must stay in the library. */
__attribute__((noinline)) uint64_t __pas_cpu_features(void) {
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
#endif
#endif
  return f;
}

/* SysUtils.Sleep: in a task it waits (cancellable) without holding its
 * thread; elsewhere the thread runs its tasks meanwhile (async.c). */
void __pas_sys_sleep(int32_t ms) {
  __pas_task_sleep(ms);
}
