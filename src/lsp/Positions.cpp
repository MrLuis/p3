// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/LSP/Positions.h"

#include "llvm/ADT/SmallString.h"

using namespace p3;
using namespace p3::lsp;

namespace {

/// The length in bytes of the UTF-8 sequence that starts with byte C (1 for
/// a byte that cannot start one).
unsigned sequenceLength(unsigned char C) {
  if (C >= 0xF0 && C < 0xF8) return 4;
  if (C >= 0xE0) return C < 0xF0 ? 3 : 1;
  if (C >= 0xC2) return C < 0xE0 ? 2 : 1;
  return 1;
}

/// The units a sequence of Len bytes takes.
unsigned units(unsigned Len, PosEncoding Enc) {
  return Enc == PosEncoding::UTF8 ? Len : (Len == 4 ? 2 : 1);
}

} // namespace

Position lsp::positionAt(llvm::StringRef Text, size_t Offset, PosEncoding Enc) {
  Offset = std::min(Offset, Text.size());
  Position P;
  size_t LineStart = 0;
  for (size_t I = 0; I < Offset; ++I)
    if (Text[I] == '\n') {
      ++P.Line;
      LineStart = I + 1;
    }
  for (size_t I = LineStart; I < Offset;) {
    unsigned Len = std::min<size_t>(sequenceLength(Text[I]), Text.size() - I);
    if (Text[I] == '\r' && I + 1 < Text.size() && Text[I + 1] == '\n')
      break; // a CR before LF is part of the line end
    if (I + Len > Offset) { // the offset is inside a sequence: its start
      break;
    }
    P.Character += units(Len, Enc);
    I += Len;
  }
  return P;
}

size_t lsp::offsetAt(llvm::StringRef Text, Position P, PosEncoding Enc) {
  size_t I = 0;
  for (unsigned L = 0; L < P.Line; ++L) {
    size_t NL = Text.find('\n', I);
    if (NL == llvm::StringRef::npos)
      return Text.size();
    I = NL + 1;
  }
  unsigned Col = 0;
  while (I < Text.size() && Col < P.Character) {
    if (Text[I] == '\n' || (Text[I] == '\r' && I + 1 < Text.size() && Text[I + 1] == '\n'))
      break;
    unsigned Len = std::min<size_t>(sequenceLength(Text[I]), Text.size() - I);
    Col += units(Len, Enc);
    I += Len;
  }
  return I;
}

namespace {
int hexValue(char C) {
  if (C >= '0' && C <= '9') return C - '0';
  if (C >= 'a' && C <= 'f') return C - 'a' + 10;
  if (C >= 'A' && C <= 'F') return C - 'A' + 10;
  return -1;
}
} // namespace

bool lsp::uriToPath(llvm::StringRef URI, std::string &Path) {
  if (!URI.consume_front("file://"))
    return false;
  // file://host/path: only an empty host or localhost
  if (!URI.starts_with("/")) {
    size_t Slash = URI.find('/');
    if (Slash == llvm::StringRef::npos)
      return false;
    if (URI.take_front(Slash) != "localhost")
      return false;
    URI = URI.drop_front(Slash);
  }
  std::string Out;
  for (size_t I = 0; I < URI.size(); ++I) {
    if (URI[I] == '%' && I + 2 < URI.size() + 0 && hexValue(URI[I + 1]) >= 0 &&
        hexValue(URI[I + 2]) >= 0) {
      Out += static_cast<char>(hexValue(URI[I + 1]) * 16 + hexValue(URI[I + 2]));
      I += 2;
    } else
      Out += URI[I];
  }
  // /C:/x is a Windows path
  if (Out.size() >= 3 && Out[0] == '/' && Out[2] == ':' &&
      ((Out[1] >= 'A' && Out[1] <= 'Z') || (Out[1] >= 'a' && Out[1] <= 'z')))
    Out.erase(0, 1);
  Path = std::move(Out);
  return true;
}

std::string lsp::pathToUri(llvm::StringRef Path) {
  std::string Out = "file://";
  std::string P = Path.str();
  for (char &C : P)
    if (C == '\\')
      C = '/';
  if (!P.empty() && P[0] != '/')
    Out += '/'; // C:/x -> file:///C:/x
  static const char *Hex = "0123456789ABCDEF";
  for (unsigned char C : P) {
    bool Plain = (C >= 'a' && C <= 'z') || (C >= 'A' && C <= 'Z') ||
                 (C >= '0' && C <= '9') || C == '/' || C == '-' || C == '_' ||
                 C == '.' || C == '~' || C == ':';
    if (Plain)
      Out += static_cast<char>(C);
    else {
      Out += '%';
      Out += Hex[C >> 4];
      Out += Hex[C & 15];
    }
  }
  return Out;
}
