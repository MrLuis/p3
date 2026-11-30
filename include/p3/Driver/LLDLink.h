// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- LLDLink.h - Link Windows programs with lld inside p3 -------*- C++ -*-===//
//
// The library p3LLD, which both compilers link: the C++ p3 (Linker.cpp) and,
// on Windows, the self-hosted one (src/selfhost/HostSupport.cpp). Without
// P3_EMBED_LLD there is no lld, and mingwLibraries finds nothing.
//
//===----------------------------------------------------------------------===//
#ifndef P3_DRIVER_LLDLINK_H
#define P3_DRIVER_LLDLINK_H

#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/StringRef.h"

#include <string>

namespace p3 {

/// MinGW-w64's libraries, for the lld inside p3: $P3_MINGW_SYSROOT, else
/// <dir of Executable>/../lib/mingw-w64; "" when there are none (no crt2.o)
/// or there is no lld.
std::string mingwLibraries(llvm::StringRef Executable);

/// Links a Windows program with lld, in this process, with MinGW-w64's
/// start files and libraries from Libs. Extra are the -L and -l options.
/// lld's exit status (0: linked).
int linkMinGWWithLLD(llvm::StringRef ObjectFile,
                     llvm::ArrayRef<std::string> UnitObjects,
                     llvm::StringRef RuntimeLib,
                     llvm::ArrayRef<std::string> Extra,
                     llvm::StringRef OutputFile, llvm::StringRef Libs);

} // namespace p3

#endif // P3_DRIVER_LLDLINK_H
