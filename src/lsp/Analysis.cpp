// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/LSP/Analysis.h"

#include "p3/Basic/SourceManager.h"
#include "p3/Driver/CompilerOptions.h"
#include "p3/Driver/Driver.h"

#include "llvm/Support/CrashRecoveryContext.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/raw_ostream.h"

using namespace p3;
using namespace p3::lsp;

std::string lsp::overlayKey(llvm::StringRef Path) {
  llvm::SmallString<256> P(Path);
  llvm::sys::fs::make_absolute(P);
  llvm::sys::path::remove_dots(P, /*remove_dot_dot=*/true);
  return std::string(P);
}

namespace {

class Collector : public DiagnosticConsumer {
  SourceManager &SM;
  PosEncoding Enc;
  std::vector<FileDiagnostic> &Out;

  bool inFile(SourceLocation L, FileID FID) const { return SM.getFileID(L) == FID; }

public:
  Collector(SourceManager &SM, PosEncoding Enc, std::vector<FileDiagnostic> &Out)
      : SM(SM), Enc(Enc), Out(Out) {}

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
    F.Begin = positionAt(Text, Begin, Enc);
    F.End = positionAt(Text, End, Enc);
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
                                       : LangMode::ObjFPC;
  llvm::raw_null_ostream Null;
  std::vector<FileDiagnostic> Found;
  auto Run = [&] {
    Driver D(Opts, Null);
    SourceManager &SM = D.getSourceManager();
    SM.setOverlay([&Text](llvm::StringRef Path) -> std::optional<std::string> {
      auto It = Text.find(overlayKey(Path));
      if (It == Text.end())
        return std::nullopt;
      return It->second;
    });
    Collector C(SM, AO.Encoding, Found);
    D.getDiagnostics().setConsumer(&C);
    D.setAnalysisCallback([&](const AnalysisView &V) {
      if (AO.Request)
        complete(V, *AO.Request, R.Completion); // (a query: no index)
      else
        R.Index = buildIndex(V);
    });
    D.run();
  };
  llvm::CrashRecoveryContext CRC;
  CRC.DumpStackAndCleanupOnFailure = false;
  if (!CRC.RunSafely(Run)) {
    R.Crashed = true;
    return R;
  }
  R.Diagnostics = std::move(Found);
  return R;
}
