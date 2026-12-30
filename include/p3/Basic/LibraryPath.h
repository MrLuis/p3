// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// The files of the unit library, told by their path. Keep in step with
// isLibraryPath in selfhost/pcdiag.pas.
//
#ifndef P3_BASIC_LIBRARYPATH_H
#define P3_BASIC_LIBRARYPATH_H

#include "llvm/ADT/StringRef.h"

#include <algorithm>
#include <string>

namespace p3 {

/// Whether Path is a file of the unit library (lib/pascal), whose code is not
/// the user's: no warnings or reports about it. On Windows its path has both
/// kinds of slash.
inline bool isLibraryPath(llvm::StringRef Path) {
  std::string P = Path.str();
  std::replace(P.begin(), P.end(), '\\', '/');
  return P.find("/lib/pascal/") != std::string::npos;
}

} // namespace p3

#endif
