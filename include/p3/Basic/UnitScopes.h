// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// Delphi's unit scope names: System.SysUtils and Winapi.Windows are the units
// p3 (as Free Pascal) calls SysUtils and Windows. Keep in step with
// isUnitScope and withoutUnitScope in selfhost/pcutil.pas.
//
#ifndef P3_BASIC_UNITSCOPES_H
#define P3_BASIC_UNITSCOPES_H

#include "llvm/ADT/StringRef.h"

namespace p3 {

/// Is Low (in lower case) a scope that units are named without?
inline bool isUnitScope(llvm::StringRef Low) {
  return Low == "system" || Low == "winapi";
}

/// The unit that a name in a uses clause (in lower case) stands for:
/// system.sysutils is sysutils.
inline llvm::StringRef withoutUnitScope(llvm::StringRef Low) {
  auto [Scope, Unit] = Low.split('.');
  return !Unit.empty() && isUnitScope(Scope) ? Unit : Low;
}

} // namespace p3

#endif // P3_BASIC_UNITSCOPES_H
