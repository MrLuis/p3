// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Verify.h - p3 verify -----------------------------------------------===//
//
// `p3 verify [options] <file|directory>...`: what a verifier must prove of
// each routine (include/p3/Verify/Verify.h), given to an SMT solver, and the
// answers as a report.
//
//===----------------------------------------------------------------------===//

#ifndef P3_DRIVER_VERIFY_H
#define P3_DRIVER_VERIFY_H

#include "llvm/ADT/ArrayRef.h"

namespace p3 {

/// Runs `p3 verify` with the arguments after the word "verify". Returns the
/// exit status (0; 1 if a check failed, or after an error).
int runVerify(llvm::ArrayRef<const char *> Args);

} // namespace p3

#endif // P3_DRIVER_VERIFY_H
