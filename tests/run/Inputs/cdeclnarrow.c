// The C side of ../cdecl-narrow.pas.
#include <stdint.h>

// V as the caller extended it to 32 bits
int64_t cn_pick(int Which, int32_t V) { return Which * 1000000 + (int64_t)V; }

// what the callback returns, as it extended it to 32 bits
int64_t cn_small(int16_t (*F)(int), int X) { return F(X); }
int64_t cn_word(uint16_t (*F)(int), int X) { return F(X); }
int64_t cn_short(int8_t (*F)(int), int X) { return F(X); }
int64_t cn_byte(uint8_t (*F)(int), int X) { return F(X); }
