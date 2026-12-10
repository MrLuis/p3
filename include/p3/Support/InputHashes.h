// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- InputHashes.h - What an analysis read, as hashes ---------*- C++ -*-===//
#ifndef P3_SUPPORT_INPUTHASHES_H
#define P3_SUPPORT_INPUTHASHES_H

#include <cstdint>

extern "C" {
/// See src/support/InputHashes.cpp.
uint64_t p3_hash_bytes(const char *Data, int64_t Size);
uint64_t p3_hash_file(const char *Path);
uint64_t p3_hash_dir(const char *Path);
}

#endif // P3_SUPPORT_INPUTHASHES_H
