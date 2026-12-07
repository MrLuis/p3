// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- ListSources.cpp - the sources of a directory, for p3 fmt -----------===//
//
// p3_list_sources: the Pascal source files (.pas .pp .p .lpr .dpr) of a
// directory and below it, not in hidden directories, for the self-hosted
// compiler's p3 fmt (selfhost/pcsys.pas). It sits in the library with the
// other code the self-hosted compiler links, and depends on nothing of p3 or
// LLVM.
//
//===----------------------------------------------------------------------===//

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <string>
#include <system_error>
#include <vector>

namespace fs = std::filesystem;

namespace {
bool sourceExtension(std::string E) {
  std::transform(E.begin(), E.end(), E.begin(),
                 [](unsigned char C) { return std::tolower(C); });
  return E == ".pas" || E == ".pp" || E == ".p" || E == ".lpr" || E == ".dpr";
}
} // namespace

extern "C" {

/// The source files of Dir and below, sorted, a '\n' after each. Writes at
/// most Size bytes into Buf and returns the length of the whole list, or -1
/// if Dir cannot be read.
int64_t p3_list_sources(const char *Dir, char *Buf, int64_t Size) {
  std::error_code EC;
  fs::recursive_directory_iterator It(Dir, EC), End;
  if (EC)
    return -1;
  std::vector<std::string> Files;
  for (; It != End; It.increment(EC)) {
    if (EC)
      return -1;
    const fs::path &P = It->path();
    std::string Name = P.filename().string();
    std::error_code SE;
    bool IsDir = It->is_directory(SE);
    if (IsDir) {
      if (!Name.empty() && Name[0] == '.' && Name != "." && Name != "..")
        It.disable_recursion_pending();
      continue;
    }
    if (!SE && sourceExtension(P.extension().string()))
      Files.push_back(P.string());
  }
  std::sort(Files.begin(), Files.end());
  std::string All;
  for (const std::string &F : Files)
    All += F + "\n";
  std::memcpy(Buf, All.data(),
              std::min<size_t>(All.size(), static_cast<size_t>(Size)));
  return static_cast<int64_t>(All.size());
}

/// The .pas and .pp files directly in Dir (not below it), their file names,
/// sorted, a '\n' after each; as p3_list_sources otherwise (the language
/// server's `uses` completion).
int64_t p3_list_units(const char *Dir, char *Buf, int64_t Size) {
  std::error_code EC;
  fs::directory_iterator It(Dir, EC), End;
  if (EC)
    return -1;
  std::vector<std::string> Files;
  for (; It != End; It.increment(EC)) {
    if (EC)
      return -1;
    std::error_code SE;
    if (It->is_directory(SE) || SE)
      continue;
    std::string E = It->path().extension().string();
    std::transform(E.begin(), E.end(), E.begin(),
                   [](unsigned char C) { return std::tolower(C); });
    if (E == ".pas" || E == ".pp")
      Files.push_back(It->path().filename().string());
  }
  std::sort(Files.begin(), Files.end());
  std::string All;
  for (const std::string &F : Files)
    All += F + "\n";
  std::memcpy(Buf, All.data(),
              std::min<size_t>(All.size(), static_cast<size_t>(Size)));
  return static_cast<int64_t>(All.size());
}

} // extern "C"
