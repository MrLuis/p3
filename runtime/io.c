/* SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception */
/*===- io.c - Files, text I/O and heap for Pascal programs -------------------===
 *
 * ISO 7185 file model: each file has a mode (undefined / inspection /
 * generation) and a buffer variable f^ holding the current component.
 * Inspection is lazy: the next component is fetched only when the program
 * looks at f^, eof or eoln, so prompts and interactive input interleave
 * correctly.
 *
 * Text files: a line end is presented as f^ = ' ' with eoln(f) = true. A
 * final line without a terminating newline gets an implicit one.
 *
 * Turbo/Free Pascal files: a typed file named with assign, and every
 * untyped file (`file`), are random access instead: no buffer variable,
 * read and write (and blockread, blockwrite, seek) at the current position
 * whether opened with reset or rewrite, eof when the position reaches the
 * size. Text files keep the model above, named or not.
 *
 *===------------------------------------------------------------------------===*/

#if defined(_WIN32) && (!defined(_WIN32_WINNT) || _WIN32_WINNT < 0x0600)
/* Vista APIs (InitOnceExecuteOnce): older MinGW-w64 headers default to XP. */
#undef _WIN32_WINNT
#define _WIN32_WINNT 0x0600
#endif

#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1 /* dl_iterate_phdr: naming the sites of the leak list */
#endif

#include "pascalrt.h"

#include <inttypes.h>
#include <math.h>
#include <setjmp.h>
#ifdef _WIN32
/* Windows has no _longjmp, and its _setjmp takes a second argument and a
 * 16-byte aligned buffer: the runtime has its own pair (sys.c), which
 * compiled code calls too, as __pas_setjmp and __pas_longjmp. */
int __pas_setjmp(jmp_buf env) __attribute__((returns_twice));
void __pas_longjmp(jmp_buf env, int value) __attribute__((noreturn));
#define rt_setjmp __pas_setjmp
#define rt_longjmp __pas_longjmp
#else
#define rt_setjmp _setjmp
#define rt_longjmp _longjmp
#endif
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(__GLIBC__) || defined(__APPLE__)
#define PAS_HAVE_BACKTRACE 1
#include <execinfo.h> /* backtrace: the allocation sites of {$heapstats debug} */
#endif
#if defined(__APPLE__)
#include <dlfcn.h>
#endif
#if defined(__linux__) && defined(__GLIBC__)
#include <elf.h>
#include <link.h>
#endif
#if defined(__APPLE__)
#include <malloc/malloc.h>
#elif defined(_WIN32)
#include <malloc.h>
#else
#include <malloc.h>
#endif
#ifndef _WIN32
#include <pthread.h>
#include <unistd.h>
#else
#include <io.h>
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif

/* Files are shared between threads: each operation on one (and on the list
 * of open files) holds this recursive lock, released however it returns. */
#ifndef _WIN32
pthread_mutex_t __pas_io_mutex; /* (external: see gen-runtime-ir.py) */
pthread_once_t __pas_io_once = PTHREAD_ONCE_INIT;
static void io_init(void) {
  pthread_mutexattr_t a;
  pthread_mutexattr_init(&a);
  pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
  pthread_mutex_init(&__pas_io_mutex, &a);
  pthread_mutexattr_destroy(&a);
}
static int io_lock(void) {
  pthread_once(&__pas_io_once, io_init);
  pthread_mutex_lock(&__pas_io_mutex);
  return 0;
}
static void io_unlock(int *unused) {
  (void)unused;
  pthread_mutex_unlock(&__pas_io_mutex);
}
#else
CRITICAL_SECTION __pas_io_mutex; /* (external: see gen-runtime-ir.py) */
INIT_ONCE __pas_io_once = INIT_ONCE_STATIC_INIT;
static BOOL CALLBACK io_init(PINIT_ONCE once, PVOID param, PVOID *ctx) {
  (void)once;
  (void)param;
  (void)ctx;
  InitializeCriticalSection(&__pas_io_mutex);
  return TRUE;
}
static int io_lock(void) {
  InitOnceExecuteOnce(&__pas_io_once, io_init, NULL, NULL);
  EnterCriticalSection(&__pas_io_mutex);
  return 0;
}
static void io_unlock(int *unused) {
  (void)unused;
  LeaveCriticalSection(&__pas_io_mutex);
}
#endif
#define IO_GUARD() int io_guard_ __attribute__((cleanup(io_unlock), unused)) = io_lock()

enum { MODE_UNDEFINED, MODE_INSPECT, MODE_GENERATE };

struct PasFile {
  FILE *fp;
  const char *name;      /* external name; NULL for internal files */
  int mode;
  int is_text;
  int is_std;            /* input / output: never closed */
  int64_t elem_size;
  unsigned char *buf;    /* buffer variable f^ */
  int buf_full;          /* inspection: buf holds the next component */
  int at_eof;
  int eoln;              /* text: buf is a line end */
  int line_has_chars;    /* text: chars read since the last line end */
  int turbo;             /* random access (see above) */
  int untyped;           /* `file`: elem_size is the record size */
  int name_owned;        /* name: a copy (assign) to free */
  int std_stream;        /* assign(f, ''): stdin / stdout, never closed */
  int last_io;           /* turbo: 1 read, 2 write (stdio needs a seek
                            between the two) */
  struct PasFile *next;  /* all files, for flushing at exit */
};

/* The runtime's variables are not static: its code is also linked into
 * optimized programs as LLVM IR (libpascalrt.ll) and inlined there, and
 * must then use the same variables as the library's copy. */
struct PasFile __pas_std_input, __pas_std_output;
PasFile *__pas_input = &__pas_std_input;
PasFile *__pas_output = &__pas_std_output;
struct PasFile *__pas_all_files;
/* Set by main() in --mode=tp: field widths never truncate, and booleans
 * print as TRUE/FALSE (Turbo/FPC conventions). */
int32_t __pas_tp_mode;
int __pas_prog_argc;
char **__pas_prog_argv;

static void run_exit_fns(void);

/* The end after an error, which was written: the units' finalization parts
 * and the class destructors still run (as in Free Pascal). */
static void exit_error(void) __attribute__((noreturn));
static void exit_error(void) {
  run_exit_fns();
  exit(2);
}

void __pas_runtime_error(const char *msg) {
  fflush(stdout);
  fprintf(stderr, "Runtime error: %s\n", msg);
  exit_error();
}

void __pas_runtime_error_at(const char *msg, const PasLoc *loc) {
  fflush(stdout);
  if (loc && loc->file)
    fprintf(stderr, "Runtime error: %s at %s:%d:%d\n", msg, loc->file,
            loc->line, loc->column);
  else
    fprintf(stderr, "Runtime error: %s\n", msg);
  exit_error();
}

static void file_error(const PasFile *f, const char *what) {
  char msg[512];
  snprintf(msg, sizeof msg, "%s (file '%s')", what,
           f->name             ? f->name
           : f == &__pas_std_input   ? "input"
           : f == &__pas_std_output  ? "output"
                               : "<internal>");
  __pas_runtime_error(msg);
}

unsigned char __pas_std_buf_in, __pas_std_buf_out;

/* The large buffer of a redirected standard output (item 19): static storage,
 * since it must live as long as the stream. The alignment is stated because
 * Apple's linker otherwise gives a zeroed array of this size more than a
 * page's, and warns on every link that it reduced it. */
_Alignas(16) char __pas_out_buf[1 << 16];

void __pas_init(int32_t argc, char **argv) {
  __pas_prog_argc = argc;
  __pas_prog_argv = argv;
  /* A program writing to a pipe or a file gets a large buffer instead of
   * stdio's line-buffered terminal one (item 19). */
  {
    int tty;
#ifdef _WIN32
    tty = _isatty(_fileno(stdout));
#else
    tty = isatty(fileno(stdout));
#endif
    if (!tty)
      setvbuf(stdout, __pas_out_buf, _IOFBF, sizeof __pas_out_buf);
  }
  __pas_std_input = (struct PasFile){.fp = stdin, .mode = MODE_INSPECT, .is_text = 1,
                               .is_std = 1, .elem_size = 1, .buf = &__pas_std_buf_in};
  __pas_std_output = (struct PasFile){.fp = stdout, .mode = MODE_GENERATE,
                                .is_text = 1, .is_std = 1, .elem_size = 1,
                                .buf = &__pas_std_buf_out};
}

/* The units' finalization parts and the class destructors to run at exit
 * (__pas_at_exit), last registered first. */
struct PasExitFn {
  void (*fn)(void *);
  struct PasExitFn *next;
};
struct PasExitFn *__pas_exit_fns;

void __pas_at_exit(void (*fn)(void *)) {
  IO_GUARD();
  struct PasExitFn *e = malloc(sizeof *e);
  if (!e)
    __pas_runtime_error("out of memory");
  e->fn = fn;
  e->next = __pas_exit_fns;
  __pas_exit_fns = e;
}

extern _Thread_local PasExcFrame *__pas_exc_top;

/* Each runs once: one that halts or fails goes on with the others. None
 * raises into a handler of the code that ended the program. */
static void run_exit_fns(void) {
  __pas_exc_top = NULL;
  while (__pas_exit_fns) {
    struct PasExitFn *e = __pas_exit_fns;
    __pas_exit_fns = e->next;
    e->fn(NULL); /* a Pascal routine: its static link */
    free(e);
  }
}

extern int32_t __pas_heap_report_on; /* ({$heapstats report}, below) */
extern int32_t __pas_heap_debug;
extern int32_t __pas_hd_sites;
extern int64_t __pas_heap_exp_n, __pas_heap_exp_bytes;
extern void *__pas_freed_vmt[];
void __pas_hd_list_leaks(void);

void __pas_fini(void) {
  IO_GUARD();
  run_exit_fns();
  for (struct PasFile *f = __pas_all_files; f; f = f->next)
    if (f->fp && f->mode == MODE_GENERATE)
      fflush(f->fp);
  if (fflush(stdout) != 0 || ferror(stdout)) {
    fputs("Runtime error: error writing to output\n", stderr);
    exit(1);
  }  if (__pas_heap_report_on) {
    int64_t st[2];
    __pas_heap_unfreed(st);
    if (st[0] > 0)
      fprintf(stderr, "p3: memory leak: %" PRId64 " block%s, %" PRId64
                      " bytes not freed\n",
              st[0], st[0] == 1 ? "" : "s", st[1]);
    if (st[0] > 0 && __pas_heap_debug)
      __pas_hd_list_leaks();
  }
}

/*===- Template strings -----------------------------------------------------===
 * The values of a template string are written to a text file that keeps
 * its characters in memory; __pas_tmpl_add takes them out. */

/* (one per thread) */
_Thread_local struct PasFile __pas_tmpl_file;
_Thread_local unsigned char __pas_tmpl_chr;
_Thread_local char *__pas_tmpl_buf;
_Thread_local size_t __pas_tmpl_size;

PasFile *__pas_tmpl_sink(void) {
  IO_GUARD();
  struct PasFile *f = &__pas_tmpl_file;
  if (!f->fp) {
#ifdef _WIN32
    f->fp = tmpfile(); /* no open_memstream there */
#else
    f->fp = open_memstream(&__pas_tmpl_buf, &__pas_tmpl_size);
#endif
    if (!f->fp)
      __pas_runtime_error("out of memory in a template string");
    f->mode = MODE_GENERATE;
    f->is_text = 1;
    f->is_std = 1;
    f->elem_size = 1;
    f->buf = &__pas_tmpl_chr;
  }
  return f;
}

char *__pas_tmpl_add(const char *s, const char *t) {
  IO_GUARD();
  struct PasFile *f = __pas_tmpl_sink();
  long n = fflush(f->fp) == 0 ? ftell(f->fp) : -1;
  if (n < 0)
    __pas_runtime_error("out of memory in a template string");
#ifdef _WIN32
  if ((size_t)n > __pas_tmpl_size) {
    char *b = realloc(__pas_tmpl_buf, (size_t)n);
    if (!b)
      __pas_runtime_error("out of memory in a template string");
    __pas_tmpl_buf = b;
    __pas_tmpl_size = (size_t)n;
  }
  rewind(f->fp);
  if (n > 0 && fread(__pas_tmpl_buf, 1, (size_t)n, f->fp) != (size_t)n)
    __pas_runtime_error("out of memory in a template string");
#endif
  char *r = __pas_astr_join(s, __pas_tmpl_buf, n, t);
  rewind(f->fp);
  return r;
}


/*===- File variables -------------------------------------------------------===*/

PasFile *__pas_file_new(int64_t elem_size, int32_t is_text, const char *name) {
  IO_GUARD();
  struct PasFile *f = calloc(1, sizeof *f);
  if (!f)
    __pas_runtime_error("out of memory creating a file variable");
  f->untyped = is_text == 2; /* `file`: 128-byte records until reset/rewrite */
  f->turbo = f->untyped;
  if (f->untyped)
    elem_size = 128;
  f->elem_size = elem_size > 0 ? elem_size : 1;
  f->is_text = is_text == 1;
  f->name = name;
  f->buf = calloc(1, (size_t)f->elem_size);
  f->next = __pas_all_files;
  __pas_all_files = f;
  return f;
}

void __pas_file_free(PasFile *f) {
  IO_GUARD();
  if (!f || f->is_std)
    return;
  for (struct PasFile **p = &__pas_all_files; *p; p = &(*p)->next)
    if (*p == f) {
      *p = f->next;
      break;
    }
  if (f->fp && !f->std_stream)
    fclose(f->fp);
  if (f->name_owned)
    free((char *)f->name);
  free(f->buf);
  free(f);
}

const char *__pas_program_param(int32_t index, const char *name) {
  return index < __pas_prog_argc ? __pas_prog_argv[index] : name;
}

void __pas_reset(PasFile *f) {
  IO_GUARD();
  if (f->is_std) {
    if (f != &__pas_std_input)
      file_error(f, "'reset' of the standard output file");
    return;
  }
  if (f->name) {
    if (f->fp && !f->std_stream)
      fclose(f->fp);
    f->std_stream = !f->name[0]; /* assign(f, ''): standard input */
    if (f->std_stream)
      f->fp = stdin;
    else if (f->turbo) { /* reading and writing (FPC's FileMode 2) */
      f->fp = fopen(f->name, "r+b");
      if (!f->fp)
        f->fp = fopen(f->name, "rb");
    } else
      f->fp = fopen(f->name, "rb");
    if (!f->fp)
      file_error(f, "cannot open file for reading");
  } else {
    if (!f->fp)
      file_error(f, "'reset' of a file that was never written");
    fflush(f->fp);
    rewind(f->fp);
  }
  f->mode = MODE_INSPECT;
  f->buf_full = f->at_eof = f->eoln = f->line_has_chars = 0;
  f->last_io = 0;
}

void __pas_rewrite(PasFile *f) {
  IO_GUARD();
  if (f->is_std) {
    if (f != &__pas_std_output)
      file_error(f, "'rewrite' of the standard input file");
    return;
  }
  if (f->fp && !f->std_stream)
    fclose(f->fp);
  f->std_stream = f->name && !f->name[0]; /* assign(f, ''): standard output */
  f->fp = f->std_stream ? stdout
          : f->name    ? fopen(f->name, f->turbo ? "w+b" : "wb")
                       : tmpfile();
  if (!f->fp)
    file_error(f, "cannot open file for writing");
  f->last_io = 0;
  f->mode = MODE_GENERATE;
  f->at_eof = 1; /* ISO: eof is true while generating */
  f->buf_full = f->eoln = f->line_has_chars = 0;
}

/*===- Turbo/Free Pascal file routines --------------------------------------===*/

void __pas_assign(PasFile *f, const char *name) {
  IO_GUARD();
  if (f->is_std)
    file_error(f, "'assign' of a standard file");
  if (f->fp && !f->std_stream)
    fclose(f->fp);
  f->fp = NULL;
  f->mode = MODE_UNDEFINED;
  if (f->name_owned)
    free((char *)f->name);
  int32_t n = name ? __pas_astr_length(name) : 0;
  char *copy = malloc((size_t)n + 1);
  if (!copy)
    __pas_runtime_error("out of memory assigning a file name");
  if (n)
    memcpy(copy, name, (size_t)n);
  copy[n] = '\0';
  f->name = copy;
  f->name_owned = 1;
  f->std_stream = 0;
  if (!f->is_text)
    f->turbo = 1;
}

void __pas_close(PasFile *f) {
  IO_GUARD();
  if (f->is_std) { /* close(output) flushes it */
    fflush(f->fp ? f->fp : stdout);
    return;
  }
  if (f->mode == MODE_UNDEFINED || !f->fp)
    file_error(f, "'close' of a file that is not open");
  if (f->std_stream)
    fflush(f->fp);
  else
    fclose(f->fp);
  f->fp = NULL;
  f->mode = MODE_UNDEFINED;
}

void __pas_flush(PasFile *f) {
  IO_GUARD();
  if (f->mode != MODE_GENERATE)
    file_error(f, f->mode == MODE_UNDEFINED
                      ? "'flush' of a file that is not open"
                      : "'flush' of a file that is not open for writing");
  if (fflush(f->fp ? f->fp : stdout) != 0)
    file_error(f, "error writing file");
}

void __pas_reset_size(PasFile *f, int64_t recsize) {
  IO_GUARD();
  if (recsize <= 0)
    file_error(f, "the record size of 'reset' must be positive");
  f->elem_size = recsize;
  __pas_reset(f);
}

void __pas_rewrite_size(PasFile *f, int64_t recsize) {
  IO_GUARD();
  if (recsize <= 0)
    file_error(f, "the record size of 'rewrite' must be positive");
  f->elem_size = recsize;
  __pas_rewrite(f);
}

static void need_open(PasFile *f, const char *what) {
  if (f->mode == MODE_UNDEFINED || !f->fp) {
    char msg[96];
    snprintf(msg, sizeof msg, "'%s' of a file that is not open", what);
    file_error(f, msg);
  }
}

/* stdio needs a positioning call between reading and writing. */
static void turbo_switch(PasFile *f, int io) {
  if (f->last_io && f->last_io != io && !f->std_stream)
    fseek(f->fp, 0, SEEK_CUR);
  f->last_io = io;
}

/* A file's positions are of 64 bits: a long has 32 on Windows, where fseek
 * and ftell are wrong past 2 GB. */
static int file_seek(FILE *f, int64_t to, int whence) {
#ifdef _WIN32
  return _fseeki64(f, to, whence);
#else
  return fseeko(f, (off_t)to, whence);
#endif
}

static int64_t file_tell(FILE *f) {
#ifdef _WIN32
  return _ftelli64(f);
#else
  return (int64_t)ftello(f);
#endif
}

static int64_t turbo_size(PasFile *f) { /* in bytes */
  if (f->std_stream)
    return 0;
  int64_t cur = file_tell(f->fp);
  file_seek(f->fp, 0, SEEK_END);
  int64_t end = file_tell(f->fp);
  file_seek(f->fp, cur, SEEK_SET);
  f->last_io = 0;
  return end;
}

int64_t __pas_blockread(PasFile *f, void *buf, int64_t count, int32_t checked) {
  IO_GUARD();
  need_open(f, "blockread");
  turbo_switch(f, 1);
  int64_t n = count > 0 ? (int64_t)fread(buf, (size_t)f->elem_size,
                                         (size_t)count, f->fp)
                        : 0;
  if (checked && n < count)
    file_error(f, "'blockread' read fewer records than asked (give it a "
                  "variable for the count read)");
  return n;
}

int64_t __pas_blockwrite(PasFile *f, const void *buf, int64_t count,
                         int32_t checked) {
  IO_GUARD();
  need_open(f, "blockwrite");
  turbo_switch(f, 2);
  int64_t n = count > 0 ? (int64_t)fwrite(buf, (size_t)f->elem_size,
                                          (size_t)count, f->fp)
                        : 0;
  if (checked && n < count)
    file_error(f, "error writing file");
  return n;
}

void __pas_seek(PasFile *f, int64_t n) {
  IO_GUARD();
  need_open(f, "seek");
  if (!f->turbo)
    file_error(f, "'seek' of a file not named with 'assign'");
  if (n < 0 || (f->elem_size > 0 && n > INT64_MAX / f->elem_size) ||
      file_seek(f->fp, n * f->elem_size, SEEK_SET) != 0)
    file_error(f, "'seek' to a position outside the file");
  f->last_io = 0;
}

int64_t __pas_filepos(PasFile *f) {
  IO_GUARD();
  need_open(f, "filepos");
  if (!f->turbo)
    file_error(f, "'filepos' of a file not named with 'assign'");
  if (f->std_stream)
    return 0;
  return file_tell(f->fp) / f->elem_size;
}

int64_t __pas_filesize(PasFile *f) {
  IO_GUARD();
  need_open(f, "filesize");
  if (!f->turbo)
    file_error(f, "'filesize' of a file not named with 'assign'");
  return turbo_size(f) / f->elem_size;
}

int32_t __pas_file_handle(PasFile *f) {
  IO_GUARD();
  if (f->is_std)
    return f->fp ? fileno(f->fp) : f == &__pas_std_input ? 0 : 1;
  if (f->mode == MODE_UNDEFINED || !f->fp)
    return -1;
  return fileno(f->fp);
}

static void need_inspect(PasFile *f) {
  if (f->mode != MODE_INSPECT)
    file_error(f, "file is not open for reading (use 'reset')");
}

static void need_generate(PasFile *f) {
  if (f->mode != MODE_GENERATE)
    file_error(f, "file is not open for writing (use 'rewrite')");
}

/* Fills the buffer variable with the next component, if not done yet. */
static void fill(PasFile *f) {
  if (f->buf_full || f->at_eof)
    return;
  if (!f->is_text) {
    if (fread(f->buf, (size_t)f->elem_size, 1, f->fp) != 1)
      f->at_eof = 1;
    f->buf_full = 1;
    return;
  }
  int c = getc(f->fp);
  if (c == '\r') {
    int d = getc(f->fp);
    if (d == '\n')
      c = '\n';
    else if (d != EOF)
      ungetc(d, f->fp);
  }
  if (c == EOF) {
    if (f->line_has_chars) {
      /* Supply the missing final line end. */
      f->line_has_chars = 0;
      f->eoln = 1;
      f->buf[0] = ' ';
      f->buf_full = 1;
      return;
    }
    f->at_eof = 1;
    f->eoln = 0;
    f->buf[0] = ' ';
    f->buf_full = 1;
    return;
  }
  f->eoln = c == '\n';
  f->line_has_chars = !f->eoln;
  f->buf[0] = f->eoln ? ' ' : (unsigned char)c;
  f->buf_full = 1;
}

void *__pas_buffer(PasFile *f) {
  IO_GUARD();
  if (f->turbo)
    file_error(f, "the buffer variable of a file named with 'assign'");
  if (f->mode == MODE_INSPECT)
    fill(f);
  return f->buf;
}

int32_t __pas_eof(PasFile *f) {
  IO_GUARD();
  if (f->turbo) { /* the position at the size */
    need_open(f, "eof");
    if (f->std_stream)
      return feof(f->fp) != 0;
    return file_tell(f->fp) >= turbo_size(f);
  }
  if (f->mode == MODE_GENERATE)
    return 1;
  need_inspect(f);
  fill(f);
  return f->at_eof;
}

int32_t __pas_eoln(PasFile *f) {
  IO_GUARD();
  need_inspect(f);
  if (!f->is_text)
    file_error(f, "'eoln' of a non-text file");
  fill(f);
  if (f->at_eof)
    file_error(f, "'eoln' at end of file");
  return f->eoln;
}

void __pas_get(PasFile *f) {
  IO_GUARD();
  if (f->turbo)
    file_error(f, "'get' of a file named with 'assign' (use 'read')");
  need_inspect(f);
  fill(f);
  if (f->at_eof)
    file_error(f, "'get' past the end of the file");
  f->buf_full = 0;
}

void __pas_put(PasFile *f) {
  IO_GUARD();
  if (f->turbo)
    file_error(f, "'put' of a file named with 'assign' (use 'write')");
  need_generate(f);
  if (fwrite(f->buf, (size_t)f->elem_size, 1, f->fp) != 1)
    file_error(f, "error writing file");
}

void __pas_page(PasFile *f) {
  IO_GUARD();
  need_generate(f);
  putc('\f', f->fp);
}

void __pas_read_elem(PasFile *f, void *dst) {
  IO_GUARD();
  if (f->turbo) {
    need_open(f, "read");
    turbo_switch(f, 1);
    if (fread(dst, (size_t)f->elem_size, 1, f->fp) != 1)
      file_error(f, "'read' past the end of the file");
    return;
  }
  need_inspect(f);
  fill(f);
  if (f->at_eof)
    file_error(f, "'read' past the end of the file");
  memcpy(dst, f->buf, (size_t)f->elem_size);
  f->buf_full = 0;
}

void __pas_write_elem(PasFile *f, const void *src) {
  IO_GUARD();
  if (f->turbo) {
    need_open(f, "write");
    turbo_switch(f, 2);
    if (fwrite(src, (size_t)f->elem_size, 1, f->fp) != 1)
      file_error(f, "error writing file");
    return;
  }
  need_generate(f);
  memcpy(f->buf, src, (size_t)f->elem_size);
  __pas_put(f);
}

/*===- Text output ----------------------------------------------------------===*/

/* The code generator wraps a write statement whose arguments are simple
 * (no Pascal calls) in __pas_write_begin/__pas_write_end: the arguments are
 * formatted into this thread-local buffer and written with one fwrite and
 * one lock. An exception leaving the statement leaves no lock behind; the
 * next write statement discards the unflushed buffer (optimization2.md
 * item 2). */
typedef struct WriteBatch {
  PasFile *file;
  char *data;
  size_t len, cap;
} WriteBatch;
_Thread_local WriteBatch __pas_write_batch;

static int batchActive(PasFile *f) { return __pas_write_batch.file == f; }

static void batchAppend(PasFile *f, const char *p, size_t n) {
  (void)f;
  if (n == 0) // (an empty string is a null pointer: memcpy of it, even of nothing, is undefined)
    return;
  if (__pas_write_batch.len + n > __pas_write_batch.cap) {
    size_t cap = __pas_write_batch.cap ? __pas_write_batch.cap : 256;
    while (cap < __pas_write_batch.len + n)
      cap *= 2;
    char *data = realloc(__pas_write_batch.data, cap);
    if (!data)
      __pas_runtime_error("out of memory in write");
    __pas_write_batch.data = data;
    __pas_write_batch.cap = cap;
  }
  memcpy(__pas_write_batch.data + __pas_write_batch.len, p, n);
  __pas_write_batch.len += n;
}

static void writeText(PasFile *f, const char *p, size_t n) {
  if (batchActive(f))
    batchAppend(f, p, n);
  else
    fwrite(p, 1, n, f->fp);
}

/* Starts a write: batched statements need no lock (the end takes it once);
 * the others take it here. */
static int writeStart(PasFile *f) {
  if (batchActive(f))
    return 0;
  io_lock();
  need_generate(f);
  return 1;
}

static void writeDone(int locked) {
  if (locked)
    io_unlock(NULL);
}

void __pas_write_begin(PasFile *f) {
  __pas_write_batch.file = f;
  __pas_write_batch.len = 0;
}

void __pas_write_discard(PasFile *f) {
  (void)f; /* no legitimate nested batch: a statement always starts clean */
  __pas_write_batch.file = NULL;
  __pas_write_batch.len = 0;
}

void __pas_write_end(PasFile *f) {
  if (__pas_write_batch.file != f)
    return;
  IO_GUARD();
  need_generate(f);
  if (__pas_write_batch.len)
    fwrite(__pas_write_batch.data, 1, __pas_write_batch.len, f->fp);
  __pas_write_batch.file = NULL;
  __pas_write_batch.len = 0;
}

static void pad(PasFile *f, int32_t n) {
  static const char spaces[64] =
      "                                                                ";
  while (n > 0) {
    size_t k = n > (int32_t)sizeof spaces ? sizeof spaces : (size_t)n;
    writeText(f, spaces, k);
    n -= (int32_t)k;
  }
}

/* Writes the decimal digits of v (unsigned) to buf; returns the length. */
static int decimal(char *buf, uint64_t v) {
  char tmp[20];
  int n = 0;
  do {
    tmp[n++] = (char)('0' + (int)(v % 10));
    v /= 10;
  } while (v);
  for (int i = 0; i < n; ++i)
    buf[i] = tmp[n - 1 - i];
  return n;
}

/* [-]digits.frac for frac <= 9, in the current rounding mode, or -1 when
 * the value or precision is out of the fast path's range. */
static int fixedText(char *buf, int cap, double x, int frac) {
  static const double powers[10] = {1e0, 1e1, 1e2, 1e3, 1e4,
                                    1e5, 1e6, 1e7, 1e8, 1e9};
  if (frac < 0 || frac > 9)
    return -1;
  double y = signbit(x) ? -x : x;
  double scaled = y * powers[frac];
  if (!(scaled < 1.0e15))
    return -1;
  /* y * 10^frac is not exact; fall back to snprintf when it is too close
   * to a rounding boundary for the multiplication error to change a digit. */
  double fracPart = scaled - floor(scaled);
  if (fabs(fracPart - 0.5) <= fabs(scaled) * 0x1p-50)
    return -1;
  double rounded = nearbyint(scaled);
  if (!(rounded < 1.0e15))
    return -1;
  uint64_t q = (uint64_t)rounded;
  uint64_t scale = (uint64_t)powers[frac];
  uint64_t ip = q / scale, fp = q % scale;
  int n = 0;
  if (signbit(x))
    buf[n++] = '-';
  n += decimal(buf + n, ip);
  if (frac > 0) {
    buf[n++] = '.';
    char digits[10];
    for (int i = frac - 1; i >= 0; --i) {
      digits[i] = (char)('0' + (int)(fp % 10));
      fp /= 10;
    }
    if (n + frac >= cap)
      return -1;
    memcpy(buf + n, digits, (size_t)frac);
    n += frac;
  }
  return n < cap ? n : -1;
}

void __pas_write_str(PasFile *f, const char *s, int64_t len, int32_t width) {
  int locked = writeStart(f);
  if (width > 0) {
    if (len > width) {
      if (!__pas_tp_mode)
        len = width; /* ISO 7185: truncate */
    } else {
      pad(f, width - (int32_t)len);
    }
  }
  writeText(f, s, (size_t)len);
  writeDone(locked);
}

void __pas_write_char(PasFile *f, char c, int32_t width) {
  int locked = writeStart(f);
  pad(f, width - 1);
  writeText(f, &c, 1);
  writeDone(locked);
}

void __pas_write_int(PasFile *f, int64_t v, int32_t width) {
  int locked = writeStart(f);
  char buf[24];
  int n = 0;
  uint64_t u;
  if (v < 0) {
    buf[n++] = '-';
    u = (uint64_t)0 - (uint64_t)v;
  } else {
    u = (uint64_t)v;
  }
  n += decimal(buf + n, u);
  pad(f, width - n); /* integers are never truncated */
  writeText(f, buf, (size_t)n);
  writeDone(locked);
}

void __pas_write_uint(PasFile *f, uint64_t v, int32_t width) {
  int locked = writeStart(f);
  char buf[24];
  int n = decimal(buf, v);
  pad(f, width - n);
  writeText(f, buf, (size_t)n);
  writeDone(locked);
}

int64_t __pas_enum_index(const int32_t *numbers, int64_t n, int64_t v) {
  for (int64_t i = 0; i < n; ++i)
    if (numbers[i] == v)
      return i;
  return -1;
}

void __pas_write_enum(PasFile *f, const unsigned char *const *names, int64_t v,
                      int32_t width) {
  int locked = writeStart(f);
  const unsigned char *s = names[v];
  writeText(f, (const char *)s + 1, s[0]);
  pad(f, width - s[0]);
  writeDone(locked);
}

void __pas_write_bool(PasFile *f, int32_t b, int32_t width) {
  if (b)
    __pas_write_str(f, __pas_tp_mode ? "TRUE" : "true", 4, width);
  else
    __pas_write_str(f, __pas_tp_mode ? "FALSE" : "false", 5, width);
}

void __pas_write_real(PasFile *f, double x, int32_t width, int32_t frac) {
  int locked = writeStart(f);
  char buf[512];
  int n;
  if (isnan(x) || isinf(x)) {
    const char *s = isnan(x) ? "NaN" : (x < 0 ? "-Inf" : " Inf");
    __pas_write_str(f, s, (int64_t)strlen(s), width);
    writeDone(locked);
    return;
  }
  if (frac >= 0) {
    /* Fixed-point: [-]digits.fraction, right-aligned in `width`. */
    n = fixedText(buf, (int)sizeof buf, x, frac);
    if (n < 0)
      n = snprintf(buf, sizeof buf, "%.*f", frac > 300 ? 300 : frac, x);
  } else {
    /* Floating-point: a sign position (' ' or '-'), one digit, '.',
     * DecPlaces digits, 'E', exponent sign, 3 exponent digits;
     * DecPlaces = max(width, 9) - 3 - 5. Default width is 22. */
    int total = width > 0 ? width : 22;
    if (total < 9)
      total = 9;
    int dec = total - 3 - 5;
    if (dec > 300)
      dec = 300;
    char tmp[512];
    snprintf(tmp, sizeof tmp, "%.*E", dec, fabs(x));
    char *e = strchr(tmp, 'E');
    int exponent = atoi(e + 1);
    *e = '\0';
    n = snprintf(buf, sizeof buf, "%c%sE%c%03d", signbit(x) ? '-' : ' ', tmp,
                 exponent < 0 ? '-' : '+', exponent < 0 ? -exponent : exponent);
  }
  if (n < 0)
    n = 0;
  if (n > (int)sizeof buf - 1)
    n = (int)sizeof buf - 1;
  pad(f, width - n); /* reals are never truncated */
  writeText(f, buf, (size_t)n);
  writeDone(locked);
}

void __pas_writeln(PasFile *f) {
  int locked = writeStart(f);
  writeText(f, "\n", 1);
  writeDone(locked);
}

/*===- Text input -----------------------------------------------------------===*/

/* Current char (after fill), or -1 at end of file. Line ends read as ' '. */
static int peek(PasFile *f) {
  fill(f);
  return f->at_eof ? -1 : f->buf[0];
}

static void advance(PasFile *f) { f->buf_full = 0; }

static void skip_blanks(PasFile *f, const char *what) {
  for (;;) {
    int c = peek(f);
    if (c < 0) {
      char msg[128];
      snprintf(msg, sizeof msg, "unexpected end of file while reading %s", what);
      file_error(f, msg);
    }
    if (c != ' ' && c != '\t' && c != '\f' && c != '\v' && !f->eoln)
      return;
    advance(f);
  }
}

/* Reads an integer whose magnitude is at most limit (+1 if negative). */
static int64_t read_integer(PasFile *f, uint64_t limit) {
  need_inspect(f);
  skip_blanks(f, "an integer");
  int negative = 0;
  int c = peek(f);
  if (c == '+' || c == '-') {
    negative = c == '-';
    advance(f);
    c = peek(f);
  }
  if (c < '0' || c > '9' || f->eoln)
    file_error(f, "invalid integer in input");
  uint64_t value = 0;
  while (c >= '0' && c <= '9' && !f->eoln) {
    unsigned d = (unsigned)(c - '0');
    if (value > (limit + (uint64_t)negative - d) / 10)
      file_error(f, "integer in input is out of range");
    value = value * 10 + d;
    advance(f);
    c = peek(f);
  }
  return negative ? (int64_t)(0 - value) : (int64_t)value;
}

int32_t __pas_read_int(PasFile *f) {
  IO_GUARD();
  return (int32_t)read_integer(f, INT32_MAX);
}

int64_t __pas_read_int64(PasFile *f) {
  IO_GUARD();
  return read_integer(f, INT64_MAX);
}

uint64_t __pas_read_uint64(PasFile *f) {
  IO_GUARD();
  need_inspect(f);
  skip_blanks(f, "an integer");
  int c = peek(f);
  if (c == '+') {
    advance(f);
    c = peek(f);
  }
  if (c < '0' || c > '9' || f->eoln)
    file_error(f, c == '-' ? "integer in input is out of range"
                           : "invalid integer in input");
  uint64_t value = 0;
  while (c >= '0' && c <= '9' && !f->eoln) {
    unsigned d = (unsigned)(c - '0');
    if (value > (UINT64_MAX - d) / 10)
      file_error(f, "integer in input is out of range");
    value = value * 10 + d;
    advance(f);
    c = peek(f);
  }
  return value;
}

double __pas_read_real(PasFile *f) {
  IO_GUARD();
  need_inspect(f);
  skip_blanks(f, "a real");
  char buf[128];
  size_t n = 0;
  int digits = 0;
  int c = peek(f);
#define TAKE()                                                                 \
  do {                                                                         \
    if (n < sizeof buf - 1)                                                    \
      buf[n++] = (char)c;                                                      \
    advance(f);                                                                \
    c = peek(f);                                                               \
  } while (0)
#define IS_DIGIT() (c >= '0' && c <= '9' && !f->eoln)
  if (c == '+' || c == '-')
    TAKE();
  while (IS_DIGIT()) {
    digits++;
    TAKE();
  }
  if (c == '.' && !f->eoln) {
    TAKE();
    while (IS_DIGIT()) {
      digits++;
      TAKE();
    }
  }
  if (digits && (c == 'e' || c == 'E') && !f->eoln) {
    TAKE();
    if ((c == '+' || c == '-') && !f->eoln)
      TAKE();
    while (IS_DIGIT())
      TAKE();
  }
#undef TAKE
#undef IS_DIGIT
  buf[n] = '\0';
  if (!digits)
    file_error(f, "invalid real number in input");
  return strtod(buf, NULL);
}

char __pas_read_char(PasFile *f) {
  IO_GUARD();
  need_inspect(f);
  int c = peek(f);
  if (c < 0)
    file_error(f, "unexpected end of file while reading a char");
  advance(f);
  return (char)c;
}

void __pas_readln(PasFile *f) {
  IO_GUARD();
  need_inspect(f);
  for (;;) {
    int c = peek(f);
    if (c < 0)
      return; /* lenient: readln at end of file does nothing */
    int was_eoln = f->eoln;
    advance(f);
    if (was_eoln)
      return;
  }
}

/*===- Heap -----------------------------------------------------------------===*/

/* Live heap allocations tracked in an interval treap keyed by start address
 * [start, end) with start < end. Kept out-of-line (never reading memory before
 * arbitrary pointers) so checked pointer operations remain safe on nil, stack,
 * global, freed, and foreign FFI addresses under sanitizers. External linkage
 * avoids duplicate state when libpascalrt.ll is linked (gen-runtime-ir.py). */
typedef struct PasAllocNode {
  uintptr_t start;
  uintptr_t end;
  uint32_t prio;
  struct PasAllocNode *left, *right;
} PasAllocNode;

PasAllocNode *__pas_alloc_root = NULL;
uint32_t __pas_alloc_rng = 0x9e3779b9u;
#ifndef _WIN32
pthread_rwlock_t __pas_alloc_rwlock = PTHREAD_RWLOCK_INITIALIZER;
#define ALLOC_RDLOCK() pthread_rwlock_rdlock(&__pas_alloc_rwlock)
#define ALLOC_RDUNLOCK() pthread_rwlock_unlock(&__pas_alloc_rwlock)
#define ALLOC_WRLOCK() pthread_rwlock_wrlock(&__pas_alloc_rwlock)
#define ALLOC_WRUNLOCK() pthread_rwlock_unlock(&__pas_alloc_rwlock)
#else
SRWLOCK __pas_alloc_srw = SRWLOCK_INIT;
#define ALLOC_RDLOCK() AcquireSRWLockShared(&__pas_alloc_srw)
#define ALLOC_RDUNLOCK() ReleaseSRWLockShared(&__pas_alloc_srw)
#define ALLOC_WRLOCK() AcquireSRWLockExclusive(&__pas_alloc_srw)
#define ALLOC_WRUNLOCK() ReleaseSRWLockExclusive(&__pas_alloc_srw)
#endif

/* Bumped (under the write lock) whenever a record disappears or changes its
 * extent: what a thread remembers of the tree is good until it moves. A new
 * record needs no bump, it overlaps none that is remembered (a block that was
 * freed bumped it). */
uint64_t __pas_alloc_epoch = 1;

/* Each thread remembers the last few blocks it found, so that the checks of a
 * loop over an array take no lock: the lock word is one cache line that every
 * thread writes, which made eight threads of checked accesses 300 times slower
 * than one (a read lock is an atomic update). External linkage and thread
 * local, as the other state (gen-runtime-ir.py). */
#define ALLOC_CACHE 4
typedef struct {
  uint64_t epoch;
  uintptr_t start[ALLOC_CACHE], end[ALLOC_CACHE];
  unsigned next;
} PasAllocCache;
_Thread_local PasAllocCache __pas_alloc_cache;

static uint32_t alloc_next_prio(void) {
  uint32_t x = __pas_alloc_rng;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  __pas_alloc_rng = x;
  return x;
}

static PasAllocNode *alloc_rot_left(PasAllocNode *x) {
  PasAllocNode *y = x->right;
  x->right = y->left;
  y->left = x;
  return y;
}

static PasAllocNode *alloc_rot_right(PasAllocNode *x) {
  PasAllocNode *y = x->left;
  x->left = y->right;
  y->right = x;
  return y;
}

static void alloc_track(void *p, size_t size) {
  if (!p)
    return;
  if (size == 0)
    size = 1;
  PasAllocNode *node = (PasAllocNode *)malloc(sizeof(PasAllocNode));
  if (!node)
    __pas_runtime_error("out of memory in allocation tracker");
  uintptr_t start = (uintptr_t)p;
  node->start = start;
  node->end = start + size;
  node->left = NULL;
  node->right = NULL;

  ALLOC_WRLOCK();
  node->prio = alloc_next_prio();
  PasAllocNode **path[128];
  int depth = 0;
  PasAllocNode **link = &__pas_alloc_root;
  while (*link) {
    PasAllocNode *cur = *link;
    if (start == cur->start) {
      cur->end = node->end;
      __atomic_add_fetch(&__pas_alloc_epoch, 1, __ATOMIC_RELEASE);
      ALLOC_WRUNLOCK();
      free(node);
      return;
    }
    if (depth < 128)
      path[depth++] = link;
    link = start < cur->start ? &cur->left : &cur->right;
  }
  *link = node;
  while (depth > 0) {
    PasAllocNode **plink = path[--depth];
    PasAllocNode *parent = *plink;
    if (start < parent->start) {
      if (parent->left->prio <= parent->prio)
        break;
      *plink = alloc_rot_right(parent);
    } else {
      if (parent->right->prio <= parent->prio)
        break;
      *plink = alloc_rot_left(parent);
    }
  }
  ALLOC_WRUNLOCK();
}

/* Whether p was recorded (and now is not). */
static int alloc_untrack(const void *p) {
  /* Nothing recorded: no lock, no search. A block's record is made before
   * the block can reach another thread, which therefore sees it. */
  if (!p || !__atomic_load_n(&__pas_alloc_root, __ATOMIC_RELAXED))
    return 0;
  uintptr_t start = (uintptr_t)p;
  ALLOC_WRLOCK();
  PasAllocNode **link = &__pas_alloc_root;
  while (*link && (*link)->start != start)
    link = start < (*link)->start ? &(*link)->left : &(*link)->right;
  if (!*link) {
    ALLOC_WRUNLOCK();
    return 0;
  }
  while ((*link)->left && (*link)->right) {
    if ((*link)->left->prio > (*link)->right->prio) {
      *link = alloc_rot_right(*link);
      link = &(*link)->right;
    } else {
      *link = alloc_rot_left(*link);
      link = &(*link)->left;
    }
  }
  PasAllocNode *victim = *link;
  *link = victim->left ? victim->left : victim->right;
  __atomic_add_fetch(&__pas_alloc_epoch, 1, __ATOMIC_RELEASE);
  ALLOC_WRUNLOCK();
  free(victim);
  return 1;
}

/* Finds the live allocation containing addr (either start <= addr < end, or
 * one-past-the-end addr == end when prefer_prev is true or no block starts
 * at addr). Caller holds ALLOC_RDLOCK(). */
static int alloc_find_locked(uintptr_t addr, int prefer_prev,
                             uintptr_t *out_start, uintptr_t *out_end) {
  PasAllocNode *cur = __pas_alloc_root;
  PasAllocNode *cand = NULL;
  PasAllocNode *prev = NULL;
  while (cur) {
    if (addr < cur->start) {
      cur = cur->left;
    } else {
      if (cur->start < addr)
        prev = cur;
      cand = cur;
      if (addr == cur->start)
        break;
      cur = cur->right;
    }
  }
  if (!cand)
    return 0;
  if (addr == cand->start && prefer_prev && prev && prev->end == addr)
    cand = prev;
  if (addr < cand->start || addr > cand->end)
    return 0;
  *out_start = cand->start;
  *out_end = cand->end;
  return 1;
}

/* alloc_find_locked, for a caller that holds no lock: from what this thread
 * remembers if the tree has not changed, else under the read lock. Only an
 * address strictly inside a block (or at its start, when the block before is
 * not wanted) is answered from memory: at the end of one block and the start
 * of the next the answer depends on prefer_prev, and goes to the tree. */
static int alloc_find(uintptr_t addr, int prefer_prev, uintptr_t *out_start,
                      uintptr_t *out_end) {
  PasAllocCache *c = &__pas_alloc_cache;
  if (c->epoch == __atomic_load_n(&__pas_alloc_epoch, __ATOMIC_ACQUIRE)) {
    for (int i = 0; i < ALLOC_CACHE; ++i)
      if (c->end[i] > addr && (c->start[i] < addr ||
                               (c->start[i] == addr && !prefer_prev))) {
        *out_start = c->start[i];
        *out_end = c->end[i];
        return 1;
      }
  }
  ALLOC_RDLOCK();
  int ok = alloc_find_locked(addr, prefer_prev, out_start, out_end);
  uint64_t ep = __atomic_load_n(&__pas_alloc_epoch, __ATOMIC_RELAXED);
  ALLOC_RDUNLOCK();
  if (ok && *out_end > addr) {
    if (c->epoch != ep) {
      memset(c->start, 0, sizeof c->start);
      memset(c->end, 0, sizeof c->end);
      c->epoch = ep;
    }
    unsigned i = c->next++ % ALLOC_CACHE;
    c->start[i] = *out_start;
    c->end[i] = *out_end;
  }
  return ok;
}

/* Which allocations are recorded ({$memtracking}): __pas_new and
 * __pas_realloc are "auto", recording when the program has checked pointer
 * arithmetic anywhere; the _tracked and _untracked ones always and never do.
 * A block with no record fails a checked operation. */
int32_t __pas_alloc_auto = 0;

void __pas_memtracking_auto(void) { __pas_alloc_auto = 1; }

/* Heap statistics: the blocks the program can free itself (new, getmem,
 * reallocmem, class instances; not the runtime's own, nor strings and dynamic
 * arrays). Sizes are what the C library says the block holds, as it cannot be
 * asked for the size asked. Plain while there is one thread, atomic once
 * threads have started (as the reference counts are). External linkage, for
 * the reason of the allocation tree above. */
int64_t __pas_heap_blocks = 0;  /* live now */
int64_t __pas_heap_bytes = 0;   /* live now */
int64_t __pas_heap_peak = 0;    /* most bytes live at once */
int64_t __pas_heap_total = 0;   /* blocks ever made */
int32_t __pas_heap_on = 0;      /* {$heapstats on}: counting */

int32_t __pas_heap_report_on = 0; /* {$heapstats report} */

/* Called at startup, before the first block, by a module with
 * {$heapstats on}: from then on blocks are counted. */
void __pas_heap_stats_on(void) { __pas_heap_on = 1; }

/* {$heapstats report}: counted, and a line on stderr at the end of the
 * program for the blocks still live (the exit code is not changed). */
void __pas_heap_stats_report(void) {
  __pas_heap_on = 1;
  __pas_heap_report_on = 1;
}

/* The VMT of a freed object (debug mode): what the object points to from its
 * free until its memory leaves the queue. A virtual call through it, which
 * includes the Destroy of a second Free, is a runtime error; `is` says no.
 * [parent, name, size, interface table, depth, ancestors, methods...]; the
 * slots of the methods are all the same routine. Written once, before any
 * object is freed; external linkage, as the other state. */
#define HD_VMT_METHODS 1024
void *__pas_freed_vmt[6 + HD_VMT_METHODS];
void *__pas_freed_ancestors[1];

static void freed_object_called(void) {
  __pas_runtime_error(
      "a virtual method was called on an object that was freed");
}

/* (slot 6 is Destroy: what Free of the object calls) */
static void freed_object_destroyed(void) {
  __pas_runtime_error("'Free' of an object that was already freed");
}

/* {$heapstats debug}: counted, reported, and every block checked (below). */
/* Where each block was allocated is recorded only if the environment of the
 * run says so (P3_HEAP_SITES=1): it takes about a microsecond a block, thirty
 * times what the rest of the debugging does. */
int32_t __pas_hd_sites = 0;

void __pas_heap_stats_debug(void) {
  const char *sites = getenv("P3_HEAP_SITES");
  __pas_hd_sites = sites && sites[0] && sites[0] != '0';
  __pas_freed_ancestors[0] = (void *)__pas_freed_vmt;
  __pas_freed_vmt[0] = NULL;
  __pas_freed_vmt[1] = (void *)"\014freed object";
  __pas_freed_vmt[2] = (void *)(uintptr_t)(2 * sizeof(void *));
  __pas_freed_vmt[3] = NULL;
  __pas_freed_vmt[4] = (void *)(uintptr_t)0;
  __pas_freed_vmt[5] = (void *)__pas_freed_ancestors;
  for (int i = 0; i < HD_VMT_METHODS; ++i)
    __pas_freed_vmt[6 + i] = (void *)freed_object_called;
  __pas_freed_vmt[6] = (void *)freed_object_destroyed;
  __pas_heap_on = 1;
  __pas_heap_report_on = 1;
  __pas_heap_debug = 1;
}

int32_t __pas_heap_debug = 0; /* {$heapstats debug}, below */
static int hd_size(const void *p, size_t *out);

uint64_t __pas_heap_memsize(const void *p) {
  if (!p)
    return 0;
  /* In debug mode every block is in the table; a pointer that is not in it
   * has no size (the C library is not asked: _msize aborts the process on a
   * pointer that is not a block, where the debugger wants to say so). */
  if (__pas_heap_debug) {
    size_t asked = 0;
    hd_size(p, &asked);
    return asked;
  }
#if defined(__APPLE__)
  return malloc_size(p);
#elif defined(_WIN32)
  return _msize((void *)p);
#else
  return malloc_usable_size((void *)p);
#endif
}

/* Expected leaks: blocks the program leaves allocated on purpose (a singleton,
 * what lives until the process ends), marked with RegisterExpectedMemoryLeak
 * so that the leak report does not count them. The counters keep them, so
 * GetHeapStatus still tells the truth; the report takes them off. A set of
 * addresses (open addressing, 0 empty, 1 removed) under its own lock, looked
 * at on a free only while it is not empty. External linkage, as the other
 * state (gen-runtime-ir.py). */
int64_t __pas_heap_exp_n = 0;     /* blocks marked */
int64_t __pas_heap_exp_bytes = 0; /* their sizes, as the counters count them */
uintptr_t *__pas_heap_exp_tab = NULL;
size_t __pas_heap_exp_cap = 0, __pas_heap_exp_used = 0; /* used: and removed */
#ifndef _WIN32
pthread_mutex_t __pas_heap_exp_mutex = PTHREAD_MUTEX_INITIALIZER;
#define EXP_LOCK() pthread_mutex_lock(&__pas_heap_exp_mutex)
#define EXP_UNLOCK() pthread_mutex_unlock(&__pas_heap_exp_mutex)
#else
SRWLOCK __pas_heap_exp_srw = SRWLOCK_INIT;
#define EXP_LOCK() AcquireSRWLockExclusive(&__pas_heap_exp_srw)
#define EXP_UNLOCK() ReleaseSRWLockExclusive(&__pas_heap_exp_srw)
#endif

static size_t exp_slot(uintptr_t addr, size_t cap) {
  return (size_t)(((uint64_t)(addr >> 4) * 0x9E3779B97F4A7C15ull) >> 24) &
         (cap - 1);
}

/* The slot of addr, or -1 (lock held). */
static long exp_find(uintptr_t addr) {
  if (!__pas_heap_exp_cap)
    return -1;
  size_t i = exp_slot(addr, __pas_heap_exp_cap);
  while (__pas_heap_exp_tab[i]) {
    if (__pas_heap_exp_tab[i] == addr)
      return (long)i;
    i = (i + 1) & (__pas_heap_exp_cap - 1);
  }
  return -1;
}

/* Marks addr (lock held); 1 if it was not marked. */
static int exp_add(uintptr_t addr) {
  if (exp_find(addr) >= 0)
    return 0;
  if ((__pas_heap_exp_used + 1) * 10 > __pas_heap_exp_cap * 7) {
    size_t cap = __pas_heap_exp_cap ? __pas_heap_exp_cap : 64;
    while (cap < ((size_t)__pas_heap_exp_n + 1) * 4)
      cap *= 2;
    uintptr_t *tab = (uintptr_t *)calloc(cap, sizeof(uintptr_t));
    if (!tab)
      __pas_runtime_error("out of memory in the expected leaks");
    for (size_t i = 0; i < __pas_heap_exp_cap; ++i)
      if (__pas_heap_exp_tab[i] > 1) {
        size_t j = exp_slot(__pas_heap_exp_tab[i], cap);
        while (tab[j])
          j = (j + 1) & (cap - 1);
        tab[j] = __pas_heap_exp_tab[i];
      }
    free(__pas_heap_exp_tab);
    __pas_heap_exp_tab = tab;
    __pas_heap_exp_cap = cap;
    __pas_heap_exp_used = (size_t)__pas_heap_exp_n;
  }
  size_t i = exp_slot(addr, __pas_heap_exp_cap);
  while (__pas_heap_exp_tab[i] > 1)
    i = (i + 1) & (__pas_heap_exp_cap - 1);
  if (__pas_heap_exp_tab[i] == 0)
    ++__pas_heap_exp_used;
  __pas_heap_exp_tab[i] = addr;
  return 1;
}

/* Whether the block is marked as expected. */
static int exp_has(const void *p) {
  if (!__atomic_load_n(&__pas_heap_exp_n, __ATOMIC_RELAXED))
    return 0;
  EXP_LOCK();
  int r = exp_find((uintptr_t)p) >= 0;
  EXP_UNLOCK();
  return r;
}

/* Takes the mark off a block that is going away (or moving); 1 if it had one.
 * n: its size, as the counters count it. */
static int exp_forget(const void *p, int64_t n) {
  EXP_LOCK();
  long i = exp_find((uintptr_t)p);
  if (i >= 0) {
    __pas_heap_exp_tab[i] = 1;
    __atomic_fetch_sub(&__pas_heap_exp_n, 1, __ATOMIC_RELAXED);
    __pas_heap_exp_bytes -= n;
  }
  EXP_UNLOCK();
  return i >= 0;
}

static void heap_gain(const void *p) {
  if (!__pas_heap_on)
    return;
  int64_t n = (int64_t)__pas_heap_memsize(p);
  if (!__pas_threads_started) {
    __pas_heap_blocks += 1;
    __pas_heap_total += 1;
    __pas_heap_bytes += n;
    if (__pas_heap_bytes > __pas_heap_peak)
      __pas_heap_peak = __pas_heap_bytes;
    return;
  }
  __atomic_fetch_add(&__pas_heap_blocks, 1, __ATOMIC_RELAXED);
  __atomic_fetch_add(&__pas_heap_total, 1, __ATOMIC_RELAXED);
  int64_t now = __atomic_add_fetch(&__pas_heap_bytes, n, __ATOMIC_RELAXED);
  int64_t peak = __atomic_load_n(&__pas_heap_peak, __ATOMIC_RELAXED);
  while (now > peak &&
         !__atomic_compare_exchange_n(&__pas_heap_peak, &peak, now, 1,
                                      __ATOMIC_RELAXED, __ATOMIC_RELAXED))
    ;
}

/* (before the block is freed or moved: its size is gone after) */
/* The block is going (or moving): 1 if it was marked as an expected leak. */
static int heap_loss(const void *p) {
  if (!__pas_heap_on)
    return 0;
  int64_t n = (int64_t)__pas_heap_memsize(p);
  int expected = 0;
  if (__builtin_expect(__atomic_load_n(&__pas_heap_exp_n, __ATOMIC_RELAXED), 0))
    expected = exp_forget(p, n);
  if (!__pas_threads_started) {
    __pas_heap_blocks -= 1;
    __pas_heap_bytes -= n;
    return expected;
  }
  __atomic_fetch_sub(&__pas_heap_blocks, 1, __ATOMIC_RELAXED);
  __atomic_fetch_sub(&__pas_heap_bytes, n, __ATOMIC_RELAXED);
  return expected;
}

/* out: blocks live, bytes live, peak bytes, blocks ever made */
/* What the program has not freed, as the leak report counts it: the live
 * blocks and bytes less the ones marked as expected leaks. out[0]: blocks,
 * out[1]: bytes. */
void __pas_heap_unfreed(int64_t *out) {
  int64_t st[4];
  __pas_heap_stats(st);
  out[0] = st[0] - __atomic_load_n(&__pas_heap_exp_n, __ATOMIC_RELAXED);
  out[1] = st[1] - __pas_heap_exp_bytes;
}

void __pas_heap_stats(int64_t *out) {
  out[0] = __atomic_load_n(&__pas_heap_blocks, __ATOMIC_RELAXED);
  out[1] = __atomic_load_n(&__pas_heap_bytes, __ATOMIC_RELAXED);
  out[2] = __atomic_load_n(&__pas_heap_peak, __ATOMIC_RELAXED);
  out[3] = __atomic_load_n(&__pas_heap_total, __ATOMIC_RELAXED);
}

/*===- Heap debugging ({$heapstats debug}) ----------------------------------===
 * What FastMM calls its full debug mode, with the C library's allocator under
 * it: every block of new/getmem/reallocmem/instances is entered in a table
 * (address, size, number, live or freed) and has 16 guard bytes after it. A
 * freed block is poisoned and kept in a queue for a while, still in the table,
 * so that
 *   - freeing it again is a runtime error naming the block (double free),
 *   - freeing a pointer that starts no block (inside one, the stack, a
 *     global, memory of the C library) is a runtime error,
 *   - writing past the end of a block is found when it is freed,
 *   - writing into a freed block is found when it leaves the queue.
 * At the end of the program the blocks still live are listed, by number.
 * Slow and memory-hungry on purpose: it is for finding the bug, not for
 * running. The state has external linkage, as the allocation tree's. */
#define HD_FRAMES 8
typedef struct PasHeapRec {
  uintptr_t addr;
  size_t size;
  uint64_t id;
  int32_t state; /* 0 empty, 1 live, 2 freed (queued), 3 gone (tombstone) */
  int32_t head;  /* bytes at the start left alone when poisoned (an object's VMT) */
  uintptr_t *bt; /* NULL, or 2 * HD_FRAMES return addresses (0 ends): where it was
                  * allocated, then where it was freed; kept until it leaves the queue */
} PasHeapRec;

#define HD_GUARD 16
#define HD_GUARD_BYTE 0xAB
#define HD_POISON_BYTE 0xDD
#define HD_QUEUE_BLOCKS 4096
#define HD_QUEUE_BYTES ((size_t)64 << 20)

PasHeapRec *__pas_hd_tab = NULL;
size_t __pas_hd_cap = 0, __pas_hd_used = 0; /* slots; used + tombstones */
uint64_t __pas_hd_next = 1;
uintptr_t *__pas_hd_queue = NULL;
size_t __pas_hd_qhead = 0, __pas_hd_qcount = 0, __pas_hd_qbytes = 0;
#ifndef _WIN32
pthread_mutex_t __pas_hd_mutex = PTHREAD_MUTEX_INITIALIZER;
#define HD_LOCK() pthread_mutex_lock(&__pas_hd_mutex)
#define HD_UNLOCK() pthread_mutex_unlock(&__pas_hd_mutex)
#else
SRWLOCK __pas_hd_srw = SRWLOCK_INIT;
#define HD_LOCK() AcquireSRWLockExclusive(&__pas_hd_srw)
#define HD_UNLOCK() ReleaseSRWLockExclusive(&__pas_hd_srw)
#endif

static size_t hd_slot(uintptr_t addr, size_t cap) {
  return (size_t)(((uint64_t)(addr >> 4) * 0x9E3779B97F4A7C15ull) >> 20) &
         (cap - 1);
}

/* (lock held) */
static PasHeapRec *hd_find(uintptr_t addr) {
  if (!__pas_hd_cap)
    return NULL;
  for (size_t i = hd_slot(addr, __pas_hd_cap);; i = (i + 1) & (__pas_hd_cap - 1)) {
    PasHeapRec *r = &__pas_hd_tab[i];
    if (r->state == 0)
      return NULL;
    if (r->state != 3 && r->addr == addr)
      return r;
  }
}

/* (lock held) */
static void hd_grow(void) {
  size_t cap = __pas_hd_cap ? __pas_hd_cap : 1024;
  size_t live = 0;
  for (size_t i = 0; i < __pas_hd_cap; ++i)
    if (__pas_hd_tab[i].state == 1 || __pas_hd_tab[i].state == 2)
      ++live;
  while (cap < (live + 1) * 4)
    cap *= 2;
  PasHeapRec *tab = (PasHeapRec *)calloc(cap, sizeof(PasHeapRec));
  if (!tab)
    __pas_runtime_error("out of memory in the heap debugger");
  for (size_t i = 0; i < __pas_hd_cap; ++i) {
    PasHeapRec *r = &__pas_hd_tab[i];
    if (r->state != 1 && r->state != 2)
      continue;
    size_t j = hd_slot(r->addr, cap);
    while (tab[j].state)
      j = (j + 1) & (cap - 1);
    tab[j] = *r;
  }
  free(__pas_hd_tab);
  __pas_hd_tab = tab;
  __pas_hd_cap = cap;
  __pas_hd_used = live;
}

/* (lock held) */
static void hd_insert(uintptr_t addr, size_t size, uintptr_t *bt) {
  if ((__pas_hd_used + 1) * 10 > __pas_hd_cap * 7)
    hd_grow();
  size_t i = hd_slot(addr, __pas_hd_cap);
  while (__pas_hd_tab[i].state == 1 || __pas_hd_tab[i].state == 2)
    i = (i + 1) & (__pas_hd_cap - 1);
  if (__pas_hd_tab[i].state == 0)
    ++__pas_hd_used;
  __pas_hd_tab[i].addr = addr;
  __pas_hd_tab[i].size = size;
  __pas_hd_tab[i].id = __pas_hd_next++;
  __pas_hd_tab[i].state = 1;
  __pas_hd_tab[i].head = 0;
  __pas_hd_tab[i].bt = bt;
}

/* The size asked for, of a block in the table (live or freed). */
static int hd_size(const void *p, size_t *out) {
  HD_LOCK();
  PasHeapRec *r = hd_find((uintptr_t)p);
  if (r)
    *out = r->size;
  HD_UNLOCK();
  return r != NULL;
}

/* The return addresses of the callers of hd_new, the first one (__pas_hd_capture's
 * own) left out. Not inlined, so that what is left out is always the same.
 * What the C library cannot do (no execinfo.h) leaves them 0. */
/* External, so that programs that have the runtime inlined (-O1 and up) call
 * the library's copy, whose unwind information the unwinder needs (the inlined
 * IR is built without). */
__attribute__((noinline)) void __pas_hd_capture(uintptr_t *out) {
  memset(out, 0, HD_FRAMES * sizeof *out);
#if defined(_WIN32)
  void *f[HD_FRAMES];
  USHORT n = CaptureStackBackTrace(1, HD_FRAMES, f, NULL);
  for (USHORT i = 0; i < n; ++i)
    out[i] = (uintptr_t)f[i];
#elif defined(PAS_HAVE_BACKTRACE)
  void *f[HD_FRAMES + 1];
  int n = backtrace(f, HD_FRAMES + 1);
  for (int i = 1; i < n; ++i)
    out[i - 1] = (uintptr_t)f[i];
#endif
}

static void *hd_new(size_t n) {
  unsigned char *p = (unsigned char *)calloc(1, n + HD_GUARD);
  if (!p)
    __pas_runtime_error("out of memory in 'new'");
  memset(p + n, HD_GUARD_BYTE, HD_GUARD);
  uintptr_t *bt = NULL;
  if (__pas_hd_sites && (bt = (uintptr_t *)calloc(2 * HD_FRAMES, sizeof *bt)))
    __pas_hd_capture(bt);
  HD_LOCK();
  hd_insert((uintptr_t)p, n, bt);
  HD_UNLOCK();
  return p;
}

static int hd_intact(const unsigned char *p, size_t n, unsigned char byte,
                     size_t count) {
  for (size_t i = 0; i < count; ++i)
    if (p[n + i] != byte)
      return 0;
  return 1;
}

/* A block of the queue (lock held) leaves it: still poisoned, or something
 * wrote into it; the memory goes back to the C library. Returns the number
 * of the block if it was written to, else 0. */
static uint64_t hd_evict(uintptr_t **bt_out) {
  uintptr_t addr = __pas_hd_queue[__pas_hd_qhead];
  __pas_hd_qhead = (__pas_hd_qhead + 1) % HD_QUEUE_BLOCKS;
  --__pas_hd_qcount;
  PasHeapRec *r = hd_find(addr);
  uint64_t bad = 0;
  if (r) {
    const unsigned char *p = (const unsigned char *)addr;
    for (size_t i = (size_t)r->head < r->size ? (size_t)r->head : r->size;
         i < r->size; ++i)
      if (p[i] != HD_POISON_BYTE) {
        bad = r->id;
        break;
      }
    __pas_hd_qbytes -= r->size;
    r->state = 3;
    if (bad)
      *bt_out = r->bt; /* (the caller prints them, then frees them) */
    else
      free(r->bt);
    r->bt = NULL;
  }
  free((void *)addr);
  return bad;
}

/* The free of every block (what: the operation, for the message): checks it,
 * poisons it and queues it. head: bytes at its start not to poison (an
 * object's VMT pointer). */
static void hd_print_frames(const char *title, const uintptr_t *bt);
static void hd_print_block_sites(uint64_t id, const uintptr_t *bt, const char *verb);

static void hd_release(void *ptr, const char *what, size_t head) {
  char msg[160];
  uintptr_t addr = (uintptr_t)ptr;
  uint64_t bad = 0, id = 0;
  uintptr_t *badbt = NULL;
  uintptr_t here[HD_FRAMES], sites[2 * HD_FRAMES]; /* this call; the block's */
  int have_sites = 0;
  memset(here, 0, sizeof here);
  if (__pas_hd_sites)
    __pas_hd_capture(here);
  msg[0] = 0;
  HD_LOCK();
  PasHeapRec *r = hd_find(addr);
  if (r && r->bt) { /* (copied: another thread may evict the block) */
    memcpy(sites, r->bt, sizeof sites);
    have_sites = 1;
    id = r->id;
  }
  if (!r) {
    snprintf(msg, sizeof msg,
             "'%s' of a pointer that is not the start of a heap block", what);
  } else if (r->state == 2) {
    snprintf(msg, sizeof msg,
             "'%s' of a block that was already freed (block #%" PRIu64
             ", %zu bytes)",
             what, r->id, r->size);
  } else if (!hd_intact((const unsigned char *)addr, r->size, HD_GUARD_BYTE,
                        HD_GUARD)) {
    snprintf(msg, sizeof msg,
             "block #%" PRIu64 " (%zu bytes) was written past its end", r->id,
             r->size);
  } else {
    if (head > r->size)
      head = r->size;
    memset((unsigned char *)ptr + head, HD_POISON_BYTE, r->size - head);
    r->head = (int32_t)head;
    r->state = 2;
    if (r->bt) /* (where it is freed, next to where it was allocated) */
      memcpy(r->bt + HD_FRAMES, here, sizeof here);
    if (!__pas_hd_queue)
      __pas_hd_queue =
          (uintptr_t *)calloc(HD_QUEUE_BLOCKS, sizeof(uintptr_t));
    if (!__pas_hd_queue) {
      HD_UNLOCK();
      __pas_runtime_error("out of memory in the heap debugger");
    }
    __pas_hd_queue[(__pas_hd_qhead + __pas_hd_qcount) % HD_QUEUE_BLOCKS] = addr;
    ++__pas_hd_qcount;
    __pas_hd_qbytes += r->size;
    while (!bad && (__pas_hd_qcount > HD_QUEUE_BLOCKS - 1 ||
                    (__pas_hd_qbytes > HD_QUEUE_BYTES && __pas_hd_qcount > 1)))
      bad = hd_evict(&badbt);
  }
  HD_UNLOCK();
  if (msg[0]) {
    if (have_sites)
      hd_print_block_sites(id, sites, "was");
    hd_print_frames("this call is at", here);
    __pas_runtime_error(msg);
  }
  if (bad) {
    if (badbt) {
      hd_print_block_sites(bad, badbt, "was");
      free(badbt);
    }
    snprintf(msg, sizeof msg, "block #%" PRIu64 " was written to after it was freed",
             bad);
    __pas_runtime_error(msg);
  }
}

/* The size of a live block, for reallocmem; errors as hd_release does. */
static size_t hd_live_size(const void *p, const char *what) {
  char msg[160];
  size_t n = 0;
  int ok = 0;
  msg[0] = 0;
  HD_LOCK();
  PasHeapRec *r = hd_find((uintptr_t)p);
  if (!r)
    snprintf(msg, sizeof msg,
             "'%s' of a pointer that is not the start of a heap block", what);
  else if (r->state == 2)
    snprintf(msg, sizeof msg,
             "'%s' of a block that was already freed (block #%" PRIu64
             ", %zu bytes)",
             what, r->id, r->size);
  else {
    n = r->size;
    ok = 1;
  }
  HD_UNLOCK();
  if (!ok)
    __pas_runtime_error(msg);
  return n;
}

static int hd_cmp_rec(const void *a, const void *b) {
  uint64_t x = ((const PasHeapRec *)a)->id, y = ((const PasHeapRec *)b)->id;
  return x < y ? -1 : x > y;
}

/* Naming a return address for the leak list. On Linux the executable's own
 * symbol table is read (dladdr sees only what is exported, and p3 programs are
 * not linked with -rdynamic); on macOS dladdr does it. Elsewhere (and for a
 * stripped file) only module+offset is printed, which addr2line or atos
 * resolve, with line numbers if the program was compiled with -g. */
typedef struct {
  const char *name; /* the routine, or NULL */
  uintptr_t off;    /* from its start, if named; else from the module's */
  uintptr_t modoff; /* from the module's start (what addr2line takes) */
  const char *mod;  /* file name of the module, or NULL */
  int is_main;      /* the routine is `main` */
} HdWhere;

#if defined(__linux__) && defined(__GLIBC__)
typedef struct {
  uintptr_t value, size;
  const char *name;
} HdSym;
/* (external linkage, as the other state: gen-runtime-ir.py) */
HdSym *__pas_hd_syms;
size_t __pas_hd_nsyms;
unsigned char *__pas_hd_elf; /* the file, kept for the names */
int __pas_hd_syms_state;     /* 0 not tried, 1 loaded, 2 none */

static int hd_sym_cmp(const void *a, const void *b) {
  uintptr_t x = ((const HdSym *)a)->value, y = ((const HdSym *)b)->value;
  return x < y ? -1 : x > y;
}

__attribute__((noinline, cold)) static void hd_syms_load(void) {
  __pas_hd_syms_state = 2;
  FILE *f = fopen("/proc/self/exe", "rb");
  if (!f)
    return;
  fseek(f, 0, SEEK_END);
  long len = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (len < (long)sizeof(Elf64_Ehdr) || !(__pas_hd_elf = (unsigned char *)malloc((size_t)len))) {
    fclose(f);
    return;
  }
  size_t got = fread(__pas_hd_elf, 1, (size_t)len, f);
  fclose(f);
  const Elf64_Ehdr *eh = (const Elf64_Ehdr *)__pas_hd_elf;
  if (got != (size_t)len || memcmp(eh->e_ident, ELFMAG, SELFMAG) != 0 ||
      eh->e_ident[EI_CLASS] != ELFCLASS64 || eh->e_shoff == 0 ||
      eh->e_shoff + (uint64_t)eh->e_shnum * sizeof(Elf64_Shdr) > (uint64_t)len)
    return;
  const Elf64_Shdr *sh = (const Elf64_Shdr *)(__pas_hd_elf + eh->e_shoff);
  for (unsigned i = 0; i < eh->e_shnum; ++i) {
    if (sh[i].sh_type != SHT_SYMTAB || sh[i].sh_link >= eh->e_shnum)
      continue;
    const Elf64_Shdr *str = &sh[sh[i].sh_link];
    if (sh[i].sh_offset + sh[i].sh_size > (uint64_t)len ||
        str->sh_offset + str->sh_size > (uint64_t)len)
      return;
    const Elf64_Sym *sym = (const Elf64_Sym *)(__pas_hd_elf + sh[i].sh_offset);
    size_t n = sh[i].sh_size / sizeof(Elf64_Sym);
    __pas_hd_syms = (HdSym *)malloc((n ? n : 1) * sizeof(HdSym));
    if (!__pas_hd_syms)
      return;
    for (size_t k = 0; k < n; ++k)
      if (ELF64_ST_TYPE(sym[k].st_info) == STT_FUNC && sym[k].st_size > 0 &&
          sym[k].st_name < str->sh_size) {
        __pas_hd_syms[__pas_hd_nsyms].value = sym[k].st_value;
        __pas_hd_syms[__pas_hd_nsyms].size = sym[k].st_size;
        __pas_hd_syms[__pas_hd_nsyms].name = (const char *)__pas_hd_elf + str->sh_offset + sym[k].st_name;
        ++__pas_hd_nsyms;
      }
    qsort(__pas_hd_syms, __pas_hd_nsyms, sizeof(HdSym), hd_sym_cmp);
    __pas_hd_syms_state = __pas_hd_nsyms ? 1 : 2;
    return;
  }
}

struct HdFind {
  uintptr_t addr;
  int first; /* the object being visited is the program itself */
  int found;
  uintptr_t bias;
  const char *name;
};

static int hd_find_cb(struct dl_phdr_info *info, size_t size, void *data) {
  (void)size;
  struct HdFind *f = (struct HdFind *)data;
  for (unsigned i = 0; i < info->dlpi_phnum; ++i) {
    const Elf64_Phdr *ph = &info->dlpi_phdr[i];
    if (ph->p_type == PT_LOAD && f->addr >= info->dlpi_addr + ph->p_vaddr &&
        f->addr < info->dlpi_addr + ph->p_vaddr + ph->p_memsz) {
      f->found = 1;
      f->bias = info->dlpi_addr;
      f->name = info->dlpi_name;
      return 1;
    }
  }
  f->first = 0;
  return 0;
}

__attribute__((noinline, cold)) static void hd_where(uintptr_t ret, HdWhere *w) {
  memset(w, 0, sizeof *w);
  uintptr_t a = ret - 1; /* inside the call, not after it */
  struct HdFind f = {a, 1, 0, 0, NULL};
  dl_iterate_phdr(hd_find_cb, &f);
  if (!f.found) {
    w->off = a;
    return;
  }
  uintptr_t off = a - f.bias;
  if (!f.name || !f.name[0]) { /* the program */
    w->mod = "program";
    if (!__pas_hd_syms_state)
      hd_syms_load();
    if (__pas_hd_syms_state == 1) {
      size_t lo = 0, hi = __pas_hd_nsyms; /* the last symbol that starts at or before off */
      while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (__pas_hd_syms[mid].value <= off)
          lo = mid + 1;
        else
          hi = mid;
      }
      while (lo > 0) {
        const HdSym *y = &__pas_hd_syms[lo - 1];
        if (off < y->value + y->size) {
          w->name = y->name;
          w->off = off - y->value;
          w->modoff = off;
          w->is_main = strcmp(y->name, "main") == 0;
          return;
        }
        if (off - y->value > ((uintptr_t)1 << 20))
          break;
        --lo; /* (an alias that ends sooner) */
        if (lo + 8 < hi)
          break;
      }
    }
    w->off = off;
    w->modoff = off;
    return;
  }
  const char *slash = strrchr(f.name, '/');
  w->mod = slash ? slash + 1 : f.name;
  w->off = off;
  w->modoff = off;
}
#elif defined(__APPLE__)
__attribute__((noinline, cold)) static void hd_where(uintptr_t ret, HdWhere *w) {
  memset(w, 0, sizeof *w);
  uintptr_t a = ret - 1;
  Dl_info d;
  if (!dladdr((void *)a, &d)) {
    w->off = a;
    return;
  }
  const char *slash = d.dli_fname ? strrchr(d.dli_fname, '/') : NULL;
  w->mod = d.dli_fname ? (slash ? slash + 1 : d.dli_fname) : NULL;
  if (d.dli_sname) {
    w->name = d.dli_sname[0] == '_' ? d.dli_sname + 1 : d.dli_sname;
    w->off = a - (uintptr_t)d.dli_saddr;
    w->is_main = strcmp(w->name, "main") == 0;
  } else {
    w->off = a - (uintptr_t)d.dli_fbase;
  }
  w->modoff = a - (uintptr_t)d.dli_fbase;
}
#elif defined(_WIN32)
__attribute__((noinline, cold)) static void hd_where(uintptr_t ret, HdWhere *w) {
  memset(w, 0, sizeof *w);
  uintptr_t a = ret - 1;
  HMODULE m = NULL;
  char file[MAX_PATH];
  if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                             GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                         (LPCSTR)a, &m) &&
      GetModuleFileNameA(m, file, sizeof file)) {
    const char *slash = strrchr(file, '\\');
    w->mod = slash ? slash + 1 : file;
    w->off = a - (uintptr_t)m;
    w->modoff = w->off;
  } else {
    w->off = a;
  }
}
#else
__attribute__((noinline, cold)) static void hd_where(uintptr_t ret, HdWhere *w) {
  memset(w, 0, sizeof *w);
  w->off = ret - 1;
}
#endif

/* Return addresses, one line per caller, up to the program's main, under a
 * title line if there is one (and something to print). */
__attribute__((noinline, cold)) static void hd_print_frames(const char *title,
                                                            const uintptr_t *bt) {
  if (!bt || !bt[0])
    return;
  if (title)
    fprintf(stderr, "p3:   %s\n", title);
  int top = 1; /* still in the runtime's own routines (named, as far as known) */
  for (int i = 0; i < HD_FRAMES && bt[i]; ++i) {
    HdWhere w;
    hd_where(bt[i], &w);
    /* (the underscores a platform puts before a name do not count) */
    const char *nm = w.name;
    while (nm && *nm == '_')
      ++nm;
    if (top && nm &&
        (strncmp(nm, "hd_", 3) == 0 || strncmp(nm, "pas_", 4) == 0 ||
         strcmp(nm, "new_block") == 0 || strcmp(nm, "move_block") == 0 ||
         strcmp(nm, "block_free") == 0 || strcmp(nm, "alloc_track") == 0 ||
         strcmp(nm, "alloc_untrack") == 0))
      continue;
    top = 0;
    if (w.name)
      fprintf(stderr, "p3:     at %s+0x%" PRIxPTR " (%s+0x%" PRIxPTR ")\n",
              w.name, w.off, w.mod ? w.mod : "?", w.modoff);
    else
      fprintf(stderr, "p3:     at %s+0x%" PRIxPTR "\n", w.mod ? w.mod : "?", w.off);
    if (w.is_main)
      break;
  }
}

/* Where a block was allocated and (if it was) freed: bt holds both. */
__attribute__((noinline, cold)) static void hd_print_block_sites(
    uint64_t id, const uintptr_t *bt, const char *verb) {
  char title[64];
  snprintf(title, sizeof title, "block #%" PRIu64 " %s allocated at", id, verb);
  hd_print_frames(title, bt);
  snprintf(title, sizeof title, "block #%" PRIu64 " %s freed at", id, verb);
  hd_print_frames(title, bt + HD_FRAMES);
}

/* ScanMemoryPoolForCorruptions (debug mode): every live block's guard bytes and
 * every freed block still in the queue are checked now, not when the block is
 * freed or leaves the queue: the first one that was written past its end, or
 * into, is a runtime error naming it (and its sites). */
void __pas_hd_scan(void) {
  if (!__pas_heap_debug)
    return;
  char msg[160];
  uintptr_t sites[2 * HD_FRAMES];
  uint64_t id = 0;
  int have_sites = 0;
  msg[0] = 0;
  HD_LOCK();
  for (size_t i = 0; i < __pas_hd_cap && !msg[0]; ++i) {
    PasHeapRec *r = &__pas_hd_tab[i];
    const unsigned char *p = (const unsigned char *)r->addr;
    if (r->state == 1 && !hd_intact(p, r->size, HD_GUARD_BYTE, HD_GUARD)) {
      snprintf(msg, sizeof msg, "block #%" PRIu64 " (%zu bytes) was written past its end",
               r->id, r->size);
    } else if (r->state == 2) {
      for (size_t k = (size_t)r->head < r->size ? (size_t)r->head : r->size;
           k < r->size; ++k)
        if (p[k] != HD_POISON_BYTE) {
          snprintf(msg, sizeof msg, "block #%" PRIu64 " was written to after it was freed",
                   r->id);
          break;
        }
    }
    if (msg[0]) {
      id = r->id;
      if (r->bt) {
        memcpy(sites, r->bt, sizeof sites);
        have_sites = 1;
      }
    }
  }
  HD_UNLOCK();
  if (msg[0]) {
    if (have_sites)
      hd_print_block_sites(id, sites, "was");
    __pas_runtime_error(msg);
  }
}

/* At the end of the program: the live blocks, by number (the first 20). */
__attribute__((noinline, cold)) void __pas_hd_list_leaks(void) {
  HD_LOCK();
  size_t n = 0;
  for (size_t i = 0; i < __pas_hd_cap; ++i)
    n += __pas_hd_tab[i].state == 1;
  PasHeapRec *live = n ? (PasHeapRec *)malloc(n * sizeof(PasHeapRec)) : NULL;
  size_t k = 0;
  if (live)
    for (size_t i = 0; i < __pas_hd_cap; ++i)
      if (__pas_hd_tab[i].state == 1 && !exp_has((const void *)__pas_hd_tab[i].addr))
        live[k++] = __pas_hd_tab[i];
  HD_UNLOCK();
  if (!live)
    return;
  qsort(live, k, sizeof(PasHeapRec), hd_cmp_rec);
  for (size_t i = 0; i < k && i < 20; ++i) {
    fprintf(stderr, "p3:   block #%" PRIu64 ": %zu bytes\n", live[i].id,
            live[i].size);
    hd_print_frames(NULL, live[i].bt);
  }
  if (k > 20)
    fprintf(stderr, "p3:   and %zu more\n", k - 20);
  if (!__pas_hd_sites)
    fprintf(stderr, "p3:   (run with P3_HEAP_SITES=1 to see where they were "
                    "allocated)\n");
  free(live);
}

/* A block leaves for the C library, or for the queue of the debugger. */
static void block_free(void *p, const char *what) {
  if (__pas_heap_debug)
    hd_release(p, what, 0);
  else
    free(p);
}

/* RegisterExpectedMemoryLeak: 1 if the block is now marked. Nothing to mark
 * without {$heapstats} (0), for nil, or, in debug mode, for a pointer that is
 * not a live block; without debug mode the pointer is believed to be one. */
int32_t __pas_heap_expect(void *p) {
  if (!p || !__pas_heap_on)
    return 0;
  if (__pas_heap_debug) {
    HD_LOCK();
    PasHeapRec *r = hd_find((uintptr_t)p);
    int live = r && r->state == 1;
    HD_UNLOCK();
    if (!live)
      return 0;
  }
  int64_t n = (int64_t)__pas_heap_memsize(p);
  EXP_LOCK();
  if (exp_add((uintptr_t)p)) {
    __atomic_fetch_add(&__pas_heap_exp_n, 1, __ATOMIC_RELAXED);
    __pas_heap_exp_bytes += n;
  }
  EXP_UNLOCK();
  return 1;
}

/* UnregisterExpectedMemoryLeak: 1 if the block was marked. */
int32_t __pas_heap_unexpect(void *p) {
  if (!p || !__pas_heap_on || !__atomic_load_n(&__pas_heap_exp_n, __ATOMIC_RELAXED))
    return 0;
  return exp_forget(p, (int64_t)__pas_heap_memsize(p));
}

int32_t __pas_alloc_counting = 0;
int64_t __pas_alloc_blocks = 0;
int64_t __pas_alloc_size = 0;

void __pas_alloc_note(int64_t bytes) {
  __atomic_fetch_add(&__pas_alloc_blocks, 1, __ATOMIC_RELAXED);
  __atomic_fetch_add(&__pas_alloc_size, bytes, __ATOMIC_RELAXED);
}

void __pas_alloc_count_start(void) {
  __pas_alloc_blocks = __pas_alloc_size = 0;
  __pas_alloc_counting = 1;
}

void __pas_alloc_count_stop(int64_t *out) {
  __pas_alloc_counting = 0;
  out[0] = __atomic_load_n(&__pas_alloc_blocks, __ATOMIC_RELAXED);
  out[1] = __atomic_load_n(&__pas_alloc_size, __ATOMIC_RELAXED);
}

static void *new_block(int64_t size, int track) {
  /* (Free Pascal takes the size as unsigned, so a negative one is a huge one:
   * an error there, not a block of one byte) */
  if (size < 0)
    __pas_runtime_error("invalid size in 'getmem' or 'new': a negative size");
  size_t n = size > 0 ? (size_t)size : 1;
  PAS_COUNT_ALLOC(n);
  void *p = __pas_heap_debug ? hd_new(n) : calloc(1, n);
  if (!p)
    __pas_runtime_error("out of memory in 'new'");
  heap_gain(p);
  if (track)
    alloc_track(p, n);
  return p;
}

void *__pas_new(int64_t size) { return new_block(size, __pas_alloc_auto); }
void *__pas_new_tracked(int64_t size) { return new_block(size, 1); }
void *__pas_new_untracked(int64_t size) { return new_block(size, 0); }

void __pas_dispose(void *p) {
  if (!p)
    __pas_runtime_error("'dispose' of a nil pointer");
  heap_loss(p);
  alloc_untrack(p);
  block_free(p, "dispose");
}

void __pas_freemem(void *p) {
  if (!p)
    return;
  heap_loss(p);
  alloc_untrack(p);
  block_free(p, "freemem");
}

/* A block keeps its record, or its lack of one, as it moves; track says
 * what a new one (from nil) gets. */
static void *move_block(void *p, int64_t size, int track) {
  if (size < 0)
    __pas_runtime_error("invalid size in 'reallocmem': a negative size");
  if (size == 0) {
    if (p) {
      heap_loss(p);
      alloc_untrack(p);
      block_free(p, "reallocmem");
    }
    return NULL;
  }
  PAS_COUNT_ALLOC(size);
  if (__pas_heap_debug) {
    /* a new block, the contents copied, the old one freed (and queued) */
    size_t old = p ? hd_live_size(p, "reallocmem") : 0;
    void *q = hd_new((size_t)size);
    int expected = 0;
    if (p) {
      memcpy(q, p, old < (size_t)size ? old : (size_t)size);
      expected = heap_loss(p);
      track = alloc_untrack(p);
      hd_release(p, "reallocmem", 0);
    }
    heap_gain(q);
    if (expected)
      __pas_heap_expect(q);
    if (track)
      alloc_track(q, (size_t)size);
    return q;
  }
  /* (before realloc, which may give the old address to another thread) */
  int expected = 0;
  if (p) {
    expected = heap_loss(p);
    track = alloc_untrack(p);
  }
  void *q = realloc(p, (size_t)size);
  if (!q)
    __pas_runtime_error("out of memory in 'reallocmem'");
  heap_gain(q);
  if (expected)
    __pas_heap_expect(q);
  if (track)
    alloc_track(q, (size_t)size);
  return q;
}

void *__pas_realloc(void *p, int64_t size) {
  return move_block(p, size, __pas_alloc_auto);
}
void *__pas_realloc_tracked(void *p, int64_t size) {
  return move_block(p, size, 1);
}
void *__pas_realloc_untracked(void *p, int64_t size) {
  return move_block(p, size, 0);
}
int32_t __pas_ptr_bad_add(const void *p, int64_t delta, int64_t elem_size) {
  if (!p || elem_size <= 0)
    return 1;
  uintptr_t addr = (uintptr_t)p;
  uintptr_t b_start = 0, b_end = 0;
  int ok = alloc_find(addr, delta < 0, &b_start, &b_end);
  if (!ok)
    return 1;
  uint64_t abs_d = delta < 0 ? (uint64_t)(-(delta + 1)) + 1ULL : (uint64_t)delta;
  uint64_t es = (uint64_t)elem_size;
  if (abs_d > (uint64_t)UINTPTR_MAX / es)
    return 1;
  uintptr_t byte_off = (uintptr_t)(abs_d * es);
  uintptr_t target;
  if (delta >= 0) {
    if (addr > UINTPTR_MAX - byte_off)
      return 1;
    target = addr + byte_off;
  } else {
    if (addr < byte_off)
      return 1;
    target = addr - byte_off;
  }
  return (target < b_start || target > b_end) ? 1 : 0;
}

int32_t __pas_ptr_bad_index(const void *p, int64_t index, int64_t elem_size) {
  if (!p || elem_size <= 0)
    return 1;
  uintptr_t addr = (uintptr_t)p;
  uintptr_t b_start = 0, b_end = 0;
  int ok = alloc_find(addr, index < 0, &b_start, &b_end);
  if (!ok)
    return 1;
  uint64_t abs_i = index < 0 ? (uint64_t)(-(index + 1)) + 1ULL : (uint64_t)index;
  uint64_t es = (uint64_t)elem_size;
  if (es > (uint64_t)UINTPTR_MAX || abs_i > (uint64_t)UINTPTR_MAX / es)
    return 1;
  uintptr_t byte_off = (uintptr_t)(abs_i * es);
  uintptr_t target;
  if (index >= 0) {
    if (addr > UINTPTR_MAX - byte_off)
      return 1;
    target = addr + byte_off;
  } else {
    if (addr < byte_off)
      return 1;
    target = addr - byte_off;
  }
  if (target < b_start || target > b_end)
    return 1;
  return ((uintptr_t)es > b_end - target) ? 1 : 0;
}

int32_t __pas_ptr_bad_diff(const void *p, const void *q) {
  if (!p || !q)
    return 1;
  uintptr_t ap = (uintptr_t)p;
  uintptr_t aq = (uintptr_t)q;
  uintptr_t ps = 0, pe = 0, qs = 0, qe = 0;
  int okp = alloc_find(ap, 1, &ps, &pe);
  int okq = okp ? alloc_find(aq, 1, &qs, &qe) : 0;
  /* If one pointer is at the boundary between two adjacent blocks, check the
   * non-prev candidate too if needed. */
  if (okp && okq && ps != qs) {
    uintptr_t ps2 = 0, pe2 = 0, qs2 = 0, qe2 = 0;
    if (alloc_find(ap, 0, &ps2, &pe2) && ps2 == qs) {
      ps = ps2;
    } else if (alloc_find(aq, 0, &qs2, &qe2) && ps == qs2) {
      qs = qs2;
    }
  }
  return (!okp || !okq || ps != qs) ? 1 : 0;
}

/*===- Classes (--mode=objfpc) ---------------------------------------------===*/

void __pas_tobject_destroy(void *link, void *self) {
  (void)link;
  (void)self;
}

/* A VMT is [parent, name, instance size, interface table, depth,
 * ancestors, virtual methods...]. The ancestor display has the VMT of each
 * class of the hierarchy, the root first, so that a type test is
 * depth(obj) >= depth(C) && obj.vmt.ancestors[depth(C)] == C (item 12). */
extern void *const __pas_tobject_vmt[7];
extern void *const __pas_tinterfacedobject_vmt[7];
extern void *const __pas_tsharedobject_vmt[7];
extern void *const __pas_exception_vmt[7];
extern void *const __pas_eexternal_vmt[7];
extern void *const __pas_einterror_vmt[7];
extern void *const __pas_edivbyzero_vmt[7];
extern void *const __pas_eintoverflow_vmt[7];
extern void *const __pas_econverterror_vmt[7];
extern void *const __pas_eassertionfailed_vmt[7];
extern void *const __pas_eoperationcancelled_vmt[7];
extern void *const __pas_iteratorstop_vmt[7];

static void *const tobject_ancestors[1] = {(void *)__pas_tobject_vmt};
static void *const interfacedobject_ancestors[2] = {
    (void *)__pas_tobject_vmt, (void *)__pas_tinterfacedobject_vmt};
static void *const sharedobject_ancestors[2] = {
    (void *)__pas_tobject_vmt, (void *)__pas_tsharedobject_vmt};
static void *const exception_ancestors[2] = {
    (void *)__pas_tobject_vmt, (void *)__pas_exception_vmt};
static void *const eexternal_ancestors[3] = {
    (void *)__pas_tobject_vmt, (void *)__pas_exception_vmt,
    (void *)__pas_eexternal_vmt};
static void *const einterror_ancestors[4] = {
    (void *)__pas_tobject_vmt, (void *)__pas_exception_vmt,
    (void *)__pas_eexternal_vmt, (void *)__pas_einterror_vmt};
static void *const edivbyzero_ancestors[5] = {
    (void *)__pas_tobject_vmt, (void *)__pas_exception_vmt,
    (void *)__pas_eexternal_vmt, (void *)__pas_einterror_vmt,
    (void *)__pas_edivbyzero_vmt};
static void *const eintoverflow_ancestors[5] = {
    (void *)__pas_tobject_vmt, (void *)__pas_exception_vmt,
    (void *)__pas_eexternal_vmt, (void *)__pas_einterror_vmt,
    (void *)__pas_eintoverflow_vmt};
static void *const econverterror_ancestors[3] = {
    (void *)__pas_tobject_vmt, (void *)__pas_exception_vmt,
    (void *)__pas_econverterror_vmt};
static void *const eassertionfailed_ancestors[3] = {
    (void *)__pas_tobject_vmt, (void *)__pas_exception_vmt,
    (void *)__pas_eassertionfailed_vmt};
static void *const eoperationcancelled_ancestors[3] = {
    (void *)__pas_tobject_vmt, (void *)__pas_exception_vmt,
    (void *)__pas_eoperationcancelled_vmt};
static void *const iteratorstop_ancestors[2] = {
    (void *)__pas_tobject_vmt, (void *)__pas_iteratorstop_vmt};

void *const __pas_tobject_vmt[7] = {
    NULL, (void *)"\007TObject", (void *)(uintptr_t)(2 * sizeof(void *)), NULL,
    (void *)(uintptr_t)0, (void *)tobject_ancestors,
    (void *)(uintptr_t)__pas_tobject_destroy};

/* TInterfacedObject: TObject (the VMT pointer and the owner word), then
 * FRefCount; implements IUnknown. */
struct PasInterfacedObject {
  void *const *vmt;
  void *owner;
  int32_t refcount;
};
const unsigned char __pas_iunknown_iid[] = "\010IUnknown";
static void *const iunknown_methods[1] = {NULL};
static void *const interfaced_intfs[4] = {
    (void *)(uintptr_t)1, NULL, (void *)__pas_iunknown_iid,
    (void *)iunknown_methods};
void *const __pas_tinterfacedobject_vmt[7] = {
    (void *)__pas_tobject_vmt, (void *)"\021TInterfacedObject",
    (void *)(uintptr_t)sizeof(struct PasInterfacedObject),
    (void *)interfaced_intfs, (void *)(uintptr_t)1,
    (void *)interfacedobject_ancestors,
    (void *)(uintptr_t)__pas_tobject_destroy};

/* TSharedObject = class(TObject) (objfpc): the root of the thread-safe
 * classes, which `shared` variables hold. */
void *const __pas_tsharedobject_vmt[7] = {
    (void *)__pas_tobject_vmt, (void *)"\015TSharedObject",
    (void *)(uintptr_t)(2 * sizeof(void *)), NULL, (void *)(uintptr_t)1,
    (void *)sharedobject_ancestors,
    (void *)(uintptr_t)__pas_tobject_destroy};

static int32_t *refcount_of(void *obj) {
  return &((struct PasInterfacedObject *)obj)->refcount;
}

/* {$heapstats debug}: a freed object is not touched through an interface
 * (its count would be poison), whatever is done with it. */
static inline void intf_not_freed(const void *obj) {
  if (__builtin_expect(__pas_heap_debug, 0) &&
      *(void *const *)obj == (void *)__pas_freed_vmt)
    __pas_runtime_error("an interface of an object that was freed was used");
}

void __pas_intf_addref(void *obj) {
  if (obj) {
    intf_not_freed(obj);
    PAS_RC_INC(refcount_of(obj));
  }
}

void __pas_intf_release(void *obj) {
  if (obj)
    intf_not_freed(obj);
  if (obj && PAS_RC_DEC(refcount_of(obj)) == 0)
    __pas_free_object(obj);
}

void __pas_intf_assign(PasIntf *dst, void *obj, void *methods) {
  __pas_intf_addref(obj);
  void *old = dst->obj;
  dst->obj = obj;
  dst->methods = methods;
  __pas_intf_release(old);
}

void __pas_intf_clear(PasIntf *p) {
  void *old = p->obj;
  p->obj = NULL;
  p->methods = NULL;
  __pas_intf_release(old);
}

typedef struct PasFrameHeader {
  int64_t refcount;
  void (*fini)(void *frame);
} PasFrameHeader;

static PasFrameHeader *frame_header(void *frame) {
  return (PasFrameHeader *)frame - 1;
}

void *__pas_frame_new(int64_t size, void (*fini)(void *frame)) {
  PAS_COUNT_ALLOC(size);
  PasFrameHeader *h = calloc(1, sizeof(PasFrameHeader) + (size_t)size);
  if (!h)
    __pas_runtime_error("out of memory");
  h->refcount = 1;
  h->fini = fini;
  return h + 1;
}

void __pas_frame_addref(void *frame) {
  if (frame)
    PAS_RC_INC(&frame_header(frame)->refcount);
}

void __pas_frame_release(void *frame) {
  if (!frame)
    return;
  PasFrameHeader *h = frame_header(frame);
  if (PAS_RC_DEC(&h->refcount) == 0) {
    h->fini(frame);
    free(h);
  }
}

void __pas_closure_assign(PasClosure *dst, void *fn, void *frame) {
  __pas_frame_addref(frame);
  void *old = dst->frame;
  dst->fn = fn;
  dst->frame = frame;
  __pas_frame_release(old);
}

void __pas_closure_clear(PasClosure *p) {
  void *old = p->frame;
  p->fn = NULL;
  p->frame = NULL;
  __pas_frame_release(old);
}

void __pas_interfaced_construct(void *obj) { *refcount_of(obj) = 1; }

void __pas_interfaced_constructed(void *obj) {
  PAS_RC_DEC(refcount_of(obj));
}

/* The exception of the cleanup being run by __pas_free_instance (the first
 * one that the destructors of the owned fields' objects raised), which the
 * cleanups reach through __pas_free_exc. A destructor can free other objects,
 * so each free has its own and puts back the previous one. */
_Thread_local PasOwnedExc *__pas_free_exc_top;

PasOwnedExc *__pas_free_exc(void) { return __pas_free_exc_top; }

/* The objects whose owned fields are being freed (a set of pointers, open
 * addressing). A cycle of owned fields reaches one of them again: freeing it twice
 * is a double free, so that is an error. */
_Thread_local struct {
  void **tab;
  size_t cap, n;
} __pas_freeing;

static size_t freeing_slot(void *const *tab, size_t cap, const void *p) {
  size_t i = (size_t)(((uintptr_t)p >> 4) * 0x9E3779B97F4A7C15ull) & (cap - 1);
  while (tab[i] && tab[i] != p)
    i = (i + 1) & (cap - 1);
  return i;
}

static int freeing_has(const void *p) {
  return __pas_freeing.n && __pas_freeing.tab[freeing_slot(__pas_freeing.tab, __pas_freeing.cap, p)];
}

static void freeing_add(void *p) {
  if ((__pas_freeing.n + 1) * 2 > __pas_freeing.cap) {
    size_t cap = __pas_freeing.cap ? __pas_freeing.cap * 2 : 64;
    void **tab = (void **)calloc(cap, sizeof(void *));
    if (!tab)
      __pas_runtime_error("out of memory");
    for (size_t i = 0; i < __pas_freeing.cap; ++i)
      if (__pas_freeing.tab[i])
        tab[freeing_slot(tab, cap, __pas_freeing.tab[i])] = __pas_freeing.tab[i];
    free(__pas_freeing.tab);
    __pas_freeing.tab = tab;
    __pas_freeing.cap = cap;
  }
  __pas_freeing.tab[freeing_slot(__pas_freeing.tab, __pas_freeing.cap, p)] = p;
  ++__pas_freeing.n;
}

static void freeing_remove(const void *p) {
  size_t mask = __pas_freeing.cap - 1, i = freeing_slot(__pas_freeing.tab, __pas_freeing.cap, p);
  if (!__pas_freeing.tab[i])
    return;
  __pas_freeing.tab[i] = NULL;
  --__pas_freeing.n;
  /* move the entries after it back (no tombstones) */
  for (size_t j = (i + 1) & mask; __pas_freeing.tab[j]; j = (j + 1) & mask) {
    void *q = __pas_freeing.tab[j];
    __pas_freeing.tab[j] = NULL;
    __pas_freeing.tab[freeing_slot(__pas_freeing.tab, __pas_freeing.cap, q)] = q;
  }
}

void __pas_free_instance(void *obj) {
  PasOwnedExc exc = {NULL, NULL, NULL};
  PasOwnedExc *outer = __pas_free_exc_top;
  __pas_free_exc_top = &exc;
  int tracked = 0;
  for (void *const *vmt = *(void *const *const *)obj; vmt;
       vmt = (void *const *)vmt[0]) {
    void *const *intfs = (void *const *)vmt[3];
    if (intfs && intfs[1]) {
      if (!tracked) { /* (an object with no cleanup cannot be in a cycle) */
        freeing_add(obj);
        tracked = 1;
      }
      ((void (*)(void *))intfs[1])(obj);
    }
  }
  if (tracked)
    freeing_remove(obj);
  __pas_free_exc_top = outer;
  heap_loss(obj);
  alloc_untrack(obj);
  if (__pas_heap_debug) {
    /* the object keeps a VMT that says it is gone */
    *(void **)obj = (void *)__pas_freed_vmt;
    hd_release(obj, "Free", sizeof(void *));
  } else {
    free(obj);
  }
  __pas_owned_done(&exc, 0); /* raises what an owned field's destructor raised */
}

void *__pas_intf_lookup(const void *obj, const void *iid) {
  if (!obj)
    return NULL;
  void *const *table = (void *const *)(*(void *const *const *)obj)[3];
  if (!table)
    return NULL;
  uintptr_t n = (uintptr_t)table[0];
  for (uintptr_t i = 0; i < n; ++i)
    if (table[2 + 2 * i] == iid)
      return table[3 + 2 * i];
  return NULL;
}

void *__pas_intf_as(const void *obj, const void *iid, const char *msg) {
  void *t = __pas_intf_lookup(obj, iid);
  if (obj && !t)
    __pas_runtime_error(msg);
  return t;
}

int32_t __pas_class_inherits(const void *cls, const void *vmt) {
  if (!cls || !vmt)
    return 0;
  const void *const *c = (const void *const *)cls;
  uintptr_t depth = (uintptr_t)c[4];
  uintptr_t target = (uintptr_t)((const void *const *)vmt)[4];
  if (depth < target)
    return 0;
  return ((const void *const *)c[5])[target] == vmt;
}

int32_t __pas_class_is(const void *obj, const void *vmt) {
  return obj && __pas_class_inherits(*(void *const *)obj, vmt);
}

void *__pas_class_as(void *obj, const void *vmt, const char *msg) {
  if (obj && !__pas_class_is(obj, vmt))
    __pas_runtime_error(msg);
  return obj;
}

void __pas_abstract_error(void) {
  __pas_runtime_error("call of an abstract method");
}

/*===- Exceptions (--mode=objfpc) ------------------------------------------===
 *
 * Every try statement (and every exception handler while it runs) has a
 * PasExcFrame in its routine's stack frame, linked into a stack whose top
 * is `__pas_exc_top`. The compiled code pushes the frame, calls _setjmp on its
 * buffer and pops it when the protected statements end. A raise pops the
 * top frame, stores the exception in it and _longjmps there.
 */

_Static_assert(offsetof(PasExcFrame, buf) == 4 * sizeof(void *),
               "the compiler addresses the jmp_buf at this offset");
_Static_assert(sizeof(jmp_buf) <= sizeof(((PasExcFrame *)0)->buf),
               "PasExcFrame.buf is too small for this C library's jmp_buf");

/* Each thread (and each task, which saves and restores it) has its own. */
_Thread_local PasExcFrame *__pas_exc_top;

/* An Exception instance: the VMT pointer, the owner word, then Message (a
 * short string). */
struct PasExceptionObject {
  void *const *vmt;
  void *owner;
  unsigned char message[256];
};

#define EXCEPTION_VMT(name, parent, text, depth, ancestors)                    \
  void *const name[7] = {(void *)(parent), (void *)(text),                     \
                         (void *)(uintptr_t)sizeof(struct PasExceptionObject), \
                         NULL, (void *)(uintptr_t)(depth),                     \
                         (void *)(ancestors),                                  \
                         (void *)(uintptr_t)__pas_tobject_destroy}
EXCEPTION_VMT(__pas_exception_vmt, __pas_tobject_vmt, "\011Exception", 1,
              exception_ancestors);
EXCEPTION_VMT(__pas_eexternal_vmt, __pas_exception_vmt, "\011EExternal", 2,
              eexternal_ancestors);
EXCEPTION_VMT(__pas_einterror_vmt, __pas_eexternal_vmt, "\011EIntError", 3,
              einterror_ancestors);
EXCEPTION_VMT(__pas_edivbyzero_vmt, __pas_einterror_vmt, "\012EDivByZero", 4,
              edivbyzero_ancestors);
EXCEPTION_VMT(__pas_eintoverflow_vmt, __pas_einterror_vmt, "\014EIntOverflow", 4,
              eintoverflow_ancestors);
EXCEPTION_VMT(__pas_eassertionfailed_vmt, __pas_exception_vmt,
              "\020EAssertionFailed", 2, eassertionfailed_ancestors);
EXCEPTION_VMT(__pas_econverterror_vmt, __pas_exception_vmt, "\015EConvertError", 2,
              econverterror_ancestors);
EXCEPTION_VMT(__pas_eoperationcancelled_vmt, __pas_exception_vmt,
              "\023EOperationCancelled", 2, eoperationcancelled_ancestors);
/* An iterator's yield when it is being stopped (its last reference gone):
 * a TObject, not an Exception, so `on E: Exception` does not catch it. */
EXCEPTION_VMT(__pas_iteratorstop_vmt, __pas_tobject_vmt, "\015EIteratorStop", 1,
              iteratorstop_ancestors);

void __pas_exc_push(PasExcFrame *f) {
  f->prev = __pas_exc_top;
  __pas_exc_top = f;
}

void __pas_exc_pop(PasExcFrame *f) { __pas_exc_top = f->prev; }

/* "Runtime error: unhandled exception <class> at <where>[: <message>]";
 * at $<address> (16 hexadecimal digits, as Free Pascal) for raise ... at. */
static void unhandled(void *obj, const char *where, void *address) {
  const unsigned char *name = (*(const unsigned char *const *const *)obj)[1];
  char msg[700];
  int n = snprintf(msg, sizeof msg, "unhandled exception %.*s", name[0],
                   (const char *)name + 1);
  if (where && *where)
    n += snprintf(msg + n, sizeof msg - (size_t)n, " at %s", where);
  else if (!where)
    n += snprintf(msg + n, sizeof msg - (size_t)n, " at $%016llX",
                  (unsigned long long)(uintptr_t)address);
  if (__pas_class_is(obj, __pas_exception_vmt)) {
    const unsigned char *text = (const unsigned char *)obj + offsetof(struct PasExceptionObject, message);
    snprintf(msg + n, sizeof msg - (size_t)n, ": %.*s", text[0],
             (const char *)text + 1);
  }
  __pas_runtime_error(msg);
}

static void raise_to_frame(void *obj, const char *where, void *address)
    __attribute__((noreturn));

void __pas_raise(void *obj, const char *where) {
  raise_to_frame(obj, where, __builtin_return_address(0));
}

void __pas_raise_at(void *obj, const char *where, void *address) {
  if (!obj)
    raise_to_frame(obj, where, address); /* reported at the raise */
  raise_to_frame(obj, NULL, address);
}

static void raise_to_frame(void *obj, const char *where, void *address) {
  if (!obj) {
    char msg[300];
    snprintf(msg, sizeof msg, "'raise' of a nil object%s%s",
             where && *where ? " at " : "", where ? where : "");
    __pas_runtime_error(msg);
  }
  PasExcFrame *f = __pas_exc_top;
  if (!f)
    unhandled(obj, where, address);
  __pas_exc_top = f->prev;
  f->object = obj;
  f->where = where;
  f->address = address;
  rt_longjmp(*(jmp_buf *)(void *)f->buf, 1);
}

void __pas_reraise(PasExcFrame *f) {
  raise_to_frame(f->object, f->where, f->address);
}

void __pas_raise_divzero(const char *where) {
  static const char text[] = "Division by zero";
  struct PasExceptionObject *e = __pas_new(sizeof *e);
  e->vmt = __pas_edivbyzero_vmt;
  e->message[0] = sizeof text - 1;
  memcpy(e->message + 1, text, sizeof text - 1);
  raise_to_frame(e, where, __builtin_return_address(0));
}

/* A new exception of class vmt (Exception's layout) with message text,
 * raised by the runtime. */
void __pas_raise_message(void *const *vmt, const char *text) {
  struct PasExceptionObject *e = __pas_new(sizeof *e);
  size_t n = strlen(text);
  if (n > 255)
    n = 255;
  e->vmt = vmt;
  e->message[0] = (unsigned char)n;
  memcpy(e->message + 1, text, n);
  raise_to_frame(e, "", __builtin_return_address(0));
}

/* The text of a failed Assert, as Free Pascal writes it: the message (or
 * "Assertion failed") and the file's name and line, from where
 * ("file:line:column"). */
static size_t assert_text(char *out, size_t size, const char *msg,
                          const char *where) {
  const char *end = where + strlen(where);
  const char *column = end, *line, *name;
  while (column > where && column[-1] != ':')
    column--;
  line = column > where ? column - 1 : where;
  while (line > where && line[-1] != ':')
    line--;
  name = line > where ? line - 1 : where;
  while (name > where && name[-1] != '/' && name[-1] != '\\')
    name--;
  int length = msg ? __pas_astr_length(msg) : 0;
  int n = snprintf(out, size, "%.*s (%.*s, line %.*s)",
                   length ? length : 16, length ? msg : "Assertion failed",
                   (int)(line > name ? line - 1 - name : 0), name,
                   (int)(column > line ? column - 1 - line : 0), line);
  return n < 0 ? 0 : (size_t)n < size ? (size_t)n : size - 1;
}

void __pas_assert_failed(const char *msg, const char *where) {
  char text[600];
  assert_text(text, sizeof text, msg, where);
  fflush(stdout);
  fprintf(stderr, "Runtime error: %s\n", text);
  exit_error();
}

void __pas_raise_assert(const char *msg, const char *where) {
  char text[256];
  size_t n = assert_text(text, sizeof text, msg, where);
  struct PasExceptionObject *e = __pas_new(sizeof *e);
  e->vmt = __pas_eassertionfailed_vmt;
  e->message[0] = (unsigned char)n;
  memcpy(e->message + 1, text, n);
  raise_to_frame(e, where, __builtin_return_address(0));
}

void __pas_raise_overflow(const char *where) {
  static const char text[] = "Arithmetic overflow";
  struct PasExceptionObject *e = __pas_new(sizeof *e);
  e->vmt = __pas_eintoverflow_vmt;
  e->message[0] = sizeof text - 1;
  memcpy(e->message + 1, text, sizeof text - 1);
  raise_to_frame(e, where, __builtin_return_address(0));
}

void __pas_raise_convert(char *msg, size_t n) {
  struct PasExceptionObject *e = __pas_new(sizeof *e);
  e->vmt = __pas_econverterror_vmt;
  if (n > 255)
    n = 255;
  e->message[0] = (unsigned char)n;
  memcpy(e->message + 1, msg, n);
  free(msg);
  raise_to_frame(e, "", __builtin_return_address(0));
}

void __pas_free_object(void *obj) {
  if (__pas_heap_debug && *(void *const *)obj == (void *)__pas_freed_vmt)
    __pas_runtime_error("'Free' of an object that was already freed");
  if (freeing_has(obj))
    __pas_runtime_error("owned fields form a cycle: an object would be "
                        "freed twice");
  void (*destroy)(void *, void *) =
      (void (*)(void *, void *))(*(void *const *const *)obj)[6];
  destroy(NULL, obj);
  __pas_free_instance(obj);
}

void __pas_reraise_free(PasExcFrame *f, void *obj) {
  if (obj != f->object)
    __pas_free_object(obj);
  __pas_reraise(f);
}

/* The owner word of an object (after its VMT pointer) is non-null while an
 * owned slot holds it. A second owner would free it twice (H8). */
void __pas_owned_set(void **slot, void *obj) {
  void *old = *slot;
  if (obj && obj != old) {
    void **word = (void **)obj + 1;
    if (*word)
      __pas_runtime_error("an object that has an owner cannot be given to a "
                          "second one: 'move' it, or keep a plain reference");
    *word = (void *)1;
  }
  *slot = obj;
  if (old && old != obj) {
    *((void **)old + 1) = NULL;
    __pas_free_object(old);
  }
}

/* `move` took obj out of its owned slot: it has no owner now. */
void __pas_owned_moved(void *obj) {
  if (obj)
    *((void **)obj + 1) = NULL;
}

void __pas_owned_free(void **slot, PasOwnedExc *exc) {
  void *volatile obj = *slot;
  *slot = NULL;
  if (!obj)
    return;
  PasExcFrame f;
  __pas_exc_push(&f);
  if (rt_setjmp(*(jmp_buf *)(void *)f.buf) == 0) {
    __pas_free_object(obj);
    __pas_exc_pop(&f);
    return;
  }
  /* the destructor raised (which popped the frame) */
  if (exc->object) {
    __pas_free_object(f.object);
    return;
  }
  exc->object = f.object;
  exc->where = f.where;
  exc->address = f.address;
}

void __pas_owned_free_array(void **slots, int64_t n, PasOwnedExc *exc) {
  for (int64_t i = n - 1; i >= 0; --i)
    __pas_owned_free(&slots[i], exc);
}

void __pas_owned_done(PasOwnedExc *exc, int32_t raised) {
  if (!exc->object)
    return;
  if (raised) {
    __pas_free_object(exc->object);
    return;
  }
  raise_to_frame(exc->object, exc->where, exc->address);
}

/*===- Program (Turbo/FPC) --------------------------------------------------===*/

void __pas_halt(int32_t code) {
  IO_GUARD();
  __pas_fini();
  exit(code);
}

int32_t __pas_paramcount(void) { return __pas_prog_argc > 0 ? __pas_prog_argc - 1 : 0; }

void __pas_paramstr(unsigned char *dst, int32_t index) {
  const char *s = index >= 0 && index < __pas_prog_argc ? __pas_prog_argv[index] : "";
  size_t n = strlen(s);
  if (n > 255)
    n = 255;
  dst[0] = (unsigned char)n;
  memcpy(dst + 1, s, n);
}

/*===- Short strings --------------------------------------------------------===*/

void __pas_str_assign(unsigned char *dst, int32_t maxlen, const unsigned char *src) {
  int32_t n = src[0] < maxlen ? src[0] : maxlen;
  memmove(dst + 1, src + 1, (size_t)n); /* src may overlap dst */
  dst[0] = (unsigned char)n;
}

void __pas_str_concat(unsigned char *dst, const unsigned char *a, const unsigned char *b) {
  unsigned char tmp[256];
  int32_t na = a[0], nb = b[0];
  if (na + nb > 255)
    nb = 255 - na;
  memcpy(tmp + 1, a + 1, (size_t)na);
  memcpy(tmp + 1 + na, b + 1, (size_t)nb);
  tmp[0] = (unsigned char)(na + nb);
  memcpy(dst, tmp, (size_t)tmp[0] + 1);
}

int32_t __pas_str_compare(const unsigned char *a, const unsigned char *b) {
  int32_t n = a[0] < b[0] ? a[0] : b[0];
  int c = memcmp(a + 1, b + 1, (size_t)n);
  if (c)
    return c < 0 ? -1 : 1;
  return a[0] < b[0] ? -1 : a[0] > b[0];
}

void __pas_str_copy(unsigned char *dst, const unsigned char *s, int32_t index,
                    int32_t count) {
  /* Turbo semantics: out-of-range positions yield what is available. */
  if (index < 1)
    index = 1;
  if (count < 0 || index > s[0])
    count = 0;
  else if (count > s[0] - index + 1)
    count = s[0] - index + 1;
  memmove(dst + 1, s + index, (size_t)count);
  dst[0] = (unsigned char)count;
}

int32_t __pas_str_pos(const unsigned char *sub, const unsigned char *s) {
  if (sub[0] == 0)
    return 0;
  for (int32_t i = 1; i + sub[0] - 1 <= s[0]; ++i)
    if (memcmp(s + i, sub + 1, sub[0]) == 0)
      return i;
  return 0;
}

void __pas_str_append(unsigned char *s, int32_t maxlen, const unsigned char *src) {
  int32_t n = s[0], m = src[0];
  if (m > maxlen - n)
    m = maxlen > n ? maxlen - n : 0;
  memmove(s + 1 + n, src + 1, (size_t)m); /* src may be s */
  s[0] = (unsigned char)(n + m);
}

void __pas_str_delete(unsigned char *s, int32_t index, int32_t count) {
  if (index < 1 || index > s[0] || count <= 0)
    return;
  if (count > s[0] - index + 1)
    count = s[0] - index + 1;
  memmove(s + index, s + index + count, (size_t)(s[0] - index - count + 1));
  s[0] = (unsigned char)(s[0] - count);
}

void __pas_str_insert(const unsigned char *src, unsigned char *s, int32_t maxlen,
                      int32_t index) {
  unsigned char tmp[512];
  if (index < 1)
    index = 1;
  if (index > s[0] + 1)
    index = s[0] + 1;
  int32_t head = index - 1, tail = s[0] - head;
  memcpy(tmp, s + 1, (size_t)head);
  memcpy(tmp + head, src + 1, src[0]);
  memcpy(tmp + head + src[0], s + index, (size_t)tail);
  int32_t n = head + src[0] + tail;
  if (n > maxlen)
    n = maxlen;
  memcpy(s + 1, tmp, (size_t)n);
  s[0] = (unsigned char)n;
}

void __pas_write_pstr(PasFile *f, const unsigned char *s, int32_t width) {
  __pas_write_str(f, (const char *)s + 1, s[0], width);
}

/* write(f, p) of a pchar: the characters up to the NUL; nothing for nil,
 * not even the padding of a field width (as in Free Pascal). */
void __pas_write_cstr(PasFile *f, const char *s, int32_t width) {
  if (s)
    __pas_write_str(f, s, (int64_t)strlen(s), width);
}

void __pas_write_astr(PasFile *f, const char *s, int32_t width) {
  __pas_write_str(f, s ? s : "", __pas_astr_length(s), width);
}

/* The rest of the line into *dst, an ansistring variable. */
void __pas_read_astr(PasFile *f, char **dst) {
  IO_GUARD();
  need_inspect(f);
  size_t n = 0, cap = 256;
  char *buf = malloc(cap + 1);
  if (!buf)
    __pas_runtime_error("out of memory in a string");
  for (;;) {
    int c = peek(f);
    if (c < 0 || f->eoln)
      break;
    if (n == cap) {
      char *bigger = realloc(buf, (cap *= 2) + 1);
      if (!bigger)
        __pas_runtime_error("out of memory in a string");
      buf = bigger;
    }
    buf[n++] = (char)c;
    advance(f);
  }
  buf[n] = '\0';
  __pas_astr_clear(dst);
  *dst = __pas_astr_from_cstr(buf);
  free(buf);
}

void __pas_read_str(PasFile *f, unsigned char *dst, int32_t maxlen) {
  IO_GUARD();
  need_inspect(f);
  int32_t n = 0;
  for (;;) {
    int c = peek(f);
    if (c < 0 || f->eoln)
      break;
    if (n < maxlen)
      dst[1 + n++] = (unsigned char)c;
    advance(f);
  }
  dst[0] = (unsigned char)n;
}
