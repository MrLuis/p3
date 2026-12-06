// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/LSP/Transport.h"

#include "llvm/ADT/StringRef.h"

#include <cstdlib>

using namespace p3::lsp;

bool p3::lsp::readMessage(std::FILE *In, std::string &Body) {
  long Length = -1;
  std::string Line;
  for (;;) {
    Line.clear();
    int C;
    while ((C = std::fgetc(In)) != EOF && C != '\n')
      Line += static_cast<char>(C);
    if (C == EOF)
      return false;
    if (!Line.empty() && Line.back() == '\r')
      Line.pop_back();
    if (Line.empty()) // the blank line ends the header
      break;
    static const char Key[] = "content-length:";
    if (llvm::StringRef(Line).starts_with_insensitive(Key)) {
      char *End = nullptr;
      Length = std::strtol(Line.c_str() + sizeof(Key) - 1, &End, 10);
      if (End == Line.c_str() + sizeof(Key) - 1)
        return false;
    } // (Content-Type and other headers are ignored)
  }
  if (Length < 0 || Length > (1L << 30))
    return false;
  Body.assign(static_cast<size_t>(Length), '\0');
  return Length == 0 ||
         std::fread(Body.data(), 1, Body.size(), In) == Body.size();
}

void p3::lsp::writeMessage(std::FILE *Out, const std::string &Body) {
  std::fprintf(Out, "Content-Length: %zu\r\n\r\n", Body.size());
  std::fwrite(Body.data(), 1, Body.size(), Out);
  std::fflush(Out);
}
