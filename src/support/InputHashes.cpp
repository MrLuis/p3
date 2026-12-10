// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- InputHashes.cpp - what an analysis read, as hashes -----------------===//
//
// The language server keeps an analysis while what it read is unchanged: the
// contents of its files, and the names of the Pascal sources in the
// directories it searched. It sits in the library with the other code the
// self-hosted compiler links, and depends on nothing of p3 or LLVM.
//
//===----------------------------------------------------------------------===//

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <system_error>
#include <vector>

namespace fs = std::filesystem;

extern "C" {

/// FNV-1a.
uint64_t p3_hash_bytes(const char *Data, int64_t Size) {
  uint64_t H = 14695981039346656037ULL;
  for (int64_t I = 0; I < Size; ++I)
    H = (H ^ static_cast<unsigned char>(Data[I])) * 1099511628211ULL;
  return H;
}

/// The hash of the file's bytes, which is what both compilers read (carriage
/// returns included); 0 if it cannot be read.
uint64_t p3_hash_file(const char *Path) {
  std::error_code EC;
  if (!fs::is_regular_file(Path, EC))
    return 0;
  std::ifstream In(Path, std::ios::binary);
  if (!In)
    return 0;
  std::string Data((std::istreambuf_iterator<char>(In)),
                   std::istreambuf_iterator<char>());
  return p3_hash_bytes(Data.data(), static_cast<int64_t>(Data.size()));
}

/// The hash of the names of the sources in directory Path ("": the current
/// one): a unit or include file that appears can change what is found.
uint64_t p3_hash_dir(const char *Path) {
  std::vector<std::string> Names;
  std::error_code EC;
  for (fs::directory_iterator I(*Path ? Path : ".", EC), E; !EC && I != E;
       I.increment(EC)) {
    std::string Name = I->path().filename().string();
    std::string Ext = I->path().extension().string();
    std::transform(Ext.begin(), Ext.end(), Ext.begin(),
                   [](unsigned char C) { return std::tolower(C); });
    if (Ext == ".pas" || Ext == ".pp" || Ext == ".inc" || Name == "p3.json")
      Names.push_back(Name);
  }
  std::sort(Names.begin(), Names.end());
  std::string All;
  for (const std::string &N : Names)
    All += N + '\n';
  return p3_hash_bytes(All.data(), static_cast<int64_t>(All.size()));
}

} // extern "C"
