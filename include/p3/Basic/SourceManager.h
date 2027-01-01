// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- SourceManager.h - Owns source buffers ----------------------*- C++ -*-===//
//
// Owns every source buffer the compiler reads and maps SourceLocations back to
// file / line / column. Built on llvm::SourceMgr, which caches line offsets.
//
//===----------------------------------------------------------------------===//
#ifndef P3_BASIC_SOURCEMANAGER_H
#define P3_BASIC_SOURCEMANAGER_H

#include "p3/Basic/SourceLocation.h"
#include "llvm/ADT/StringRef.h"
#include "llvm/Support/ErrorOr.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/SourceMgr.h"

#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>

namespace p3 {

struct PresumedLoc {
  llvm::StringRef Filename;
  unsigned Line = 0;   ///< 1-based
  unsigned Column = 0; ///< 1-based, in bytes (a tab counts as one column)
  bool isValid() const { return Line != 0; }
};

class SourceManager {
  llvm::SourceMgr SM;
  std::function<std::optional<std::string>(llvm::StringRef)> Overlay;
  std::map<std::string, std::string> Written;
  /// The files read that start with a byte order mark, whole: their buffers
  /// are the text after it.
  std::map<FileID, std::unique_ptr<llvm::MemoryBuffer>> Marked;

public:
  /// A source of text that stands in for files: loadFile asks it first and
  /// reads the disk only if it has none (the language server gives the
  /// editor's unsaved text). Null (the default) reads the disk.
  using OverlayFn = std::function<std::optional<std::string>(llvm::StringRef)>;
  void setOverlay(OverlayFn F) { Overlay = std::move(F); }
  /// Whether the overlay has text for Path (a file perhaps not on disk).
  bool hasOverlay(llvm::StringRef Path) const { return Overlay && Overlay(Path).has_value(); }

  /// Text is what this compilation wrote to Path: loadFile gives it, whatever
  /// another compilation has written there since.
  void setWritten(llvm::StringRef Path, std::string Text) { Written[Path.str()] = std::move(Text); }

  /// Load a file from disk ("-" reads stdin). A UTF-8 byte order mark at its
  /// start is left out of the buffer, so columns count from the text. (The
  /// overlay's text is taken as it is, mark included: the editor counts it.)
  llvm::ErrorOr<FileID> loadFile(llvm::StringRef Path);
  /// The files and buffers so far: FileIDs 1 to this.
  unsigned getNumBuffers() const { return SM.getNumBuffers(); }

  /// Register an in-memory buffer (used by tests and later by `{$I file}`).
  FileID addBuffer(llvm::StringRef Contents, llvm::StringRef Name);

  unsigned getNumFiles() const { return SM.getNumBuffers(); }

  llvm::StringRef getBufferData(FileID FID) const;
  /// The file's bytes as read: the buffer, with the byte order mark that
  /// loadFile left out.
  llvm::StringRef getFileBytes(FileID FID) const;
  /// Where the text starts in the buffer: after the byte order mark of a
  /// text that did not come from a file, else 0.
  size_t getTextStart(FileID FID) const;
  llvm::StringRef getFilename(FileID FID) const;
  SourceLocation getStartOfFile(FileID FID) const;

  /// Returns 0 if the location is not inside any registered buffer.
  FileID getFileID(SourceLocation Loc) const;

  PresumedLoc getPresumedLoc(SourceLocation Loc) const;

  /// Text of the source line containing Loc, without the line terminator.
  llvm::StringRef getLineText(SourceLocation Loc) const;

  llvm::SourceMgr &getLLVMSourceMgr() { return SM; }
  const llvm::SourceMgr &getLLVMSourceMgr() const { return SM; }
};

} // namespace p3

#endif // P3_BASIC_SOURCEMANAGER_H
