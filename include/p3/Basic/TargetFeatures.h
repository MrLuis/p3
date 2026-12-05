//===- TargetFeatures.h - the features [Target('...')] can name -----------===//
//
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
///
/// The instruction set extensions a routine can ask for with the attribute
/// [Target('avx2')] (the names of LLVM's -mattr, which are also the ones of
/// the cpu unit). Each belongs to a processor family: a feature of another
/// family than the program's target is ignored, so that one source builds
/// everywhere.
///
//===----------------------------------------------------------------------===//

#ifndef P3_BASIC_TARGETFEATURES_H
#define P3_BASIC_TARGETFEATURES_H

#include "llvm/ADT/StringRef.h"
#include "llvm/TargetParser/Triple.h"

namespace p3 {

struct TargetFeature {
  const char *Name;
  bool X86; ///< else AArch64
};

inline const TargetFeature *findTargetFeature(llvm::StringRef Name) {
  static const TargetFeature Table[] = {
      {"sse4.1", true},   {"sse4.2", true},   {"ssse3", true},
      {"popcnt", true},   {"lzcnt", true},    {"bmi", true},
      {"bmi2", true},     {"pclmul", true},   {"f16c", true},
      {"fma", true},      {"avx", true},      {"avx2", true},
      {"avx512f", true},  {"avx512bw", true}, {"avx512vl", true},
      {"avx512dq", true}, {"avx512cd", true}, {"neon", false},
      {"aes", false},     {"sha2", false},    {"crc", false},
      {"lse", false},     {"dotprod", false}, {"fullfp16", false},
      {"sve", false},     {"sve2", false},    {"sme", false},
      {"sme2", false},    {"sme-f64f64", false}, {"sme-i16i64", false},
  };
  for (const TargetFeature &F : Table)
    if (Name == F.Name)
      return &F;
  return nullptr;
}

/// Whether F applies to code for T.
inline bool targetFeatureApplies(const TargetFeature &F,
                                 const llvm::Triple &T) {
  return F.X86 ? T.isX86() : T.isAArch64();
}

} // namespace p3

#endif
