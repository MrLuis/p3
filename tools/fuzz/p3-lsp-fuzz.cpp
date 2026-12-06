//===- p3-lsp-fuzz.cpp - libFuzzer target for the language server's analysis ===//
//
// Feeds arbitrary bytes through what p3-lsp does with an open file: the
// tolerant parse, Sema on whatever parsed (its diagnostics muted), and the
// symbol index; then asks the index what is at each position of the text.
// Any crash (also one the analysis survives: it reports it as Crashed),
// sanitizer report or out-of-range answer is a bug.
//
// Build as p3-fuzz (tools/fuzz/p3-fuzz.cpp), then:
//   build-fuzz/bin/p3-lsp-fuzz -max_total_time=300 corpus/ tests/lsp/Inputs tests/run
// The test programs make good seeds; prefixes of them are what an editor
// sends while one types (p3-lsp --truncation-check tries them all).
//
//===----------------------------------------------------------------------===//

#include "p3/LSP/Analysis.h"

#include <cstdint>
#include <string>
#include <cstdlib>

using namespace p3::lsp;

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *Data, size_t Size) {
  // The first byte picks the dialect, as in p3-fuzz.
  const char *Mode = "iso";
  if (Size && (Data[0] & 1))
    Mode = (Data[0] & 2) ? "objfpc" : "tp";
  std::string Text(reinterpret_cast<const char *>(Data), Size);

  // A path no file has: the overlay is all there is.
  AnalysisOptions Opts;
  Opts.File = overlayKey("/p3-lsp-fuzz/fuzz.pas");
  Opts.DefaultMode = Mode;
  Overlay O;
  O[Opts.File] = Text;
  AnalysisResult R = analyze(Opts, O);
  if (R.Crashed)
    std::abort();
  for (const FileDiagnostic &D : R.Diagnostics)
    if (D.Begin.Line > D.End.Line)
      std::abort();

  if (R.Index) {
    // What is at each offset (every 3rd byte keeps long inputs quick)
    int F = R.Index->fileIndex(Opts.File);
    if (F >= 0)
      for (size_t I = 0; I <= Text.size(); I += 3) {
        int S = R.Index->declarationAt(F, I);
        if (S >= static_cast<int>(R.Index->Symbols.size()))
          std::abort();
        if (const Reference *Ref = R.Index->referenceAt(F, I)) {
          if (Ref->Sym >= R.Index->Symbols.size() || Ref->Begin > Ref->End ||
              Ref->End > R.Index->Texts[F].size())
            std::abort();
        }
      }
  }

  // Completion and signature help at an offset the input picks: a scope, after
  // the first dot (the member made a placeholder, as Server.cpp does), a call
  // cut at its parenthesis, and a uses clause.
  if (Size >= 4) {
    unsigned Pick = Data[1] | (Data[2] << 8);
    unsigned Off = Pick % (Size + 1);
    for (CompletionRequest::Kind K : {CompletionRequest::Scope, CompletionRequest::Uses,
                                      CompletionRequest::Signature, CompletionRequest::Member}) {
      CompletionRequest Req;
      Req.What = K;
      Req.File = Opts.File;
      Req.Offset = Off;
      std::string Mod = Text;
      if (K == CompletionRequest::Member) {
        size_t Dot = Mod.find('.', Off % (Mod.size() + 1));
        if (Dot == std::string::npos)
          continue;
        size_t E = Dot + 1;
        while (E < Mod.size() && (isalnum((unsigned char)Mod[E]) || Mod[E] == '_'))
          ++E;
        Mod = Mod.substr(0, Dot + 1) + "__p3c;" + Mod.substr(E);
        Req.Placeholder = "__p3c";
        Req.Offset = static_cast<unsigned>(Dot);
      }
      Overlay O2;
      O2[Opts.File] = Mod;
      AnalysisOptions O = Opts;
      O.Request = &Req;
      AnalysisResult Q = analyze(O, O2);
      if (Q.Crashed)
        std::abort();
    }
  }
  return 0;
}
