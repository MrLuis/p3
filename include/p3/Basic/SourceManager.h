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
#include "llvm/Support/SourceMgr.h"

#include <functional>
#include <map>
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

  /// Load a file from disk ("-" reads stdin).
  llvm::ErrorOr<FileID> loadFile(llvm::StringRef Path);
  /// The files and buffers so far: FileIDs 1 to this.
  unsigned getNumBuffers() const { return SM.getNumBuffers(); }

  /// Register an in-memory buffer (used by tests and later by `{$I file}`).
  FileID addBuffer(llvm::StringRef Contents, llvm::StringRef Name);

  unsigned getNumFiles() const { return SM.getNumBuffers(); }

  llvm::StringRef getBufferData(FileID FID) const;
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
