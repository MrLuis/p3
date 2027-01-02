// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/Driver/Driver.h"
#include "p3/AST/ASTContext.h"
#include "p3/AST/ASTPrinter.h"
#include "p3/Basic/ByteOrderMark.h"
#include "p3/Basic/Directives.h"
#include "p3/Verify/Verify.h"
#include "p3/Basic/Version.h"
#include "p3/Support/RunJobs.h"
#include "p3/CodeGen/Backend.h"
#include "p3/CodeGen/CodeGen.h"
#include "p3/Driver/Linker.h"
#include "p3/Driver/Project.h"
#include "p3/Lexer/Lexer.h"
#include "p3/Parse/Parser.h"
#include "p3/Sema/Sema.h"

#include "llvm/ADT/SmallString.h"
#include "llvm/ADT/StringSet.h"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <map>
#include <set>
#include <tuple>
#include <functional>
#include "llvm/IR/LLVMContext.h"
#include "llvm/IR/Module.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/Process.h"
#include "llvm/Support/Program.h"
#include "llvm/Support/FileUtilities.h"
#include "llvm/Target/TargetMachine.h"

#include "llvm/MC/TargetRegistry.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Format.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm-c/Core.h"
#include "llvm-c/TargetMachine.h"
#include "llvm/Support/JSON.h"
#include "llvm/TargetParser/Host.h"
#include "llvm/TargetParser/Triple.h"

using namespace p3;

//===----------------------------------------------------------------------===//
// CompilerOptions helpers
//===----------------------------------------------------------------------===//

const char *p3::getActionName(Action A) {
  switch (A) {
  case Action::EmitTokens: return "--emit-tokens";
  case Action::EmitAST:    return "--emit-ast";
  case Action::EmitParseTree: return "--emit-parse-tree";
  case Action::EmitModel:  return "--emit-model";
  case Action::Check:      return "--check";
  case Action::EmitLLVM:   return "--emit-llvm";
  case Action::EmitSMT:    return "--emit-smt";
  case Action::EmitAsm:    return "-S";
  case Action::EmitObj:    return "-c";
  case Action::EmitExe:    return "executable generation";
  }
  return "?";
}

std::string p3::getDefaultOutputFile(const CompilerOptions &Opts) {
  if (Opts.Act == Action::EmitTokens || Opts.Act == Action::EmitAST ||
      Opts.Act == Action::EmitParseTree || Opts.Act == Action::EmitModel ||
      Opts.Act == Action::EmitSMT || Opts.Act == Action::Check)
    return "-";

  llvm::StringRef Stem = llvm::sys::path::stem(Opts.InputFile);
  if (Stem.empty() || Opts.InputFile == "-")
    Stem = "a";

  switch (Opts.Act) {
  case Action::EmitLLVM: return (Stem + ".ll").str();
  case Action::EmitAsm:  return (Stem + ".s").str();
  case Action::EmitObj:  return (Stem + ".o").str();
  case Action::EmitExe:
    if (llvm::Triple(Opts.TargetTriple).isOSWindows())
      return (Stem + ".exe").str();
    return Opts.InputFile == "-" ? std::string("a.out") : Stem.str();
  default:
    return "-";
  }
}

namespace {

/// FNV-1a of a file's bytes, as 16 lowercase hex digits: the interface
/// files' source and dependency stamp (item 22).
uint64_t interfaceHash(llvm::StringRef S) {
  uint64_t H = 14695981039346656037ull;
  for (unsigned char C : S) {
    H ^= C;
    H *= 1099511628211ull;
  }
  return H;
}

std::string hashHex(uint64_t V) {
  static const char Digits[] = "0123456789abcdef";
  std::string S(16, '0');
  for (int I = 15; I >= 0; --I, V >>= 4)
    S[I] = Digits[V & 15];
  return S;
}

bool readFileBytes(llvm::StringRef Path, std::string &Out) {
  auto B = llvm::MemoryBuffer::getFile(Path);
  if (!B)
    return false;
  Out = (*B)->getBuffer().str();
  return true;
}

/// The text of a source file: its bytes without a byte order mark, as
/// SourceManager::loadFile has it.
bool readSourceText(llvm::StringRef Path, std::string &Out) {
  if (!readFileBytes(Path, Out))
    return false;
  Out.erase(0, byteOrderMark(Out));
  return true;
}

bool findUnitSource(llvm::StringRef Name, llvm::ArrayRef<std::string> Dirs,
                    std::string &Out) {
  for (const std::string &Dir : Dirs)
    for (const char *Ext : {".pas", ".pp"}) {
      llvm::SmallString<256> Path(Dir);
      llvm::sys::path::append(Path, Name + Ext);
      if (llvm::sys::fs::exists(Path)) {
        Out = std::string(Path);
        return true;
      }
    }
  return false;
}

/// The offset of the `implementation` keyword, skipping comments and
/// strings, or S.size() if there is none.
size_t implementationOffset(llvm::StringRef S) {
  size_t I = 0, N = S.size();
  while (I < N) {
    char C = S[I];
    if (C == '\'') { // string (a #13 outside one is skipped as it comes)
      ++I;
      while (I < N) {
        if (S[I] == '\'') {
          if (I + 1 < N && S[I + 1] == '\'') {
            I += 2;
            continue;
          }
          ++I;
          break;
        }
        ++I;
      }
      continue;
    }
    if (C == '{') {
      ++I;
      while (I < N && S[I] != '}')
        ++I;
      ++I;
      continue;
    }
    if (C == '(' && I + 1 < N && S[I + 1] == '*') {
      I += 2;
      while (I + 1 < N && !(S[I] == '*' && S[I + 1] == ')'))
        ++I;
      I += 2;
      continue;
    }
    if (C == '/' && I + 1 < N && S[I + 1] == '/') {
      while (I < N && S[I] != '\n')
        ++I;
      continue;
    }
    if (std::isalpha(static_cast<unsigned char>(C)) || C == '_') {
      size_t B = I;
      while (I < N && (std::isalnum(static_cast<unsigned char>(S[I])) ||
                       S[I] == '_'))
        ++I;
      if (S.slice(B, I).equals_insensitive("implementation"))
        return B;
      continue;
    }
    ++I;
  }
  return N;
}

/// Does Unit declare any generic types, routines, or methods whose
/// implementation tokens a precompiled .p3i interface would lose?
bool declsHaveGenerics(llvm::ArrayRef<Decl *> Decls) {
  for (const Decl *D : Decls) {
    if (const auto *TD = llvm::dyn_cast<TypeDecl>(D)) {
      if (TD->isGeneric())
        return true;
      const TypeSpec *TS = TD->getTypeSpec();
      if (const auto *RT = llvm::dyn_cast_or_null<RecordTypeSpec>(TS)) {
        if (declsHaveGenerics(RT->getMembers()))
          return true;
      } else if (const auto *CT = llvm::dyn_cast_or_null<ClassTypeSpec>(TS)) {
        if (declsHaveGenerics(CT->getMembers()))
          return true;
      } else if (const auto *HT = llvm::dyn_cast_or_null<HelperTypeSpec>(TS)) {
        if (declsHaveGenerics(HT->getMembers()))
          return true;
      }
    } else if (const auto *RD = llvm::dyn_cast<RoutineDecl>(D)) {
      if (RD->isGeneric())
        return true;
    }
  }
  return false;
}

bool unitHasGenerics(const UnitDecl &Unit) {
  return (Unit.getInterface() &&
          declsHaveGenerics(Unit.getInterface()->getDecls())) ||
         (Unit.getImplementation() &&
          declsHaveGenerics(Unit.getImplementation()->getDecls()));
}

//===----------------------------------------------------------------------===//
// Interface files (.p3i) and the stamps of incremental compilation
//
// A unit compiled with -c leaves <unit>.p3i: its interface text, then a
// header of comment lines:
//
//   // p3 interface v2
//   // generics            a generic is declared: not loadable instead of the source
//   // opaque              dependents depend on the whole source (generics,
//                          compiletime functions), not on the interface
//   // delphi              its text starts in Delphi mode (--mode=delphi), also
//                          for a program in objfpc mode
//   // interface <hash>    of the interface text without comments and spacing
//   // dep <unit> <fp>     the units it was compiled against, with their
//                          fingerprints (all of them, not only the used ones)
//   // eff <key> <mask>    what a routine of the interface may change of the
//                          owners a hold is for (CodeGenModule::ownerEffects:
//                          1 a string, 2 a dynamic array, 4 anything else;
//                          7, the unknown, is not written); key is the
//                          routine's lowercase name (Type.Name for a method),
//                          #n for the nth of that name. A unit read from its
//                          .p3i has no bodies: this is what its callers know.
//   // object <hash>       the source and the flags the object was built with:
//                          written once the object is
//
// A unit's fingerprint is `i:` (`d:` if it is in Delphi mode, where the same
// text has other types) and its interface hash (and, if the .p3i has
// `eff` lines, `:` and their hash: an implementation change that changes what
// callers are told does reach them), or `f:` and the hash of its whole source
// if it is opaque or has no current .p3i.
//===----------------------------------------------------------------------===//

/// S through the `implementation` keyword, without comments (but not the
/// directives, {$...}) and with the blanks between tokens as one space.
std::string normalizedInterface(llvm::StringRef S) {
  S = S.substr(0, implementationOffset(S));
  std::string Out;
  bool Space = false;
  auto Put = [&](char C) {
    if (Space && !Out.empty())
      Out += ' ';
    Space = false;
    Out += C;
  };
  size_t I = 0, N = S.size();
  while (I < N) {
    char C = S[I];
    if (C == ' ' || C == '\t' || C == '\r' || C == '\n') {
      Space = true;
      ++I;
    } else if (C == '\'') {
      Put(C);
      ++I;
      while (I < N) {
        Out += S[I];
        if (S[I++] == '\'') {
          if (I < N && S[I] == '\'') {
            Out += S[I++];
            continue;
          }
          break;
        }
      }
    } else if (C == '{' || (C == '(' && I + 1 < N && S[I + 1] == '*')) {
      bool Brace = C == '{';
      size_t Open = Brace ? 1 : 2;
      size_t E = I + Open;
      while (E < N && !(Brace ? S[E] == '}' : (S[E] == '*' && E + 1 < N && S[E + 1] == ')')))
        ++E;
      E = std::min(N, E + (Brace ? 1 : 2));
      if (I + Open < N && S[I + Open] == '$') {
        Put(S[I]);
        Out.append(S.data() + I + 1, E - I - 1);
      } else
        Space = true;
      I = E;
    } else if (C == '/' && I + 1 < N && S[I + 1] == '/') {
      while (I < N && S[I] != '\n')
        ++I;
      Space = true;
    } else {
      Put(C);
      ++I;
    }
  }
  return Out;
}

std::string interfaceStamp(llvm::StringRef Source) {
  return hashHex(interfaceHash(normalizedInterface(Source)));
}

struct P3IHeader {
  bool Valid = false, Generics = false, Opaque = false, Delphi = false;
  std::string Interface, Object;
  /// The `eff` lines: key and mask, and the hash of them all.
  std::vector<std::pair<std::string, int>> Effects;
  std::string EffectsHash;
  std::vector<std::pair<std::string, std::string>> Deps;
  /// The files `Embed` read: each one's hash and path.
  std::vector<std::pair<std::string, std::string>> Embeds;
};

P3IHeader readInterfaceHeader(llvm::StringRef Path) {
  P3IHeader H;
  std::string Text;
  if (!readFileBytes(Path, Text))
    return H;
  llvm::StringRef S(Text);
  std::string EffText;
  llvm::StringRef Marker = "// p3 interface v2\n";
  size_t M = S.find(Marker);
  if (M == llvm::StringRef::npos)
    return H;
  S = S.drop_front(M + Marker.size());
  while (!S.empty()) {
    size_t NL = S.find('\n');
    llvm::StringRef Line = S.substr(0, NL);
    S = NL == llvm::StringRef::npos ? llvm::StringRef() : S.drop_front(NL + 1);
    if (!Line.starts_with("//"))
      break;
    if (Line == "// generics")
      H.Generics = true;
    else if (Line == "// opaque")
      H.Opaque = true;
    else if (Line == "// delphi")
      H.Delphi = true;
    else if (Line.consume_front("// interface "))
      H.Interface = Line.trim().str();
    else if (Line.consume_front("// object "))
      H.Object = Line.trim().str();
    else if (Line.starts_with("// eff ")) {
      llvm::StringRef L = Line.drop_front(7);
      size_t Space = L.rfind(' ');
      int Mask;
      if (Space != llvm::StringRef::npos &&
          !L.substr(Space + 1).trim().getAsInteger(10, Mask)) {
        H.Effects.emplace_back(L.substr(0, Space).str(), Mask);
        EffText += Line.str() + "\n";
      }
    }
    else if (Line.consume_front("// embed ")) {
      size_t Space = Line.find(' ');
      if (Space != llvm::StringRef::npos)
        H.Embeds.emplace_back(Line.substr(0, Space).str(),
                              Line.substr(Space + 1).str());
    } else if (Line.consume_front("// dep ")) {
      size_t Space = Line.find(' ');
      if (Space != llvm::StringRef::npos)
        H.Deps.emplace_back(Line.substr(0, Space).str(),
                            Line.substr(Space + 1).trim().str());
    }
  }
  H.Valid = !H.Interface.empty();
  if (!EffText.empty())
    H.EffectsHash = hashHex(interfaceHash(EffText));
  return H;
}

/// A unit's source by its name, as loadUnit looks for it.
bool findUnitSourceNamed(llvm::StringRef Name, llvm::ArrayRef<std::string> Dirs,
                         std::string &Out) {
  return findUnitSource(Name, Dirs, Out) ||
         findUnitSource(Name.lower(), Dirs, Out);
}

/// The fingerprint of the unit whose source is Path (see above).
std::string unitFingerprint(llvm::StringRef Path) {
  std::string Text;
  if (!readSourceText(Path, Text))
    return "";
  std::string Iface = interfaceStamp(Text);
  llvm::SmallString<256> P3I(Path);
  llvm::sys::path::replace_extension(P3I, "p3i");
  P3IHeader H = readInterfaceHeader(P3I);
  if (H.Valid && H.Interface == Iface && !H.Opaque)
    return (H.Delphi ? "d:" : "i:") + Iface + (H.EffectsHash.empty() ? "" : ":" + H.EffectsHash);
  return "f:" + hashHex(interfaceHash(Text));
}

/// Whether the .p3i at Path is a valid stand-in for the source at
/// SourcePath: its interface is the source's current one. (Not if it is
/// generic: the bodies are then needed too.)
bool interfaceValid(llvm::StringRef Path, llvm::StringRef SourcePath) {
  P3IHeader H = readInterfaceHeader(Path);
  // (an embedded file's name is searched next to the source)
  if (!H.Valid || H.Generics || !H.Embeds.empty())
    return false;
  std::string Text;
  return readSourceText(SourcePath, Text) && H.Interface == interfaceStamp(Text);
}

/// Whether the object built from Source with Flags, and the units it was
/// built against, is still what the .p3i at Path says it is.
bool objectCurrent(llvm::StringRef P3I, llvm::StringRef Source,
                   llvm::StringRef Flags, llvm::ArrayRef<std::string> Dirs) {
  P3IHeader H = readInterfaceHeader(P3I);
  if (!H.Valid || H.Object.empty() ||
      H.Object != hashHex(interfaceHash((Source + std::string(1, '\0') + Flags).str())))
    return false;
  for (const auto &[Fp, File] : H.Embeds) {
    std::string Bytes;
    if (!readFileBytes(File, Bytes) || hashHex(interfaceHash(Bytes)) != Fp)
      return false;
  }
  for (const auto &[Name, Fp] : H.Deps) {
    std::string Path;
    if (!findUnitSourceNamed(Name, Dirs, Path) || unitFingerprint(Path) != Fp)
      return false;
  }
  return true;
}

/// Whether a unit's source can be compiled without being included files or
/// generated code that the stamps cannot see.
bool stampable(llvm::StringRef Source) {
  std::string L = Source.lower();
  for (const char *D : {"{$i ", "{$include", "(*$i ", "(*$include"})
    if (L.find(D) != std::string::npos)
      return false;
  return true;
}

/// A hash of the runtime's IR, which an optimized unit gets inlined from
/// (read once): the compiler's version string does not change with it.
std::string runtimeIRHash() {
  static const std::string H = [] {
    std::string Bytes;
    if (!readFileBytes(findRuntimeIR(), Bytes))
      return std::string("none");
    return hashHex(interfaceHash(Bytes));
  }();
  return H;
}

/// Everything but the sources that decides what an object is: the compiler,
/// the language, the target and the code generation options.
std::string objectFlags(const CompilerOptions &O) {
  static const char *const Modes[] = {"iso", "tp", "objfpc", "delphi"};
  static const char *const Safes[] = {"standard", "checked", "verified"};
  std::string F = "p3 " P3_VERSION_STRING;
  // (the version string does not change with the code generation of a rebuilt compiler)
  F += ";compiler=" + compilerHash();
  F += ";mode=" + std::string(Modes[static_cast<int>(O.Mode)]);
  F += ";safe=" + std::string(Safes[static_cast<int>(O.Safe)]);
  F += ";O=" + std::to_string(O.OptLevel) + "," + std::to_string(O.SizeLevel);
  F += ";g=" + std::to_string(O.DebugInfo) + std::to_string(O.CodeView);
  F += ";triple=" + (O.TargetTriple.empty() ? llvm::sys::getDefaultTargetTriple()
                                            : O.TargetTriple);
  F += ";cpu=" + O.TargetCPU + ";features=" + O.TargetFeatures;
  F += ";range=" + std::to_string(O.RangeChecks) +
       ";overflow=" + std::to_string(O.OverflowChecks) +
       ";assert=" + std::to_string(O.Assertions) +
       ";contracts=" + std::to_string(O.Contracts) +
       ";fast=" + std::to_string(O.FastMath) +
       ";zero=" + std::to_string(O.ZeroInit.value_or(O.OptLevel == 0)) +
       ";keep=" + std::to_string(O.KeepUnused) +
       ";noelide=" + std::to_string(O.NoCheckElision);
  if (!O.ElideProved.empty()) { // (what it says, not where it is)
    auto Buf = llvm::MemoryBuffer::getFile(O.ElideProved);
    F += ";proved=" + (Buf ? hashHex(interfaceHash((*Buf)->getBuffer())) : "");
  }
  F += ";memtracking=" +
       std::to_string(static_cast<int>(O.MemTracking.value_or(
           CompilerOptions::MemTrackingMode::Auto)));
  F += ";inlinert=" + std::to_string(O.InlineRuntime) +
       ";internalize=" + std::to_string(O.InternalizeRuntime);
  if (O.InlineRuntime && O.OptLevel > 0) // (only an optimized unit is inlined)
    F += ";rt=" + runtimeIRHash();
  if (O.FramePointers)
    F += ";fp";
  F += ";profile=" + O.ProfileInstrGenerate + "," + O.ProfileInstrUse;
  F += ";defines=";
  for (const std::string &D : O.Defines) { // (a comma in a value: two)
    for (char C : D)
      F += C == ',' ? std::string(",,") : std::string(1, C);
    F += ',';
  }
  return F;
}

bool hasCompiletime(llvm::ArrayRef<Decl *> Decls) {
  for (const Decl *D : Decls)
    if (const auto *RD = llvm::dyn_cast<RoutineDecl>(D))
      if (RD->isCompiletime())
        return true;
  return false;
}

/// The routines of a unit's interface that an `eff` line can be about, in
/// the order of the text, with their keys (see the header above): not the
/// generic ones, nor anything nested in a routine.
void summarizableRoutines(llvm::ArrayRef<Decl *> Decls, const std::string &Prefix,
                          std::map<std::string, int> &Count,
                          std::vector<std::pair<std::string, RoutineDecl *>> &Out) {
  for (Decl *D : Decls) {
    if (auto *RD = llvm::dyn_cast<RoutineDecl>(D)) {
      if (RD->isGeneric())
        continue;
      std::string Key = Prefix + RD->getName().Name.str();
      Out.emplace_back(Key + "#" + std::to_string(Count[Key]++), RD);
    } else if (auto *TD = llvm::dyn_cast<TypeDecl>(D)) {
      if (TD->isGeneric())
        continue;
      std::string P = Prefix + TD->getName().Name.str() + ".";
      const TypeSpec *TS = TD->getTypeSpec();
      if (const auto *RT = llvm::dyn_cast_or_null<RecordTypeSpec>(TS))
        summarizableRoutines(RT->getMembers(), P, Count, Out);
      else if (const auto *CT = llvm::dyn_cast_or_null<ClassTypeSpec>(TS))
        summarizableRoutines(CT->getMembers(), P, Count, Out);
      else if (const auto *HT = llvm::dyn_cast_or_null<HelperTypeSpec>(TS))
        summarizableRoutines(HT->getMembers(), P, Count, Out);
    }
  }
}

std::vector<std::pair<std::string, RoutineDecl *>>
summarizableRoutines(const UnitDecl &Unit) {
  std::vector<std::pair<std::string, RoutineDecl *>> Out;
  std::map<std::string, int> Count;
  if (Unit.getInterface())
    summarizableRoutines(Unit.getInterface()->getDecls(), "", Count, Out);
  return Out;
}

/// The `eff` lines of Unit (after Sema): what each routine with a body may
/// change of the owners a hold is for; the unknown is not written.
std::string effectLines(const UnitDecl &Unit) {
  std::string Text;
  for (auto &[Key, R] : summarizableRoutines(Unit)) {
    RoutineDecl *Def = R->getImplementation() ? R->getImplementation() : R;
    if (!Def->getBody() || !Def->getBody()->getBody() || Def->isExternal())
      continue;
    unsigned M = unitOwnerEffects(Def);
    if (M < 7)
      Text += "// eff " + Key + " " + std::to_string(M) + "\n";
  }
  return Text;
}

/// A unit read from its .p3i: its `eff` lines go to its routines.
void applyEffectLines(UnitDecl &Unit, llvm::StringRef P3I) {
  P3IHeader H = readInterfaceHeader(P3I);
  if (H.Effects.empty())
    return;
  std::map<std::string, int> ByKey(H.Effects.begin(), H.Effects.end());
  for (auto &[Key, R] : summarizableRoutines(Unit)) {
    auto It = ByKey.find(Key);
    if (It != ByKey.end())
      R->setEffectsHint(It->second);
  }
}

/// Writes the precompiled interface of Unit next to its object (item 22):
/// the source text through the `implementation` keyword, with the header
/// above. Object: the stamp of the object that was built, or empty.
bool writeInterfaceFile(UnitDecl &Unit, llvm::ArrayRef<UnitDecl *> Deps,
                        llvm::StringRef Source,
                        llvm::ArrayRef<std::string> Dirs,
                        llvm::ArrayRef<std::string> Embeds,
                        llvm::StringRef Path, llvm::StringRef Object,
                        bool Delphi, DiagnosticsEngine &Diags) {
  size_t Off = implementationOffset(Source);
  if (Off >= Source.size())
    return false;
  bool Generics = unitHasGenerics(Unit);
  std::string Text = Source.substr(0, Off).str();
  Text += "\n// p3 interface v2\n";
  if (Generics)
    Text += "// generics\n";
  if (Generics ||
      (Unit.getInterface() && hasCompiletime(Unit.getInterface()->getDecls())) ||
      (Unit.getImplementation() &&
       hasCompiletime(Unit.getImplementation()->getDecls())))
    Text += "// opaque\n";
  if (Delphi)
    Text += "// delphi\n";
  Text += "// interface " + interfaceStamp(Source) + "\n";
  for (UnitDecl *Dep : Deps) {
    std::string DepPath;
    if (!findUnitSourceNamed(Dep->getName().Spelling, Dirs, DepPath))
      return false; // not a stamp that could be checked
    Text += "// dep " + Dep->getName().Spelling.str() + " " +
            unitFingerprint(DepPath) + "\n";
  }
  for (const std::string &File : Embeds) {
    std::string Bytes;
    if (!readFileBytes(File, Bytes))
      return false;
    Text += "// embed " + hashHex(interfaceHash(Bytes)) + " " + File + "\n";
  }
  Text += effectLines(Unit);
  if (!Object.empty())
    Text += "// object " + Object.str() + "\n";
  Text += "implementation\nend.\n";
  std::error_code EC;
  // (whole or not at all: another unit's build may be reading it)
  std::string Temp = (Path + ".tmp" + llvm::Twine(llvm::sys::Process::getProcessId())).str();
  {
    llvm::raw_fd_ostream OS(Temp, EC, llvm::sys::fs::OF_Text);
    if (!EC)
      OS << Text;
  }
  if (EC || !p3_replace_file(Temp.c_str(), Path.str().c_str())) {
    llvm::sys::fs::remove(Temp);
    Diags.warning("cannot write interface file '" + Path + "'");
    return false;
  }
  return true;
}

/// The command line that compiles one unit as the program is compiled:
/// every option that changes what an object is (see objectFlags).
std::vector<std::string> unitCompileOptions(const CompilerOptions &O) {
  static const char *const Modes[] = {"iso", "tp", "objfpc", "delphi"};
  static const char *const Safes[] = {"standard", "checked", "verified"};
  std::vector<std::string> A{"--no-project",
                             std::string("--mode=") + Modes[static_cast<int>(O.Mode)],
                             std::string("--safe=") + Safes[static_cast<int>(O.Safe)]};
  if (O.SizeLevel)
    A.push_back(O.SizeLevel == 1 ? "-Os" : "-Oz");
  else
    A.push_back("-O" + std::to_string(O.OptLevel));
  if (O.DebugInfo)
    A.push_back("-g");
  if (O.CodeView)
    A.push_back("--debug-format=codeview");
  if (!O.TargetTriple.empty())
    A.push_back("--target=" + O.TargetTriple);
  if (O.TargetCPU != "generic")
    A.push_back("-mcpu=" + O.TargetCPU);
  if (!O.TargetFeatures.empty())
    A.push_back("-mattr=" + O.TargetFeatures);
  for (const std::string &D : O.IncludeDirs)
    A.push_back("-I" + D);
  for (const std::string &D : O.Defines)
    A.push_back("-d" + D);
  if (!O.RangeChecks)
    A.push_back("-fno-range-checks");
  if (!O.OverflowChecks)
    A.push_back("-fno-overflow-checks");
  if (O.Assertions)
    A.push_back("--fassertions");
  if (O.Contracts)
    A.push_back("--fcontracts");
  if (O.MemTracking == CompilerOptions::MemTrackingMode::On)
    A.push_back("--memtracking=on");
  else if (O.MemTracking == CompilerOptions::MemTrackingMode::Off)
    A.push_back("--memtracking=off");
  if (O.FastMath)
    A.push_back("-ffast-math");
  if (O.FramePointers)
    A.push_back("-fno-omit-frame-pointer");
  if (O.ZeroInit)
    A.push_back(*O.ZeroInit ? "-fzero-init" : "-fno-zero-init");
  if (O.KeepUnused)
    A.push_back("-fkeep-unused");
  if (O.NoCheckElision)
    A.push_back("-fno-check-elision");
  if (!O.ElideProved.empty())
    A.push_back("-felide-proved-checks=" + O.ElideProved);
  if (!O.InlineRuntime)
    A.push_back("-fno-inline-runtime");
  if (!O.InternalizeRuntime)
    A.push_back("-fno-internalize-runtime");
  if (O.ReportChecks)
    A.push_back("--report-checks");
  if (O.ReportKeptLocals)
    A.push_back("--report-kept-locals");
  if (O.WarningsAsErrors)
    A.push_back("--Werror");
  if (O.Color != ColorMode::Auto)
    A.push_back(O.Color == ColorMode::Always ? "-fdiagnostics-color=always"
                                             : "-fdiagnostics-color=never");
  if (!O.WarnUnusedVariables)
    A.push_back("-Wno-unused-variable");
  if (!O.WarnDeprecated)
    A.push_back("-Wno-deprecated");
  if (!O.WarnOwnedBackref)
    A.push_back("-Wno-owned-backref");
  if (O.WarnUnsafe)
    A.push_back(*O.WarnUnsafe ? "--Wunsafe" : "--Wno-unsafe");
  if (!O.ProfileInstrGenerate.empty())
    A.push_back(O.ProfileInstrGenerate == "true"
                    ? std::string("-fprofile-instr-generate")
                    : "-fprofile-instr-generate=" + O.ProfileInstrGenerate);
  if (!O.ProfileInstrUse.empty())
    A.push_back("-fprofile-instr-use=" + O.ProfileInstrUse);
  // The generators, and the program's directory for their code (a unit's own
  // build would otherwise write it next to the unit).
  for (const std::string &G : O.Generators)
    A.push_back("--generator=" + G);
  if (!O.Generators.empty() || !O.GeneratedDir.empty()) {
    llvm::SmallString<256> Dir(O.GeneratedDir);
    if (Dir.empty()) {
      Dir = llvm::sys::path::parent_path(O.InputFile);
      llvm::sys::path::append(Dir, "gen");
    }
    A.push_back("--generated-dir=" + std::string(Dir));
    A.push_back("--generator-timeout=" + std::to_string(O.GeneratorTimeout));
  }
  return A;
}

/// --report-kept-locals: what the code generator noted.
void reportKeptLocals(const CodeGenOptions::KeptLocals &Kept) {
  for (const auto &[File, Line, Column, Message] : Kept.Lines)
    llvm::errs() << File << ':' << Line << ':' << Column << ": " << Message
                 << '\n';
  llvm::errs() << "p3: " << Kept.Vars.size()
               << (Kept.Vars.size() == 1 ? " local" : " locals")
               << " kept in memory by a try\n";
}

/// The source of U, which may have been read from its .p3i.
std::string unitSourcePath(const UnitDecl *U, SourceManager &SM) {
  llvm::SmallString<256> Src(SM.getPresumedLoc(U->getLocation()).Filename);
  if (llvm::sys::path::extension(Src) == ".p3i") {
    llvm::sys::path::replace_extension(Src, "pas");
    if (!llvm::sys::fs::exists(Src))
      llvm::sys::path::replace_extension(Src, "pp");
  }
  return std::string(Src);
}

/// The units that the unit whose source is Src was compiled against (its
/// .p3i says so), as their names and sources.
std::vector<std::pair<std::string, std::string>>
unitDependencies(llvm::StringRef Src, llvm::ArrayRef<std::string> Dirs) {
  llvm::SmallString<256> P3I(Src);
  llvm::sys::path::replace_extension(P3I, "p3i");
  std::vector<std::pair<std::string, std::string>> Out;
  for (const auto &Dep : readInterfaceHeader(P3I).Deps) {
    std::string Path;
    if (findUnitSourceNamed(Dep.first, Dirs, Path))
      Out.emplace_back(Dep.first, Path);
  }
  return Out;
}

/// -fincremental: compiles the units of a program, and those that their
/// implementations use, with `p3 -c`, which leaves an object that is up to
/// date alone.
bool buildUnits(const CompilerOptions &Opts, llvm::ArrayRef<UnitDecl *> Units,
                SourceManager &SM, DiagnosticsEngine &Diags) {
  std::vector<std::string> Dirs{llvm::sys::path::parent_path(Opts.InputFile).str()};
  Dirs.insert(Dirs.end(), Opts.IncludeDirs.begin(), Opts.IncludeDirs.end());
  std::string Lib = findUnitLibrary();
  Dirs.push_back(Lib);
  // The units to build, and how deep each is: those of one depth do not use
  // each other's interfaces, and are built at the same time.
  std::vector<std::string> Queue;
  std::vector<unsigned> Level;
  std::set<std::string> Seen;
  unsigned Levels = 0;
  auto Add = [&](llvm::StringRef Path, unsigned Depth) {
    if (llvm::sys::path::parent_path(Path) == Lib || !Seen.insert(Path.str()).second)
      return false;
    Queue.push_back(Path.str());
    Level.push_back(Depth);
    Levels = std::max(Levels, Depth + 1);
    return true;
  };
  llvm::StringMap<unsigned> DepthOf; // (Units: dependencies first)
  for (UnitDecl *U : Units) {
    unsigned Depth = 0;
    for (const Identifier &Dep : U->getInterfaceUses())
      if (auto It = DepthOf.find(Dep.Name); It != DepthOf.end())
        Depth = std::max(Depth, It->second + 1);
    DepthOf[U->getName().Name] = Depth;
    Add(unitSourcePath(U, SM), Depth);
  }
  std::string Self = selfExecutable();
  std::vector<std::string> Options = unitCompileOptions(Opts);
  // (generators write the same files for every unit: one at a time)
  size_t Together = Opts.Generators.empty() ? Queue.max_size() : 1;
  auto Fingerprints = [&] {
    std::vector<std::string> F;
    for (const std::string &Path : Queue)
      F.push_back(unitFingerprint(Path));
    return F;
  };
  for (size_t Pass = 0;; ++Pass) {
    std::vector<std::string> Before = Fingerprints();
    for (unsigned L = 0; L < Levels; ++L) {
      std::vector<size_t> Units;
      for (size_t I = 0; I < Queue.size(); ++I)
        if (Level[I] == L)
          Units.push_back(I);
      for (size_t From = 0; From < Units.size();) {
        size_t Count = std::min(Together, Units.size() - From);
        std::vector<std::string> Args;
        std::vector<size_t> Ends;
        for (size_t K = From; K < From + Count; ++K) {
          llvm::SmallString<256> Obj(Queue[Units[K]]);
          llvm::sys::path::replace_extension(Obj, "o");
          Args.insert(Args.end(), {Self, "-c", Queue[Units[K]], "-o", std::string(Obj)});
          Args.insert(Args.end(), Options.begin(), Options.end());
          Ends.push_back(Args.size());
        }
        std::vector<const char *> Argv;
        for (size_t I = 0, End = 0; I < Args.size(); ++I) {
          Argv.push_back(Args[I].c_str());
          if (I + 1 == Ends[End]) {
            Argv.push_back(nullptr);
            ++End;
          }
        }
        int Bad = p3_run_jobs(Argv.data(), static_cast<int>(Count));
        if (Bad >= 0) {
          Diags.error("unit '" +
                      llvm::sys::path::stem(Queue[Units[From + Bad]]) +
                      "' failed to compile");
          return false;
        }
        From += Count;
      }
      // Units that only implementations use, each built after those found
      // before it.
      if (Pass == 0)
        for (size_t I : Units)
          for (const auto &Dep : unitDependencies(Queue[I], Dirs))
            Add(Dep.second, Levels);
    }
    // A unit that an implementation uses may be compiled after the unit that
    // uses it: again, until what was stamped before them is current.
    bool Again = false;
    for (size_t I = 0; I < Queue.size() && !Again; ++I)
      for (const auto &Dep : unitDependencies(Queue[I], Dirs)) {
        auto It = std::find(Queue.begin(), Queue.end(), Dep.second);
        Again |= It != Queue.end() && Level[It - Queue.begin()] >= Level[I];
      }
    if (!Again || Fingerprints() == Before || Pass > Queue.size() + 1)
      break;
  }
  return true;
}

} // namespace

//===----------------------------------------------------------------------===//
// Driver
//===----------------------------------------------------------------------===//

Driver::Driver(CompilerOptions O, llvm::raw_ostream &DiagOS)
    : Opts(std::move(O)), LangOpts(LangOptions::forMode(Opts.Mode, Opts.Safe)),
      Diags(SM, DiagOS) {
  switch (Opts.Color) {
  case ColorMode::Always: Diags.setShowColors(true); break;
  case ColorMode::Never:  Diags.setShowColors(false); break;
  case ColorMode::Auto:   Diags.setShowColors(DiagOS.has_colors()); break;
  }
  configure();
}

void Driver::configure() {
  LangOpts = LangOptions::forMode(Opts.Mode, Opts.Safe);
  LangOpts.RangeChecks = Opts.RangeChecks;
  LangOpts.OverflowChecks = Opts.OverflowChecks;
  LangOpts.Assertions = Opts.Assertions;
  LangOpts.DebugInfo = Opts.DebugInfo;
  LangOpts.Optimize = Opts.OptLevel > 0;
  Diags.setErrorLimit(Opts.ErrorLimit);
  Diags.setWarningsAsErrors(Opts.WarningsAsErrors);
  if (!Opts.WarnUnusedVariables)
    Diags.disableWarning("unused-variable");
  if (!Opts.WarnDeprecated)
    Diags.disableWarning("deprecated");
  if (!Opts.WarnOwnedBackref)
    Diags.disableWarning("owned-backref");
  bool EnableUnsafeWarn =
      Opts.WarnUnsafe.value_or(Opts.Safe == SafeLevel::Checked);
  if (EnableUnsafeWarn)
    Diags.enableWarning("unsafe");
  else
    Diags.disableWarning("unsafe");
}

bool Driver::validateOptions() {
  if (Opts.InputFile.empty()) {
    Diags.error("no input file");
    return false;
  }
  if (Opts.OptLevel > 3) {
    Diags.error("invalid optimization level '-O" +
                llvm::Twine(Opts.OptLevel) + "' (expected 0-3)");
    return false;
  }
  return validateTarget();
}

/// The symbols Free Pascal predefines for the targets p3's library supports
/// (Linux, macOS and Windows; x86-64, AArch64 and 32-bit x86).
static void addTargetDefines(const llvm::Triple &T,
                             std::vector<std::string> &Defines) {
  if (T.isOSLinux())
    Defines.insert(Defines.end(), {"LINUX", "UNIX"});
  else if (T.isMacOSX())
    Defines.insert(Defines.end(), {"DARWIN", "BSD", "UNIX"});
  else if (T.isOSWindows()) {
    Defines.insert(Defines.end(), {"WINDOWS", "MSWINDOWS"});
    if (T.isArch64Bit())
      Defines.push_back("WIN64");
    else if (T.getArch() == llvm::Triple::x86)
      Defines.push_back("WIN32");
  }
  if (T.getArch() == llvm::Triple::x86_64)
    Defines.insert(Defines.end(), {"CPUX86_64", "CPUAMD64", "CPU64"});
  else if (T.getArch() == llvm::Triple::aarch64)
    Defines.insert(Defines.end(), {"CPUAARCH64", "CPU64"});
  else if (T.getArch() == llvm::Triple::x86)
    Defines.insert(Defines.end(), {"CPU386", "CPUI386", "CPUX86", "CPU32"});
}

/// optimization3 item 2: on AArch64 Linux, atomics use the library's
/// `__aarch64_*` helpers, which run the LSE instructions where the CPU has
/// them and an LL/SC loop elsewhere (clang's default there). Without the
/// feature the generic CPU always gets the loop, in the program's code and in
/// the inlined runtime (reference counts: `ansistr` is a third slower). A
/// -mattr that says anything about LSE is left alone. Darwin is not changed:
/// not measured.
static void addDefaultTargetFeatures(const llvm::Triple &T,
                                     std::string &Features) {
  // 32-bit x86: reals are SSE2's, as elsewhere; the x87 rounds them otherwise.
  if (T.getArch() == llvm::Triple::x86 &&
      !llvm::StringRef(Features).contains_insensitive("sse2"))
    Features = Features.empty() ? "+sse2" : "+sse2," + Features;
  if (T.getArch() != llvm::Triple::aarch64 || !T.isOSLinux())
    return;
  llvm::StringRef F = Features;
  if (F.contains_insensitive("lse") || F.contains_insensitive("outline-atomics"))
    return;
  if (!Features.empty())
    Features += ',';
  Features += "+outline-atomics";
}

void Driver::resolveTargetCPU() {
  if (Opts.TargetCPU != "native")
    return;
  Opts.TargetCPU = llvm::sys::getHostCPUName().str();
  if (Opts.TargetFeatures.empty()) {
    char *F = LLVMGetHostCPUFeatures();
    if (F) {
      Opts.TargetFeatures = F;
      LLVMDisposeMessage(F);
    }
  }
}

/// Gives Sema the target's data layout (sizes for `SizeOf` constants).
void Driver::setDataLayout() {
  LangOpts.IncludeDirs.assign(Opts.IncludeDirs.begin(), Opts.IncludeDirs.end());
  if (auto TM = createTargetMachine(Opts.TargetTriple, Opts.OptLevel,
                                    Opts.TargetCPU, Opts.TargetFeatures, Diags))
    LangOpts.DataLayout = TM->createDataLayout().getStringRepresentation();
  LangOpts.Triple = Opts.TargetTriple;
}

bool Driver::validateTarget() {
  initializeAllLLVMTargets();
  std::string TripleStr = Opts.TargetTriple.empty()
                              ? llvm::sys::getDefaultTargetTriple()
                              : llvm::Triple::normalize(Opts.TargetTriple);
  std::string Err;
  llvm::Triple TheTriple(TripleStr);
  if (!llvm::TargetRegistry::lookupTarget(TheTriple, Err)) {
    Diags.error("unsupported target '" + llvm::Twine(TripleStr) + "': " + Err);
    return false;
  }
  if (Opts.CodeView && !TheTriple.isOSWindows()) {
    Diags.error("--debug-format=codeview is for Windows targets (this one is " +
                llvm::Twine(TripleStr) + ")");
    return false;
  }
  Opts.TargetTriple = TripleStr;
  LangOpts.Triple = TripleStr; // (for {$IF SizeOf(Pointer)}, before Sema)
  addTargetDefines(llvm::Triple(TripleStr), Opts.Defines);
  addDefaultTargetFeatures(llvm::Triple(TripleStr), Opts.TargetFeatures);
  return true;
}

int Driver::run() {
  auto Start = std::chrono::steady_clock::now();
  int Status = runCompilation();
  if (Opts.Verbose != CompilerOptions::VerboseMode::Off)
    printVerbose(Status, std::chrono::duration<double>(
                             std::chrono::steady_clock::now() - Start)
                             .count());
  if (Opts.ReportUnsafe != CompilerOptions::VerboseMode::Off)
    printUnsafeReport();
  if (Status == 0 && !Opts.WriteDeps.empty())
    writeDeps();
  return Status;
}

int Driver::runCompilation() {
  if (!Opts.ProfileBuild.empty()) {
    // (defaults the project's settings go over)
    if (!Opts.GivenOptLevel)
      Opts.OptLevel = 2;
    if (!Opts.GivenDebugFormat &&
        llvm::Triple(llvm::sys::getProcessTriple()).isOSWindows())
      Opts.CodeView = true; // what Windows profilers read
    Opts.DebugInfo = Opts.FramePointers = true;
  }
  // The project file's settings (p3.json), under the command line's.
  if (!applyProjectFile(Opts, SM, Diags))
    return 1;
  if (!Opts.CoverageFile.empty()) {
    // Every line of every routine, in one module with its line numbers.
    Opts.OptLevel = Opts.SizeLevel = 0;
    Opts.DebugInfo = Opts.KeepUnused = true;
    Opts.SeparateUnits = Opts.WholeProgram = Opts.Incremental = false;
  }
  resolveTargetCPU();
  configure();
  if (!validateOptions())
    return 1;
  if (Opts.OutputFile.empty()) // (.exe if the target, now known, is Windows)
    Opts.OutputFile = getDefaultOutputFile(Opts);
  if (!Opts.ProfileBuild.empty()) {
    if (Opts.Act != Action::EmitExe) {
      Diags.error("p3 profile runs a program, so it takes no -c, -S, --check "
                  "or --emit option");
      return 1;
    }
    if (!Opts.GivenOutput) { // never over the usual build
      llvm::StringRef Out = Opts.OutputFile;
      bool Exe = Out.ends_with_insensitive(".exe");
      Opts.OutputFile = (Exe ? Out.drop_back(4) : Out).str() + ".profile" +
                        (Exe ? ".exe" : "");
    }
    std::error_code EC;
    llvm::raw_fd_ostream OS(Opts.ProfileBuild, EC);
    if (EC) {
      Diags.error("cannot write '" + llvm::Twine(Opts.ProfileBuild) +
                  "': " + EC.message());
      return 1;
    }
    OS << Opts.OutputFile;
  }

  if (Opts.Act == Action::EmitModel)
    return emitModel() ? 0 : 1;
  if (!Opts.Generators.empty() && !runGenerators(Opts.AnalysisOnly))
    return 1;

  auto FIDOrErr = loadSource(Opts.InputFile);
  if (!FIDOrErr) {
    Diags.error("cannot open input file '" + llvm::Twine(Opts.InputFile) +
                "': " + FIDOrErr.getError().message());
    return 1;
  }

  FileID FID = *FIDOrErr;
  bool OK = runPipeline(FID);
  if (CompiletimeRestart) {
    // Compiletime constants were computed: again, on the new text (the
    // warnings given already are not repeated).
    CompiletimeRestart = false;
    SafetyMarks.clear();
    UnitsDone.clear();
    FailedUses.clear();
    ExternalLibraries.clear();
    Diags.setSkipRepeatedWarnings(true);
    auto Again = loadSource(Opts.InputFile);
    if (!Again) {
      Diags.error("cannot open input file '" + llvm::Twine(Opts.InputFile) +
                  "'");
      return 1;
    }
    OK = runPipeline(*Again);
  }
  return OK && !Diags.hasErrors() ? 0 : 1;
}

//===----------------------------------------------------------------------===//
// --verbose
//===----------------------------------------------------------------------===//

namespace {
struct FileReport {
  std::string Path;
  unsigned Lines = 0;
};
struct MarkReport {
  SafetyMark::Kind K;
  std::string Path;
  unsigned Line, Column;
  std::string Detail;
};

/// An asm block's mark: "routine|processor|syntax|registers", and "|whole"
/// if it is the routine's body.
struct AsmDetail {
  std::string Routine, CPU, Syntax;
  bool Whole;
  std::vector<std::string> Registers; ///< first "VOLATILE": those a call may
                                      ///< change
  explicit AsmDetail(llvm::StringRef Text) {
    llvm::SmallVector<llvm::StringRef, 4> Parts;
    Text.split(Parts, '|');
    Routine = Parts[0];
    CPU = Parts[1];
    Syntax = Parts[2];
    llvm::SmallVector<llvm::StringRef, 8> Regs;
    Parts[3].split(Regs, ',', -1, false);
    Whole = Parts.size() > 4;
    for (llvm::StringRef R : Regs)
      Registers.push_back(R.str());
  }
  /// asm block in 'F': x86-64, AT&T, changes EAX and EBX
  std::string text() const {
    std::string S = (Whole ? "asm routine " : "asm block in ") +
                    (Routine.empty() ? "the main code" : "'" + Routine + "'") +
                    ": " + CPU + (Syntax.empty() ? "" : ", " + Syntax) + (Whole ? ", uses " : ", changes ");
    if (Registers.empty())
      return S + "no registers";
    for (size_t I = 0; I < Registers.size(); ++I) {
      if (I)
        S += I + 1 == Registers.size() ? " and " : ", ";
      S += Registers[I] == "VOLATILE" ? "the registers a call may change"
                                      : Registers[I];
    }
    return S;
  }
  llvm::json::Array registers() const {
    llvm::json::Array A;
    for (const std::string &R : Registers)
      A.push_back(R == "VOLATILE" ? "volatile" : R);
    return A;
  }
};

unsigned countLines(llvm::StringRef Text) {
  if (Text.empty())
    return 0;
  unsigned N = static_cast<unsigned>(std::count(Text.begin(), Text.end(), '\n'));
  return Text.back() == '\n' ? N : N + 1;
}

const char *markName(SafetyMark::Kind K) {
  switch (K) {
  case SafetyMark::UnsafeBlock: return "unsafe block";
  case SafetyMark::UnsafeExpr: return "unsafe expression";
  case SafetyMark::UncheckedBlock: return "unchecked block";
  case SafetyMark::UncheckedExpr: return "unchecked expression";
  case SafetyMark::CheckedBlock: return "checked block";
  case SafetyMark::CheckedExpr: return "checked expression";
  case SafetyMark::Escape: return "escape hatch";
  case SafetyMark::External: return "external declaration";
  case SafetyMark::RangeOff: return "range checks off ({$R-})";
  case SafetyMark::OverflowOff: return "overflow checks off ({$Q-})";
  case SafetyMark::PointerMathUnchecked: return "unchecked pointer arithmetic ({$pointermath unchecked})";
  case SafetyMark::MemTrackingOff: return "allocation tracking off ({$memtracking off})";
  case SafetyMark::ChecksProved: return "checks removed: proved";
  case SafetyMark::AsmBlock: return "asm block";
  }
  return "";
}
/// The kinds of the --verbose report (the others are for --report-unsafe).
bool isVerboseKind(SafetyMark::Kind K) {
  return K <= SafetyMark::CheckedExpr || K == SafetyMark::AsmBlock;
}
/// The group of a --report-unsafe entry (a checked region turns checks on,
/// so it is not one).
const char *reliedGroup(SafetyMark::Kind K) {
  switch (K) {
  case SafetyMark::UnsafeBlock: case SafetyMark::UnsafeExpr: return "unsafe";
  case SafetyMark::UncheckedBlock: case SafetyMark::UncheckedExpr: return "unchecked";
  case SafetyMark::Escape: return "escape";
  case SafetyMark::External: return "external";
  case SafetyMark::RangeOff: return "range-off";
  case SafetyMark::OverflowOff: return "overflow-off";
  case SafetyMark::PointerMathUnchecked: return "pointermath-unchecked";
  case SafetyMark::MemTrackingOff: return "memtracking-off";
  case SafetyMark::ChecksProved: return "checks-proved";
  case SafetyMark::AsmBlock: return "asm";
  default: return nullptr;
  }
}
/// The JSON name of a kind's group: "unsafe", "unchecked", "checked", "asm".
const char *markGroup(SafetyMark::Kind K) {
  switch (K) {
  case SafetyMark::UnsafeBlock: case SafetyMark::UnsafeExpr: return "unsafe";
  case SafetyMark::UncheckedBlock: case SafetyMark::UncheckedExpr: return "unchecked";
  case SafetyMark::AsmBlock: return "asm";
  default: return "checked";
  }
}
bool markIsBlock(SafetyMark::Kind K) {
  return K == SafetyMark::UnsafeBlock || K == SafetyMark::UncheckedBlock ||
         K == SafetyMark::CheckedBlock || K == SafetyMark::AsmBlock;
}
/// The JSON reports' "form" of a mark.
const char *markForm(SafetyMark::Kind K, llvm::StringRef Detail) {
  if (K == SafetyMark::AsmBlock && AsmDetail(Detail).Whole)
    return "routine";
  return markIsBlock(K) ? "block" : "expression";
}
} // namespace

void Driver::printVerbose(int Status, double Seconds) {
  // The files read (once each) and their lines.
  std::vector<FileReport> Files;
  {
    std::set<std::string> Seen;
    for (FileID F = 1; F <= SM.getNumFiles(); ++F) {
      std::string Name = SM.getFilename(F).str();
      if (Name.empty() || llvm::StringRef(Name).ends_with(".json") ||
          !Seen.insert(Name).second)
        continue; // (the project file is not source)
      Files.push_back({Name, countLines(SM.getBufferData(F))});
    }
  }
  unsigned TotalLines = 0;
  for (const FileReport &F : Files)
    TotalLines += F.Lines;

  // The safety marks, once each (units are parsed more than once), by place.
  std::vector<MarkReport> Marks;
  {
    std::set<std::pair<const char *, int>> Seen;
    for (const SafetyMark &M : SafetyMarks) {
      if (!isVerboseKind(M.K) || !Seen.insert({M.Loc.getPointer(), M.K}).second)
        continue;
      PresumedLoc P = SM.getPresumedLoc(M.Loc);
      if (P.isValid())
        Marks.push_back({M.K, P.Filename.str(), P.Line, P.Column, M.Detail});
    }
    std::sort(Marks.begin(), Marks.end(),
              [](const MarkReport &A, const MarkReport &B) {
                return std::tie(A.Path, A.Line, A.Column, A.K) <
                       std::tie(B.Path, B.Line, B.Column, B.K);
              });
  }
  auto Count = [&](const char *Group, bool Blocks) {
    unsigned N = 0;
    for (const MarkReport &M : Marks)
      if (!std::strcmp(markGroup(M.K), Group) && markIsBlock(M.K) == Blocks)
        ++N;
    return N;
  };

  llvm::raw_ostream &OS = llvm::errs();
  if (Opts.Verbose == CompilerOptions::VerboseMode::Json) {
    llvm::json::Array FileArr, MarkArr;
    for (const FileReport &F : Files)
      FileArr.push_back(llvm::json::Object{{"path", F.Path}, {"lines", F.Lines}});
    for (const MarkReport &M : Marks) {
      llvm::json::Object O{{"kind", markGroup(M.K)},
                           {"form", markForm(M.K, M.Detail)},
                           {"file", M.Path},
                           {"line", M.Line},
                           {"column", M.Column}};
      if (M.K == SafetyMark::AsmBlock) {
        AsmDetail D(M.Detail);
        O["routine"] = D.Routine;
        O["cpu"] = D.CPU;
        O["syntax"] = D.Syntax;
        O["registers"] = D.registers();
      }
      MarkArr.push_back(std::move(O));
    }
    llvm::json::Object Totals{{"files", Files.size()},
                              {"lines", TotalLines},
                              {"warnings", Diags.getNumWarnings()},
                              {"errors", Diags.getNumErrors()},
                              {"unsafe", Count("unsafe", true) + Count("unsafe", false)},
                              {"unchecked", Count("unchecked", true) + Count("unchecked", false)},
                              {"checked", Count("checked", true) + Count("checked", false)},
                              {"asm", Count("asm", true)}};
    llvm::json::Object Root{{"p3Report", 1},
                            {"status", Status},
                            {"seconds", std::round(Seconds * 1000) / 1000},
                            {"totals", std::move(Totals)},
                            {"files", std::move(FileArr)},
                            {"safety", std::move(MarkArr)}};
    OS << llvm::json::Value(std::move(Root)) << "\n";
    return;
  }

  auto Plural = [](unsigned N, const char *One, const char *Many) {
    return std::to_string(N) + " " + (N == 1 ? One : Many);
  };
  OS << "p3: report: " << (Status == 0 ? "ok" : "failed") << ", "
     << Plural(static_cast<unsigned>(Files.size()), "file", "files") << ", "
     << Plural(TotalLines, "line", "lines") << ", "
     << Plural(Diags.getNumWarnings(), "warning", "warnings") << ", "
     << Plural(Diags.getNumErrors(), "error", "errors") << "\n";
  for (const FileReport &F : Files)
    OS << "p3:   " << F.Path << ": " << Plural(F.Lines, "line", "lines") << "\n";
  for (const char *Group : {"unsafe", "unchecked", "checked"}) {
    unsigned Blocks = Count(Group, true), Exprs = Count(Group, false);
    OS << "p3: " << Group << ": " << Plural(Blocks, "block", "blocks") << ", "
       << Plural(Exprs, "expression", "expressions") << "\n";
    for (const MarkReport &M : Marks)
      if (!std::strcmp(markGroup(M.K), Group))
        OS << "p3:   " << M.Path << ":" << M.Line << ":" << M.Column << ": "
           << markName(M.K) << "\n";
  }
  OS << "p3: asm: " << Plural(Count("asm", true), "block", "blocks") << "\n";
  for (const MarkReport &M : Marks)
    if (M.K == SafetyMark::AsmBlock)
      OS << "p3:   " << M.Path << ":" << M.Line << ":" << M.Column << ": "
         << AsmDetail(M.Detail).text() << "\n";
  char Buf[32];
  std::snprintf(Buf, sizeof Buf, "%.3f", Seconds);
  OS << "p3: time: " << Buf << " s\n";
}

/// --write-deps: the files the compilation read (the sources, the units, the
/// files {$I} includes), absolute, once each, one on each line.
void Driver::writeDeps() {
  std::set<std::string> Seen;
  std::string Text;
  for (FileID F = 1; F <= SM.getNumFiles(); ++F) {
    llvm::SmallString<256> Name(SM.getFilename(F));
    if (Name.empty() || !llvm::sys::fs::exists(Name))
      continue;
    llvm::sys::fs::make_absolute(Name);
    if (Seen.insert(std::string(Name)).second)
      Text += std::string(Name) + "\n";
  }
  std::error_code EC;
  llvm::raw_fd_ostream OS(Opts.WriteDeps, EC, llvm::sys::fs::OF_Text);
  if (EC)
    Diags.warning("cannot write '" + Opts.WriteDeps + "': " + EC.message());
  else
    OS << Text;
}

/// --audit-proofs: reads the checks `p3 verify` proved (one "path:line:col
/// kind" on each line, the path absolute).
void Driver::loadProvedChecks(CodeGenOptions &CGOpts) {
  if (Opts.AuditProofs.empty())
    return;
  CGOpts.AuditProofs = true;
  auto Buf = llvm::MemoryBuffer::getFile(Opts.AuditProofs);
  if (!Buf) {
    Diags.error("cannot read '" + Opts.AuditProofs + "': " +
                Buf.getError().message());
    return;
  }
  llvm::SmallVector<llvm::StringRef, 64> Lines;
  (*Buf)->getBuffer().split(Lines, '\n', -1, /*KeepEmpty=*/false);
  for (llvm::StringRef L : Lines) {
    L = L.rtrim('\r');
    // "path:line:col kind" -> "path:line:col:kind"
    auto [Where, Kind] = L.rsplit(' ');
    if (!Kind.empty())
      CGOpts.ProvedChecks.insert((Where + ":" + Kind).str());
  }
}

/// -felide-proved-checks: encodes the routines again, as strictly as `p3 verify
/// --write-elision` did, and looks for each script in what that wrote: a routine
/// that changed since (or whose options, types or callees did) is not in it, and
/// keeps its checks.
void Driver::loadElision(CodeGenOptions &CGOpts, ProgramDecl *Program,
                         UnitDecl *Unit, llvm::ArrayRef<UnitDecl *> Units,
                         const CheckDirectives &Directives) {
  if (Opts.ElideProved.empty())
    return;
  if (!Opts.AuditProofs.empty() || Opts.NoCheckElision) {
    Diags.error(std::string("-felide-proved-checks removes checks, and ") +
                (Opts.AuditProofs.empty() ? "-fno-check-elision"
                                          : "--audit-proofs") +
                " keeps them all: give one of them");
    return;
  }
  auto Buf = llvm::MemoryBuffer::getFile(Opts.ElideProved);
  if (!Buf) {
    Diags.error("cannot read '" + Opts.ElideProved + "'");
    return;
  }
  llvm::SmallVector<llvm::StringRef, 64> Lines;
  (*Buf)->getBuffer().split(Lines, '\n', -1, /*KeepEmpty=*/false);
  if (Lines.empty() || Lines[0].rtrim('\r') != verify::elisionHeader()) {
    Diags.warning("'" + Opts.ElideProved +
                  "' was not written by this version of 'p3 verify "
                  "--write-elision': every check is kept");
    return;
  }
  std::set<std::string> Proved;
  for (llvm::StringRef L : llvm::drop_begin(Lines))
    Proved.insert(L.split(' ').first.str());

  verify::Options VO;
  VO.OverflowChecks = Opts.OverflowChecks;
  VO.RangeChecks = Opts.RangeChecks;
  VO.Strict = true;
  std::vector<verify::Routine> Routines;
  auto Encode = [&](ProgramDecl *P, UnitDecl *U) {
    for (verify::Routine &R :
         verify::encode(P, U, SM, Directives, LangOpts, VO))
      Routines.push_back(std::move(R));
  };
  for (UnitDecl *U : Units)
    Encode(nullptr, U);
  Encode(Program, Unit);
  verify::findElidable(Routines, [&](const verify::Routine &R) {
    return Proved.count(verify::scriptHash(R)) != 0;
  });
  CGOpts.Removed = &Removed;
  for (const verify::Routine &R : Routines) {
    if (!R.Decl || !R.NotElidable.empty())
      continue;
    CodeGenOptions::ProvedRoutine &P = CGOpts.Elide[R.Decl];
    P.Constants = R.Constants;
    P.Fields = R.Fields;
    for (const verify::Obligation &O : R.Obligations)
      if (llvm::StringRef Kind = verify::checkKind(O.Message); !Kind.empty())
        P.Checks.insert(O.File + ":" + std::to_string(O.Line) + ":" +
                        std::to_string(O.Column) + ":" + Kind.str());
    if (!P.Checks.empty())
      SafetyMarks.push_back(
          {SafetyMark::ChecksProved, R.Decl->getLocation(), R.Name});
  }
}

void Driver::printUnsafeReport() {
  struct Entry {
    SafetyMark::Kind K;
    std::string Path, Detail;
    unsigned Line, Column;
  };
  std::vector<Entry> Es;
  {
    std::set<std::pair<const char *, int>> Seen;
    for (const SafetyMark &M : SafetyMarks) {
      if (!reliedGroup(M.K) || !Seen.insert({M.Loc.getPointer(), M.K}).second)
        continue;
      // (an external declaration is listed once, by its own mark)
      if (M.K == SafetyMark::Escape &&
          llvm::StringRef(M.Detail).starts_with("external "))
        continue;
      PresumedLoc P = SM.getPresumedLoc(M.Loc);
      if (!P.isValid())
        continue;
      // (left out: a file whose path starts with an --report-unsafe-exclude
      // text, or has it after a '/')
      // (a backslash is a slash, for Windows paths)
      bool Excluded = false;
      std::string Path = P.Filename.str();
      std::replace(Path.begin(), Path.end(), '\\', '/');
      for (std::string X : Opts.ReportUnsafeExclude) {
        std::replace(X.begin(), X.end(), '\\', '/');
        if (!X.empty() &&
            (llvm::StringRef(Path).starts_with(X) ||
             llvm::StringRef(Path).contains(llvm::StringRef("/" + X))))
          Excluded = true;
      }
      if (!Excluded)
        Es.push_back({M.K, P.Filename.str(), M.Detail, P.Line, P.Column});
    }
    std::sort(Es.begin(), Es.end(), [](const Entry &A, const Entry &B) {
      return std::tie(A.Path, A.Line, A.Column, A.K) <
             std::tie(B.Path, B.Line, B.Column, B.K);
    });
  }
  std::vector<const char *> Groups = {
      "unsafe",       "unchecked",             "escape",         "external",
      "range-off",    "overflow-off",          "pointermath-unchecked",
      "memtracking-off", "asm"};
  if (!Opts.ElideProved.empty())
    Groups.push_back("checks-proved");
  auto Count = [&](const char *G) {
    unsigned N = 0;
    for (const Entry &E : Es)
      N += !std::strcmp(reliedGroup(E.K), G);
    return N;
  };
  const char *Safe = Opts.Safe == SafeLevel::Standard  ? "standard"
                     : Opts.Safe == SafeLevel::Checked ? "checked"
                                                       : "verified";
  const char *Track = !Opts.MemTracking ? "auto"
                      : *Opts.MemTracking == CompilerOptions::MemTrackingMode::On
                          ? "on"
                      : *Opts.MemTracking == CompilerOptions::MemTrackingMode::Off
                          ? "off"
                          : "auto";
  llvm::raw_ostream &OS = llvm::errs();
  if (Opts.ReportUnsafe == CompilerOptions::VerboseMode::Json) {
    llvm::json::Array Arr;
    for (const Entry &E : Es) {
      llvm::json::Object O{{"kind", reliedGroup(E.K)},
                           {"file", E.Path},
                           {"line", E.Line},
                           {"column", E.Column}};
      if (isVerboseKind(E.K))
        O["form"] = markForm(E.K, E.Detail);
      if (E.K == SafetyMark::AsmBlock)
        O["detail"] = AsmDetail(E.Detail).text();
      else if (!E.Detail.empty())
        O["detail"] = E.Detail;
      Arr.push_back(std::move(O));
    }
    llvm::json::Object Totals;
    for (const char *G : Groups)
      Totals[G] = Count(G);
    Totals["all"] = Es.size();
    llvm::json::Object Options{{"safe", Safe},
                               {"memtracking", Track},
                               {"rangeChecks", Opts.RangeChecks},
                               {"overflowChecks", Opts.OverflowChecks}};
    llvm::json::Object Root{{"p3UnsafeReport", 1},
                            {"options", std::move(Options)},
                            {"totals", std::move(Totals)},
                            {"entries", std::move(Arr)}};
    OS << llvm::json::Value(std::move(Root)) << "\n";
    return;
  }
  OS << "p3: unsafe report: " << Es.size()
     << (Es.size() == 1 ? " entry" : " entries") << " (safe=" << Safe
     << ", range checks " << (Opts.RangeChecks ? "on" : "off")
     << ", overflow checks " << (Opts.OverflowChecks ? "on" : "off")
     << ", memtracking " << Track << ")\n";
  for (const Entry &E : Es) {
    OS << "p3:   " << E.Path << ":" << E.Line << ":" << E.Column << ": "
       << reliedGroup(E.K) << ": "
       << (E.K == SafetyMark::Escape     ? E.Detail
           : E.K == SafetyMark::AsmBlock ? AsmDetail(E.Detail).text()
                                         : std::string(markName(E.K)));
    if (E.K == SafetyMark::ChecksProved)
      OS << " (" << E.Detail << ")";
    OS << "\n";
  }
  OS << "p3: totals:";
  for (const char *G : Groups)
    OS << " " << G << " " << Count(G) << (G == Groups.back() ? "" : ",");
  OS << "\n";
}

/// Opens Opts.OutputFile for a text dump, reporting failures.
static std::unique_ptr<llvm::raw_fd_ostream>
openTextOutput(llvm::StringRef Path, DiagnosticsEngine &Diags) {
  std::error_code EC;
  auto OS = std::make_unique<llvm::raw_fd_ostream>(Path, EC,
                                                   llvm::sys::fs::OF_Text);
  if (EC) {
    Diags.error("cannot open output file '" + Path + "': " + EC.message());
    return nullptr;
  }
  return OS;
}

bool Driver::runPipeline(FileID FID) {
  // --- M1: lexing ---------------------------------------------------------
  if (Opts.Act == Action::EmitTokens) {
    auto OS = openTextOutput(Opts.OutputFile, Diags);
    if (!OS)
      return false;
    dumpTokens(FID, *OS);
    return true;
  }

  // --- M2: parsing --------------------------------------------------------
  ASTContext Ctx(Strings);
  CheckDirectives Directives;
  for (const std::string &N : Sema(Ctx, Diags, LangOpts).standardNames())
    PredeclaredNames.insert(N);
  Lexer Lex(SM, FID, Diags, Strings, LangOpts);
  if (LangOpts.DelphiFiles)
    Lex.startInDelphiMode();
  prepareLexer(Lex, Directives);
  Parser P(Lex, Diags, Ctx);
  prepareParser(P, Ctx, Directives);
  if (P.startsWithUnit())
    return compileUnit(P, FID, Ctx, Directives);
  ProgramDecl *Program = P.parseProgram();
  if (P.getLexer().delphiMode())
    DelphiFiles.insert(FID);
  llvm::SmallVector<UnitDecl *, 4> Units;
  if (!Diags.hasErrors() || (Opts.AnalysisOnly && Opts.TolerantAnalysis))
    loadUnits(Program->getUses(), Ctx, Directives, Units, nullptr,
              Opts.SeparateUnits);

  if (Opts.Act == Action::EmitParseTree) { // the parser alone (S5)
    auto OS = openTextOutput(Opts.OutputFile, Diags);
    if (!OS)
      return false;
    printParseTree(*Program, Units, SM, *OS);
    return true;
  }

  // --- compiletime constants: computed, then parsed again (not for a
  // dump: --emit-ast leaves them as calls) -------------------------------
  setDataLayout();
  LangOpts.CompiletimeDeferred =
      Opts.Act == Action::EmitAST || Opts.AnalysisOnly;
  if (!Diags.hasErrors() && Opts.Act != Action::EmitAST &&
      !Opts.AnalysisOnly) {
    bool Restart = false;
    if (!evaluateCompiletime(Program, Units, Restart))
      return false;
    if (Restart) {
      CompiletimeRestart = true;
      return true;
    }
  }

  // --- M4: semantic analysis (skipped after syntax errors) ---------------
  bool SyntaxOK = !Diags.hasErrors();
  auto Reparse = [&](const RoutineDecl *G) {
    return Parser(Lex, Diags, Ctx).reparseGeneric(G);
  };
  auto ReparseType = [&](const TypeDecl *G,
                         llvm::SmallVectorImpl<Decl *> &Methods) {
    return Parser(Lex, Diags, Ctx).reparseGenericType(G, Methods);
  };
  bool Tolerant = Opts.AnalysisOnly && Opts.TolerantAnalysis && !SyntaxOK;
  bool SemaOK = SyntaxOK && !Diags.hasErrors() &&
                Sema(Ctx, Diags, LangOpts, Reparse, ReparseType, &Directives)
                    .check(*Program, Units, Opts.SeparateUnits);
  if (Tolerant) { // the syntax errors are the report; Sema only annotates
    Diags.setMuted(true);
    Sema(Ctx, Diags, LangOpts, Reparse, ReparseType, &Directives)
        .check(*Program, Units, Opts.SeparateUnits);
    Diags.setMuted(false);
  }

  if (OnAnalyzed && (SyntaxOK || Tolerant)) {
    std::vector<std::string> UnitDirs = unitSearchDirs();
    OnAnalyzed({Program, Units, SM, Ctx, Diags, LangOpts, UnitDirs, SplicedIn});
  }

  if (Opts.Act == Action::EmitAST) {
    // Dump even after errors: a partial tree helps debugging. Types are
    // shown when Sema ran.
    auto OS = openTextOutput(Opts.OutputFile, Diags);
    if (!OS)
      return false;
    printAST(*Program, SM, *OS);
    return true;
  }
  if (!SemaOK)
    return false;
  if (Opts.Act == Action::Check)
    return true;
  if (Opts.Act == Action::EmitSMT)
    return emitSmt(Program, nullptr, Directives);

  // --- M3: code generation ------------------------------------------------

  // Linking for another target needs the runtime built for it.
  if (Opts.Act == Action::EmitExe && !isHostTriple(Opts.TargetTriple)) {
    if (!haveRuntimeLibrary(Opts.TargetTriple)) {
      Diags.error("no Pascal runtime for target '" +
                  llvm::Twine(Opts.TargetTriple) +
                  "' (configure p3 with -DP3_CROSS_TARGETS=" +
                  runtimeTargetName(Opts.TargetTriple) +
                  "); -c, -S and --emit-llvm work without it");
      return false;
    }
  }

  auto TM = createTargetMachine(Opts.TargetTriple, Opts.OptLevel, Opts.TargetCPU,
                                Opts.TargetFeatures, Diags);
  if (!TM)
    return false;

  llvm::LLVMContext LLVMCtx;
  CodeGenOptions CGOpts;
  CGOpts.RangeChecks = Opts.RangeChecks;
  CGOpts.OverflowChecks = Opts.OverflowChecks;
  CGOpts.Assertions = Opts.Assertions;
  CGOpts.Contracts = Opts.Contracts;
  if (Opts.MemTracking &&
      *Opts.MemTracking != CompilerOptions::MemTrackingMode::Auto)
    CGOpts.MemTracking =
        *Opts.MemTracking == CompilerOptions::MemTrackingMode::On;
  CGOpts.FastMath = Opts.FastMath;
  CGOpts.FramePointers = Opts.FramePointers;
  CGOpts.TargetCPU = Opts.TargetCPU;
  CGOpts.TargetFeatures = Opts.TargetFeatures;
  CGOpts.Directives = &Directives;
  CGOpts.DebugInfo = Opts.DebugInfo;
  CGOpts.CodeView = Opts.CodeView;
  CGOpts.OptLevel = Opts.OptLevel;
  CGOpts.SizeLevel = Opts.SizeLevel;
  CGOpts.ProfileInstrGenerate = Opts.ProfileInstrGenerate;
  CGOpts.ProfileInstrUse = Opts.ProfileInstrUse;
  CGOpts.ZeroInit = Opts.ZeroInit.value_or(Opts.OptLevel == 0);
  CGOpts.KeepUnused = Opts.KeepUnused;
  CGOpts.NoCheckElision = Opts.NoCheckElision;
  AsmUses.clear();
  CGOpts.AsmUses = &AsmUses;
  loadProvedChecks(CGOpts);
  loadElision(CGOpts, Program, nullptr, Units, Directives);
  CGOpts.SeparateUnits = Opts.SeparateUnits;

  // Separately compiled units: their objects, next to their sources.
  std::vector<std::string> UnitObjects;
  if (Opts.Incremental && Opts.SeparateUnits && Opts.Act != Action::Check &&
      !buildUnits(Opts, Units, SM, Diags))
    return false;
  if (Opts.SeparateUnits) {
    // The program's units, and those that only implementations use (their
    // initialization is called too).
    std::vector<std::pair<std::string, std::string>> Sources;
    std::set<std::string> Seen;
    for (UnitDecl *U : Units) {
      Sources.emplace_back(U->getName().Spelling.str(), unitSourcePath(U, SM));
      Seen.insert(U->getName().Name.str());
    }
    std::vector<std::string> Dirs = unitSearchDirs();
    for (size_t I = 0; I < Sources.size(); ++I)
      for (auto &Dep : unitDependencies(Sources[I].second, Dirs))
        if (Seen.insert(llvm::StringRef(Dep.first).lower()).second)
          Sources.push_back(Dep);
    for (const auto &[Name, Source] : Sources) {
      llvm::SmallString<256> Obj(Source);
      llvm::sys::path::replace_extension(Obj, "o");
      // The library's units are compiled for the host only.
      if (!isHostTriple(Opts.TargetTriple) &&
          llvm::sys::path::parent_path(Obj) == findUnitLibrary()) {
        if (Opts.Act == Action::EmitExe) {
          Diags.error("unit '" + Name +
                      "' of p3's library is compiled for the host only; build "
                      "for '" + Opts.TargetTriple + "' without -fseparate-units");
          return false;
        }
        continue;
      }
      if (!llvm::sys::fs::exists(Obj)) {
        if (Opts.Act == Action::EmitExe) {
          Diags.error("cannot find '" + Obj + "', the object file of unit '" +
                      Name + "'; compile the unit with -c");
          return false;
        }
        continue; // -c/-S/--emit-llvm: the object is only needed to link
      }
      UnitObjects.push_back(std::string(Obj));
    }
  }

  for (UnitDecl *U : Units) {
    collectExternalLibraries(U->getInterface());
    collectExternalLibraries(U->getImplementation());
  }
  collectExternalLibraries(Program->getBlock());

  CodeGenOptions::KeptLocals Kept;
  if (Opts.ReportKeptLocals)
    CGOpts.Kept = &Kept;
  auto M = generateModule(*Program, Units, SM, LangOpts, CGOpts, LLVMCtx, *TM,
                          SM.getFilename(FID));
  if (Opts.ReportKeptLocals)
    reportKeptLocals(Kept);
  return finishModule(*M, *TM, UnitObjects);
}

void Driver::collectExternalLibraries(Block *B) {
  if (!B)
    return;
  for (Decl *D : B->getDecls()) {
    llvm::StringRef L;
    if (auto *R = llvm::dyn_cast<RoutineDecl>(D); R && R->isExternal())
      L = R->getLibraryName();
    else if (auto *V = llvm::dyn_cast<VarDecl>(D); V && V->isExternal())
      L = V->getLibraryName();
    // StdCLib (classic Mac OS's C library, named by Free Pascal's sources):
    // the C library, linked anyway.
    if (L.empty() || L.equals_insensitive("stdclib"))
      continue;
    std::string Lib = L.contains('.') || L.contains('/') ? ":" + L.str() : L.str();
    if (!llvm::is_contained(ExternalLibraries, Lib))
      ExternalLibraries.push_back(Lib);
  }
}

bool Driver::emitSmt(ProgramDecl *Program, UnitDecl *Unit,
                     const CheckDirectives &Directives) {
  verify::Options VO;
  VO.OverflowChecks = Opts.OverflowChecks;
  VO.ChecksOnly = Opts.VerifyChecksOnly;
  VO.RangeChecks = Opts.RangeChecks;
  VO.Strict = Opts.VerifyStrict;
  std::vector<verify::Routine> Routines =
      verify::encode(Program, Unit, SM, Directives, LangOpts, VO);
  if (OnVerify) {
    OnVerify(Routines);
    return true;
  }
  auto OS = openTextOutput(Opts.OutputFile, Diags);
  if (!OS)
    return false;
  for (const verify::Routine &R : Routines)
    verify::printSmtLib(R, *OS);
  return true;
}

bool Driver::compileUnit(Parser &P, FileID FID, ASTContext &Ctx,
                         CheckDirectives &Directives) {
  if (Opts.Act == Action::EmitParseTree || Opts.Act == Action::EmitAST) {
    Diags.error("'" + llvm::Twine(Opts.InputFile) +
                "' is a unit; --emit-parse-tree and --emit-ast need a program");
    return false;
  }
  UnitDecl *Unit = P.parseUnit();
  if (P.getLexer().delphiMode())
    DelphiFiles.insert(FID);
  if (!Unit || (Diags.hasErrors() &&
                !(Opts.AnalysisOnly && Opts.TolerantAnalysis)))
    return false;
  // An object that is what this compile would write is left as it is: the
  // unit, the flags and the interfaces it was built against are the same,
  // so what links it need not be redone either. (--report-checks and
  // --report-kept-locals need the compile, for what they list.)
  llvm::StringRef UnitSource = SM.getBufferData(FID);
  bool Stampable = Opts.Act == Action::EmitObj && Opts.OutputFile != "-" &&
                   !Opts.AnalysisOnly && Opts.Generators.empty() &&
                   SplicedIn.empty() && stampable(UnitSource);
  std::string Flags = objectFlags(Opts);
  std::string ObjectStamp =
      hashHex(interfaceHash((UnitSource + std::string(1, '\0') + Flags).str()));
  llvm::SmallVector<std::string, 4> StampDirs{
      llvm::sys::path::parent_path(Opts.InputFile).str()};
  StampDirs.append(Opts.IncludeDirs.begin(), Opts.IncludeDirs.end());
  StampDirs.push_back(findUnitLibrary());
  if (Stampable && !Opts.ReportChecks && !Opts.ReportKeptLocals &&
      llvm::sys::fs::exists(Opts.OutputFile)) {
    llvm::SmallString<256> OutP3I(Opts.OutputFile);
    llvm::sys::path::replace_extension(OutP3I, "p3i");
    if (objectCurrent(OutP3I, UnitSource, Flags, StampDirs)) {
      return true;
    }
  }
  llvm::SmallVector<Identifier, 8> Uses(Unit->getInterfaceUses());
  Uses.append(Unit->getImplementationUses().begin(),
              Unit->getImplementationUses().end());
  llvm::SmallVector<UnitDecl *, 4> Deps;
  // (an analysis reads the sources, which the editor's unsaved text stands in
  // for; a proof needs the contracts, which are written in the implementations)
  bool Whole = Opts.Act == Action::EmitSMT;
  loadUnits(Uses, Ctx, Directives, Deps, Unit, !Opts.AnalysisOnly && !Whole);
  setDataLayout();
  LangOpts.CompiletimeDeferred = Opts.AnalysisOnly;
  if (!Diags.hasErrors() && !Opts.AnalysisOnly) {
    bool Restart = false;
    if (!evaluateCompiletime(Unit, Deps, Restart))
      return false;
    if (Restart) {
      CompiletimeRestart = true;
      return true;
    }
  }
  auto Reparse = [&](const RoutineDecl *G) {
    return Parser(P.getLexer(), Diags, Ctx).reparseGeneric(G);
  };
  auto ReparseType = [&](const TypeDecl *G,
                         llvm::SmallVectorImpl<Decl *> &Methods) {
    return Parser(P.getLexer(), Diags, Ctx).reparseGenericType(G, Methods);
  };
  bool SyntaxOK = !Diags.hasErrors();
  bool UnitOK = SyntaxOK &&
                Sema(Ctx, Diags, LangOpts, Reparse, ReparseType, &Directives)
                    .checkUnit(*Unit, Deps, Whole);
  bool TolerantUnit = Opts.AnalysisOnly && Opts.TolerantAnalysis && !SyntaxOK;
  if (TolerantUnit) {
    Diags.setMuted(true);
    Sema(Ctx, Diags, LangOpts, Reparse, ReparseType, &Directives)
        .checkUnit(*Unit, Deps);
    Diags.setMuted(false);
  }
  if (OnAnalyzed && (SyntaxOK || TolerantUnit)) {
    std::vector<std::string> UnitDirs = unitSearchDirs();
    OnAnalyzed({Unit, Deps, SM, Ctx, Diags, LangOpts, UnitDirs, SplicedIn});
  }
  if (!UnitOK)
    return false;
  if (Opts.Act == Action::Check)
    return true;
  if (Opts.Act == Action::EmitSMT)
    return emitSmt(nullptr, Unit, Directives);
  // The interface file, next to the object and next to the source; the
  // object's stamp goes into it once the object is written.
  auto WriteInterfaces = [&](llvm::StringRef Stamp) {
    if (Opts.Act != Action::EmitObj || Opts.OutputFile == "-")
      return;
    llvm::StringRef Source = SM.getBufferData(FID);
    llvm::SmallString<256> P3I(Opts.OutputFile);
    llvm::sys::path::replace_extension(P3I, "p3i");
    writeInterfaceFile(*Unit, Deps, Source, StampDirs, Ctx.EmbeddedFiles, P3I, Stamp,
                       LangOpts.DelphiFiles, Diags);
    llvm::SmallString<256> SrcP3I(SM.getFilename(FID));
    llvm::sys::path::replace_extension(SrcP3I, "p3i");
    if (SrcP3I != P3I)
      writeInterfaceFile(*Unit, Deps, Source, StampDirs, Ctx.EmbeddedFiles, SrcP3I, Stamp,
                       LangOpts.DelphiFiles, Diags);
  };
  WriteInterfaces("");
  if (Opts.Act == Action::EmitExe) {
    Diags.error("'" + llvm::Twine(Opts.InputFile) +
                "' is a unit: compile it with -c, -S or --emit-llvm and link "
                "it into a program built with -fseparate-units");
    return false;
  }
  auto TM = createTargetMachine(Opts.TargetTriple, Opts.OptLevel, Opts.TargetCPU,
                                Opts.TargetFeatures, Diags);
  if (!TM)
    return false;
  llvm::LLVMContext LLVMCtx;
  CodeGenOptions CGOpts;
  CGOpts.RangeChecks = Opts.RangeChecks;
  CGOpts.OverflowChecks = Opts.OverflowChecks;
  CGOpts.Assertions = Opts.Assertions;
  CGOpts.Contracts = Opts.Contracts;
  if (Opts.MemTracking &&
      *Opts.MemTracking != CompilerOptions::MemTrackingMode::Auto)
    CGOpts.MemTracking =
        *Opts.MemTracking == CompilerOptions::MemTrackingMode::On;
  CGOpts.FastMath = Opts.FastMath;
  CGOpts.FramePointers = Opts.FramePointers;
  CGOpts.TargetCPU = Opts.TargetCPU;
  CGOpts.TargetFeatures = Opts.TargetFeatures;
  CGOpts.Directives = &Directives;
  CGOpts.DebugInfo = Opts.DebugInfo;
  CGOpts.CodeView = Opts.CodeView;
  CGOpts.OptLevel = Opts.OptLevel;
  CGOpts.SizeLevel = Opts.SizeLevel;
  CGOpts.ProfileInstrGenerate = Opts.ProfileInstrGenerate;
  CGOpts.ProfileInstrUse = Opts.ProfileInstrUse;
  CGOpts.ZeroInit = Opts.ZeroInit.value_or(Opts.OptLevel == 0);
  CGOpts.KeepUnused = Opts.KeepUnused;
  CGOpts.NoCheckElision = Opts.NoCheckElision;
  AsmUses.clear();
  CGOpts.AsmUses = &AsmUses;
  loadProvedChecks(CGOpts);
  loadElision(CGOpts, nullptr, Unit, {}, Directives);
  CGOpts.SeparateUnits = true;
  CodeGenOptions::KeptLocals Kept;
  if (Opts.ReportKeptLocals)
    CGOpts.Kept = &Kept;
  auto M = generateUnitModule(*Unit, Deps, SM, LangOpts, CGOpts, LLVMCtx, *TM,
                              SM.getFilename(FID));
  if (Opts.ReportKeptLocals)
    reportKeptLocals(Kept);
  // At -O1+ leave the unit's IR next to its object: a program compiled with
  // -fseparate-units links it before optimizing, to inline inline routines
  // (item 17), or with -fwhole-program in place of the object. Any other
  // compile of the object removes an earlier IR file, which would no
  // longer match it: an IR file present is always the object's.
  if (Opts.Act == Action::EmitObj && Opts.OutputFile != "-") {
    llvm::SmallString<256> IRPath(Opts.OutputFile);
    llvm::sys::path::replace_extension(IRPath, "ll");
    if (Opts.OptLevel > 0)
      writeModuleIR(*M, IRPath, Diags);
    else
      llvm::sys::fs::remove(IRPath);
  }
  bool Done = finishModule(*M, *TM, {});
  if (Done && Stampable)
    WriteInterfaces(ObjectStamp);
  return Done;
}

/// -fwhole-program: the IR next to each unit's object (Path.o -> Path.ll),
/// in IRs. Every unit needs one, since a unit left as an object would refer
/// to symbols the others made internal: otherwise a warning, and false
/// (the units link as objects).
bool Driver::wholeProgramIRs(llvm::ArrayRef<std::string> UnitObjects,
                             std::vector<std::string> &IRs) {
  for (const std::string &Obj : UnitObjects) {
    llvm::SmallString<256> IR(Obj);
    llvm::sys::path::replace_extension(IR, "ll");
    if (!llvm::sys::fs::exists(IR)) {
      Diags.warning("-fwhole-program: '" + IR +
                    "' is missing (compile the unit with -c at -O1 or "
                    "higher); the units are linked as objects");
      return false;
    }
    IRs.push_back(std::string(IR));
  }
  return true;
}

bool Driver::finishModule(llvm::Module &Mod, llvm::TargetMachine &TMRef,
                          llvm::ArrayRef<std::string> UnitObjects) {
  llvm::Module *M = &Mod;
  llvm::TargetMachine *TM = &TMRef;
  if (!verifyModule(*M, Diags) ||
      !checkAsm(AsmUses, *TM, M->getContext(), Diags))
    return false;
  // (the IR of such code is fine to print: only generating code stops)
  if (std::string Fn = Opts.Act == Action::EmitLLVM
                           ? std::string()
                           : scalableVectorsWithoutSVE(*M);
      !Fn.empty()) {
    Diags.error(Fn);
    return false;
  }
  // At -O0 the module stays as generated: LLVM's O0 pipeline would only
  // run target-registered passes (AArch64 adds a loop pass whose
  // LoopSimplify reshapes loops), making -O0 IR differ between targets
  // and from the self-hosted compiler's (SELFHOST.md S10).
  // (-fwhole-program: the units' code is linked as IR, not as objects.)
  llvm::ArrayRef<std::string> LinkObjects = UnitObjects;
  if (!Opts.CoverageFile.empty())
    instrumentCoverage(*M, Opts.CoverageFile);
  // (a profile's counters are added by the pipeline, at -O0 too)
  bool Profiled = !Opts.ProfileInstrGenerate.empty() ||
                  !Opts.ProfileInstrUse.empty();
  // (asked before the optimizer, which inlines the call away)
  bool HeapDebug = M->getFunction("__pas_heap_stats_debug") != nullptr;
  if (Opts.OptLevel > 0 || Profiled) {
    std::vector<std::string> UnitIRs;
    if (Opts.WholeProgram && !UnitObjects.empty() &&
        wholeProgramIRs(UnitObjects, UnitIRs)) {
      if (!linkUnitIRWhole(*M, UnitIRs, Diags))
        return false;
      LinkObjects = {};
    } else if (!UnitObjects.empty())
      linkUnitIR(*M, UnitObjects, Diags);
    // The runtime's IR is built for the host.
    if (Opts.InlineRuntime &&
        llvm::Triple(Opts.TargetTriple) ==
            llvm::Triple(llvm::sys::getDefaultTargetTriple()))
      linkRuntimeIR(*M, findRuntimeIR(), Opts.TargetCPU, Opts.TargetFeatures,
                    Diags, Opts.InternalizeRuntime);
    lowerTargetBuiltins(*M, *TM);
    optimizeModule(*M, *TM, Opts.OptLevel, Opts.SizeLevel,
                   Opts.ProfileInstrGenerate, Opts.ProfileInstrUse,
                   !Opts.NoCheckElision);
  } else if (Opts.Act != Action::EmitLLVM) { // (the IR as written, at -O0)
    lowerTargetBuiltins(*M, *TM);
  }
  if (Opts.ReportChecks && Opts.Act != Action::EmitLLVM) {
    for (const auto &[File, Line, Column, Message] : Removed)
      llvm::errs() << File << ':' << Line << ':' << Column
                   << ": check removed: proved: " << Message << '\n';
    if (!Opts.ElideProved.empty())
      llvm::errs() << "p3: " << Removed.size()
                   << (Removed.size() == 1 ? " check" : " checks")
                   << " removed: proved\n";
    reportChecks(*M, llvm::errs());
  }

  // After the optimizer: the runtime's routines linked into the module too.
  addUnwindTables(*M);
  if (Opts.Act != Action::EmitLLVM || Opts.OptLevel > 0)
    fixAsmFrames(*M);
  // ({$heapstats debug} records where every block was allocated; macOS walks
  // the chain of frame pointers for that)
  if (HeapDebug || Opts.FramePointers)
    keepFramePointers(*M);

  switch (Opts.Act) {
  case Action::EmitLLVM:
    return emitOutput(*M, *TM, OutputKind::LLVMIR, Opts.OutputFile, Diags);
  case Action::EmitAsm:
    return emitOutput(*M, *TM, OutputKind::Assembly, Opts.OutputFile, Diags);
  case Action::EmitObj:
    return emitOutput(*M, *TM, OutputKind::Object, Opts.OutputFile, Diags);
  case Action::EmitExe:
    break;
  default:
    llvm_unreachable("dump actions handled above");
  }

  // Executable: object file in a temp dir, then link.
  llvm::SmallString<128> ObjPath;
  if (std::error_code EC =
          llvm::sys::fs::createTemporaryFile("p3", "o", ObjPath)) {
    Diags.error("cannot create temporary file: " + EC.message());
    return false;
  }
  llvm::FileRemover RemoveObj(ObjPath);
  if (!emitOutput(*M, *TM, OutputKind::Object, ObjPath, Diags))
    return false;
  std::vector<std::string> Libraries = Opts.Libraries;
  if (!Opts.ProfileInstrGenerate.empty()) {
    std::string ProfileRuntime = findProfileRuntimeLibrary();
    if (ProfileRuntime.empty()) {
      Diags.error("cannot find the profile runtime (libclang_rt.profile) "
                  "next to LLVM's libraries; set P3_PROFILE_RUNTIME");
      return false;
    }
    Libraries.push_back(ProfileRuntime);
  }
  Libraries.insert(Libraries.end(), ExternalLibraries.begin(),
                   ExternalLibraries.end());
  return linkExecutable(ObjPath, LinkObjects, Opts.OutputFile, Opts.LibraryDirs,
                        Libraries, Opts.TargetTriple, Diags, Opts.DebugInfo,
                        Opts.CodeView);
}

Driver::~Driver() = default;

void Driver::prepareLexer(Lexer &L, CheckDirectives &Directives) {
  L.setDirectives(&Directives);
  Directives.setMarks(&SafetyMarks);
  L.setIncludeSupport(SM, Opts.IncludeDirs);
  L.setDefines(Opts.Defines);
  L.setPredeclared(&PredeclaredNames);
}

void Driver::prepareParser(Parser &P, ASTContext &Ctx,
                           CheckDirectives &Directives) {
  // declared(NAME) after a uses clause: the units' names and those of their
  // interfaces (an enumeration's values too).
  P.enableDeclared([this, &Ctx, &Directives](llvm::ArrayRef<Identifier> Uses,
                                             llvm::StringRef Self) {
    if (!Self.empty()) // (being parsed; a unit it uses may use it)
      UnitsDone.try_emplace(Self, nullptr);
    if (unitsAllowed(Uses))
      for (const Identifier &U : Uses)
        loadUnit(U, Ctx, Directives, Opts.SeparateUnits);
    std::vector<std::string> Names;
    for (const Identifier &U : Uses) {
      Names.push_back(U.Name.str());
      UnitDecl *Unit = UnitsDone.lookup(U.Name);
      if (!Unit)
        continue;
      for (Decl *D : Unit->getInterface()->getDecls()) {
        Names.push_back(D->getName().Name.str());
        if (auto *TD = llvm::dyn_cast<TypeDecl>(D))
          if (auto *ES = llvm::dyn_cast_or_null<EnumTypeSpec>(TD->getTypeSpec()))
            for (const Identifier &V : ES->getNames())
              Names.push_back(V.Name.str());
      }
    }
    return Names;
  });
}

bool Driver::unitsAllowed(llvm::ArrayRef<Identifier> Uses) {
  if (Uses.empty() || LangOpts.Mode != LangMode::ISO)
    return true;
  Diags.error(Uses[0].Loc, "units are a Turbo/Free Pascal extension; use --mode=tp");
  return false;
}

void Driver::loadUnits(llvm::ArrayRef<Identifier> Uses, ASTContext &Ctx,
                       CheckDirectives &Directives,
                       llvm::SmallVectorImpl<UnitDecl *> &Ordered,
                       UnitDecl *Self, bool InterfacesOnly) {
  if (!unitsAllowed(Uses))
    return;
  if (Self)
    UnitsDone[Self->getName().Name] = Self;
  auto Circular = [&](const Identifier &U) {
    Diags.error(U.Loc, "circular unit reference to '" + U.Spelling + "'",
                {U.getRange()});
  };
  // Interfaces: true while the units that one uses are looked at.
  llvm::DenseMap<UnitDecl *, bool> Interfaces;
  std::function<void(UnitDecl *)> CheckInterface = [&](UnitDecl *U) {
    Interfaces[U] = true;
    for (const Identifier &Dep : U->getInterfaceUses())
      if (UnitDecl *D = UnitsDone.lookup(Dep.Name)) {
        if (auto It = Interfaces.find(D); It == Interfaces.end())
          CheckInterface(D);
        else if (It->second)
          Circular(Dep);
      }
    Interfaces[U] = false;
  };
  llvm::DenseSet<UnitDecl *> Visited;
  std::function<void(const Identifier &)> Visit;
  auto VisitUses = [&](UnitDecl *U) {
    Visited.insert(U);
    if (!Interfaces.count(U))
      CheckInterface(U);
    for (const Identifier &Dep : U->getInterfaceUses())
      Visit(Dep);
    if (InterfacesOnly && U != Self)
      return;
    for (const Identifier &Dep : U->getImplementationUses())
      if (Dep.Name == U->getName().Name)
        Circular(Dep);
      else
        Visit(Dep);
  };
  Visit = [&](const Identifier &Name) {
    loadUnit(Name, Ctx, Directives, InterfacesOnly);
    UnitDecl *U = UnitsDone.lookup(Name.Name);
    if (!U || Visited.count(U))
      return;
    VisitUses(U);
    Ordered.push_back(U);
  };
  if (Self) {
    for (const Identifier &U : Self->getInterfaceUses())
      loadUnit(U, Ctx, Directives, InterfacesOnly);
    VisitUses(Self);
  } else {
    for (const Identifier &U : Uses)
      Visit(U);
  }
}

std::vector<std::string> Driver::unitSearchDirs() const {
  std::vector<std::string> Dirs{llvm::sys::path::parent_path(Opts.InputFile).str()};
  Dirs.insert(Dirs.end(), Opts.IncludeDirs.begin(), Opts.IncludeDirs.end());
  Dirs.push_back(findUnitLibrary());
  return Dirs;
}

void Driver::loadUnit(const Identifier &U, ASTContext &Ctx,
                      CheckDirectives &Directives, bool InterfacesOnly) {
  // (a use that failed to load is not tried again when the units are
  // loaded once more, after an early load for declared(NAME))
  if (UnitsDone.count(U.Name) || FailedUses.count(U.Loc.getPointer()) ||
      Diags.shouldStop())
    return;
  UnitsDone[U.Name] = nullptr;
  // Search the input's directory, -I directories, then the unit library.
  std::vector<std::string> Dirs = unitSearchDirs();
  std::string Found;
  for (const std::string &Dir : Dirs) {
    for (std::string Base : {U.Name.str(), U.Spelling.str()})
      for (const char *Ext : {".pas", ".pp"}) {
        llvm::SmallString<256> Path(Dir);
        llvm::sys::path::append(Path, Base + Ext);
        // (or only in the editor, not yet on disk)
        if (Found.empty() && (llvm::sys::fs::exists(Path) || SM.hasOverlay(Path)))
          Found = std::string(Path);
      }
  }
  if (Found.empty()) {
    UnitsDone.erase(U.Name);
    FailedUses.insert(U.Loc.getPointer());
    // objfpc: Exception and its kin are predeclared, so `uses sysutils`
    // works without the library.
    if (LangOpts.ObjKeywords && U.Name == "sysutils")
      return;
    Diags.error(U.Loc,
                "cannot find unit '" + U.Spelling + "' (looked for " +
                    U.Name + ".pas next to the program, in -I directories "
                    "and in p3's unit library)",
                {U.getRange()});
    return;
  }
  const std::string Source = Found;
  if (InterfacesOnly) {
    llvm::SmallString<256> P3I(Found);
    llvm::sys::path::replace_extension(P3I, "p3i");
    if (llvm::sys::fs::exists(P3I) && interfaceValid(P3I, Found))
      Found = std::string(P3I);
  }
  auto FIDOrErr = loadSource(Found);
  if (!FIDOrErr && Found != Source) {
    // The unit's own build, running at the same time, is replacing the .p3i
    // (on Windows it cannot be opened meanwhile): the source says the same.
    Found = Source;
    FIDOrErr = loadSource(Found);
  }
  if (!FIDOrErr) {
    UnitsDone.erase(U.Name);
    FailedUses.insert(U.Loc.getPointer());
    Diags.error(U.Loc, "cannot open unit file '" + llvm::Twine(Found) + "'");
    return;
  }
  UnitLexers.push_back(std::make_unique<Lexer>(SM, *FIDOrErr, Diags, Strings, LangOpts));
  prepareLexer(*UnitLexers.back(), Directives);
  // --mode=delphi is not for p3's library; a .p3i says what it was built in.
  if (Found != Source ? readInterfaceHeader(Found).Delphi
                      : LangOpts.DelphiFiles &&
                            llvm::sys::path::parent_path(Found) != findUnitLibrary())
    UnitLexers.back()->startInDelphiMode();
  UnitDecl *Unit;
  {
    Parser P(*UnitLexers.back(), Diags, Ctx);
    prepareParser(P, Ctx, Directives);
    Unit = P.parseUnit();
    if (P.getLexer().delphiMode())
      DelphiFiles.insert(*FIDOrErr);
  }
  if (!Unit) {
    UnitsDone.erase(U.Name);
    FailedUses.insert(U.Loc.getPointer());
    return;
  }
  if (llvm::sys::path::extension(Found) == ".p3i")
    applyEffectLines(*Unit, Found);
  if (Unit->getName().Name != U.Name)
    Diags.error(Unit->getName().Loc,
                "file '" + llvm::Twine(Found) + "' declares unit '" +
                    Unit->getName().Spelling + "', expected '" + U.Spelling +
                    "'");
  UnitsDone[U.Name] = Unit;
  for (const Identifier &Dep : Unit->getInterfaceUses())
    loadUnit(Dep, Ctx, Directives, InterfacesOnly);
}

void Driver::dumpTokens(FileID FID, llvm::raw_ostream &OS) {
  // One token per line:  <line>:<col> <kind> '<spelling>' [value]
  Lexer L(SM, FID, Diags, Strings, LangOpts);
  if (LangOpts.DelphiFiles)
    L.startInDelphiMode();
  CheckDirectives Directives;
  L.setDirectives(&Directives);
  L.setIncludeSupport(SM, Opts.IncludeDirs);
  L.setDefines(Opts.Defines);
  Token T;
  do {
    L.lex(T);
    PresumedLoc P = SM.getPresumedLoc(T.getLocation());
    OS << P.Line << ':' << P.Column << ' ' << tok::getTokenName(T.getKind())
       << " '" << T.getRawText() << '\'';
    switch (T.getKind()) {
    case tok::identifier:
      OS << " name=" << T.getIdentifier();
      break;
    case tok::integer_literal:
      OS << " value=" << T.getIntegerValue();
      break;
    case tok::real_literal:
      OS << " value=" << llvm::format("%g", T.getRealValue());
      break;
    case tok::string_literal:
    case tok::template_head:
    case tok::template_middle:
    case tok::template_tail:
      OS << " value=\"";
      OS.write_escaped(T.getStringValue());
      OS << '"';
      break;
    default:
      break;
    }
    OS << '\n';
  } while (T.isNot(tok::eof) && !Diags.shouldStop());
}
