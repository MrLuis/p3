// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/AST/ASTContext.h"
#include "p3/LSP/Analysis.h"

#include "p3/Basic/SourceManager.h"
#include "p3/Driver/CompilerOptions.h"
#include "p3/Driver/Driver.h"
#include "p3/Support/InputHashes.h"

#include "llvm/Support/CrashRecoveryContext.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/raw_ostream.h"

#include <set>

using namespace p3;
using namespace p3::lsp;

std::string lsp::overlayKey(llvm::StringRef Path) {
  llvm::SmallString<256> P(Path);
  llvm::sys::fs::make_absolute(P);
  llvm::sys::path::remove_dots(P, /*remove_dot_dot=*/true);
  return std::string(P);
}

size_t lsp::splicedToOriginal(llvm::ArrayRef<SpliceRange> Spliced, size_t Offset) {
  size_t Removed = 0;
  for (const SpliceRange &R : Spliced) {
    if (Offset >= R.Offset + R.Len)
      Removed += R.Len;
    else if (Offset >= R.Offset)
      return R.Offset - Removed;
  }
  return Offset - Removed;
}

std::string lsp::withoutSplices(llvm::StringRef Text, llvm::ArrayRef<SpliceRange> Spliced) {
  std::string Out;
  size_t At = 0;
  for (const SpliceRange &R : Spliced) {
    if (R.Offset < At || R.Offset + R.Len > Text.size())
      continue;
    Out += Text.substr(At, R.Offset - At);
    At = R.Offset + R.Len;
  }
  Out += Text.substr(At);
  return Out;
}

namespace {

class Collector : public DiagnosticConsumer {
  SourceManager &SM;
  PosEncoding Enc;
  std::vector<FileDiagnostic> &Out;
  const llvm::StringMap<std::vector<SpliceRange>> &Spliced;

  bool inFile(SourceLocation L, FileID FID) const { return SM.getFileID(L) == FID; }

public:
  Collector(SourceManager &SM, PosEncoding Enc, std::vector<FileDiagnostic> &Out,
            const llvm::StringMap<std::vector<SpliceRange>> &Spliced)
      : SM(SM), Enc(Enc), Out(Out), Spliced(Spliced) {}

  void handle(const DiagnosticInfo &D) override {
    FileDiagnostic F;
    F.Sev = D.Sev;
    F.Message = D.Message;
    FileID FID = SM.getFileID(D.Loc);
    if (!FID) { // no location (or none in a file): the root's first line
      F.Path = "";
      Out.push_back(std::move(F));
      return;
    }
    llvm::StringRef Text = SM.getBufferData(FID);
    F.Path = SM.getFilename(FID).str();
    size_t Begin = D.Loc.getPointer() - Text.data();
    size_t End = Begin;
    // The ranges that are in this file, on the location's line: what the
    // diagnostic is about (x := 'a': the whole assignment, not its ':=').
    size_t LB = Begin, LE = Begin;
    for (const SourceRange &R : D.Ranges)
      if (R.isValid() && inFile(R.getBegin(), FID) && inFile(R.getEnd(), FID)) {
        size_t RB = R.getBegin().getPointer() - Text.data();
        size_t RE = R.getEnd().getPointer() - Text.data();
        size_t Lo = std::min(LB, RB), Hi = std::max(LE, RE);
        if (RE >= RB && Text.slice(Lo, Hi).find('\n') == llvm::StringRef::npos) {
          LB = Lo;
          LE = Hi;
        }
      }
    if (LE > LB) {
      Begin = LB;
      End = LE;
    } else { // the word at the location, or one character
      auto IsWord = [](char C) {
        return (C >= 'a' && C <= 'z') || (C >= 'A' && C <= 'Z') ||
               (C >= '0' && C <= '9') || C == '_';
      };
      while (End < Text.size() && IsWord(Text[End]))
        ++End;
      if (End == Begin && End < Text.size() && Text[End] != '\n' &&
          Text[End] != '\r')
        End = Begin + 1;
      else if (End == Begin && Begin > 0 && Text[Begin - 1] != '\n') {
        // at the end of a line (a missing ';'): the character before it
        Begin = Begin - 1;
        if (Text[Begin] == '\r' && Begin > 0)
          --Begin;
      }
    }
    auto Sp = Spliced.find(overlayKey(F.Path));
    if (Sp != Spliced.end()) { // the file as written
      Begin = splicedToOriginal(Sp->second, Begin);
      End = splicedToOriginal(Sp->second, End);
      std::string Orig = withoutSplices(Text, Sp->second);
      F.Begin = positionAt(Orig, Begin, Enc);
      F.End = positionAt(Orig, End, Enc);
    } else {
      F.Begin = positionAt(Text, Begin, Enc);
      F.End = positionAt(Text, End, Enc);
    }
    Out.push_back(std::move(F));
  }
};

} // namespace

AnalysisResult lsp::analyze(const AnalysisOptions &AO, const Overlay &Text) {
  AnalysisResult R;
  CompilerOptions Opts;
  Opts.InputFile = AO.File;
  Opts.Act = Action::Check;
  Opts.AnalysisOnly = true;
  Opts.TolerantAnalysis = true;
  Opts.Color = ColorMode::Never;
  Opts.ErrorLimit = 0; // an editor shows them all
  Opts.GivenErrorLimit = true;
  Opts.IncludeDirs = AO.IncludeDirs;
  Opts.Verbose = CompilerOptions::VerboseMode::Off;
  Opts.GivenVerbose = true;
  Opts.Mode = AO.DefaultMode == "iso"   ? LangMode::ISO
              : AO.DefaultMode == "tp" ? LangMode::TP
              : AO.DefaultMode == "delphi" ? LangMode::Delphi
                                       : LangMode::ObjFPC;
  llvm::raw_null_ostream Null;
  std::vector<FileDiagnostic> Found;
  std::set<std::string> UnitDirs;
  std::vector<std::string> Embedded; // the files `Embed` read
  auto Run = [&] {
    Driver D(Opts, Null);
    SourceManager &SM = D.getSourceManager();
    SM.setOverlay([&Text](llvm::StringRef Path) -> std::optional<std::string> {
      auto It = Text.find(overlayKey(Path));
      if (It == Text.end())
        return std::nullopt;
      return It->second;
    });
    Collector C(SM, AO.Encoding, Found, D.getSpliced());
    D.getDiagnostics().setConsumer(&C);
    D.setAnalysisCallback([&](const AnalysisView &V) {
      if (AO.Request)
        complete(V, *AO.Request, R.Completion); // (a query: no index)
      else
        R.Index = buildIndex(V);
      UnitDirs.insert(V.UnitDirs.begin(), V.UnitDirs.end());
      Embedded = V.Ctx.EmbeddedFiles;
    });
    D.run();
    // (what generators wrote is not among the files read)
    if (!R.Index || !D.getOptions().Generators.empty())
      return;
    std::set<std::string> Seen;
    for (unsigned I = 1; I <= SM.getNumBuffers(); ++I) {
      std::string Name = SM.getFilename(I).str();
      std::string Key = overlayKey(Name);
      if ((!Text.count(Key) && !llvm::sys::fs::is_regular_file(Name)) ||
          !Seen.insert(Key).second)
        continue;
      llvm::StringRef Data = SM.getFileBytes(I); // (as p3_hash_file)
      R.Files.push_back({Key, p3_hash_bytes(Data.data(), Data.size())});
      UnitDirs.insert(llvm::sys::path::parent_path(Key).str());
    }
    for (const std::string &File : Embedded)
      if (Seen.insert(File).second)
        R.Files.push_back({File, p3_hash_file(File.c_str())});
    // A project file nearer the root, or a new one, would be read instead.
    std::string Root = overlayKey(AO.File); // (Dir points into it)
    for (llvm::StringRef Dir = llvm::sys::path::parent_path(Root);
         !Dir.empty(); Dir = llvm::sys::path::parent_path(Dir)) {
      llvm::SmallString<256> P(Dir);
      llvm::sys::path::append(P, "p3.json");
      if (!Seen.count(std::string(P)))
        R.Files.push_back({std::string(P), p3_hash_file(P.c_str())});
    }
    for (const std::string &Dir : UnitDirs)
      R.Dirs.push_back({Dir, p3_hash_dir(Dir.c_str())});
  };
  llvm::CrashRecoveryContext CRC;
  CRC.DumpStackAndCleanupOnFailure = false;
  if (!CRC.RunSafely(Run)) {
    R.Crashed = true;
    return R;
  }
  // (a missing file may be anywhere it was looked for)
  for (const FileDiagnostic &F : Found)
    if (llvm::StringRef(F.Message).starts_with("cannot find")) {
      R.Files.clear();
      R.Dirs.clear();
    }
  R.Diagnostics = std::move(Found);
  return R;
}
