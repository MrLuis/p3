// The C side of ../external-signatures.pas.
#include <stdarg.h>
#include <stdint.h>

typedef struct {
  int64_t a, b, c;
} Big;

// V as the caller extended it to 32 bits
int64_t sig_pick(int Which, int32_t V) { return Which * 1000000 + (int64_t)V; }

static int64_t Seen;
void sig_note(void *P) { Seen = P ? *(int64_t *)P : -1; }
int64_t sig_seen(void) { return Seen; }

Big sig_big(void) {
  Big R = {1, 2, 3};
  return R;
}

int64_t sig_sum(int N, ...) {
  va_list A;
  int64_t S = 0;
  va_start(A, N);
  while (N--)
    S += va_arg(A, int64_t);
  va_end(A);
  return S;
}
