// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Transport.h - LSP message framing --------------------------*- C++ -*-===//
//
// "Content-Length: N\r\n\r\n" and N bytes of JSON, over a pair of C streams
// (stdin and stdout, or pipes in tests).
//
//===----------------------------------------------------------------------===//
#ifndef P3_LSP_TRANSPORT_H
#define P3_LSP_TRANSPORT_H

#include <cstdio>
#include <string>

namespace p3::lsp {

/// Reads one message's body into Body. Returns false at the end of the input
/// or on a malformed header (the stream is unusable then).
bool readMessage(std::FILE *In, std::string &Body);

/// Writes Body as one message and flushes.
void writeMessage(std::FILE *Out, const std::string &Body);

} // namespace p3::lsp

#endif // P3_LSP_TRANSPORT_H
