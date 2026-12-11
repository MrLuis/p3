// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
/* p3 test --coverage: a program compiled with --coverage-file registers its
 * table of source lines before main, and each line sets its flag when it
 * runs; at exit the table is appended to the file, one line per entry:
 * hit, line, the routine's line, routine and source file, with tabs. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

struct pas_cov_entry {
  const char *file;
  const char *routine;
  int32_t routine_line;
  int32_t line;
  uint8_t *hit;
};

static const struct pas_cov_entry *cov_entries;
static int32_t cov_count;
static const char *cov_path;

static void cov_write(void) {
  FILE *f = fopen(cov_path, "ab");
  if (!f)
    return;
  for (int32_t i = 0; i < cov_count; i++) {
    const struct pas_cov_entry *e = &cov_entries[i];
    fprintf(f, "%d\t%d\t%d\t%s\t%s\n", *e->hit != 0, (int)e->line,
            (int)e->routine_line, e->routine, e->file);
  }
  fclose(f);
}

void __pas_cov_register(const struct pas_cov_entry *entries, int32_t count,
                        const char *path) {
  cov_entries = entries;
  cov_count = count;
  cov_path = path;
  atexit(cov_write);
}
