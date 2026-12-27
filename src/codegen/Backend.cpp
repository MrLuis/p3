// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/CodeGen/Backend.h"
#include "p3/Basic/Diagnostics.h"
#include "p3/CodeGen/CodeGen.h"

#include "llvm/ADT/SmallString.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/DiagnosticHandler.h"
#include "llvm/IR/DiagnosticInfo.h"
#include "llvm/IR/DiagnosticPrinter.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InlineAsm.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/LegacyPassManager.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Verifier.h"
#include "llvm/IRReader/IRReader.h"
#include "llvm/Linker/Linker.h"
#include "llvm/MC/TargetRegistry.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Transforms/Instrumentation/InstrProfiling.h"
#include "llvm/Transforms/Instrumentation/PGOInstrumentation.h"

#include <optional>
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Process.h"
#include "llvm/Support/SourceMgr.h"
#include "llvm/Support/TargetSelect.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Support/Path.h"
#include "llvm/Target/TargetMachine.h"
#include "llvm/Target/TargetOptions.h"

using namespace p3;

void p3::initializeAllLLVMTargets() {
  llvm::InitializeAllTargetInfos();
  llvm::InitializeAllTargets();
  llvm::InitializeAllTargetMCs();
  llvm::InitializeAllAsmPrinters();
  llvm::InitializeAllAsmParsers();
}

static llvm::CodeGenOptLevel toCodeGenOptLevel(unsigned OptLevel) {
  switch (OptLevel) {
  case 0:  return llvm::CodeGenOptLevel::None;
  case 1:  return llvm::CodeGenOptLevel::Less;
  case 2:  return llvm::CodeGenOptLevel::Default;
  default: return llvm::CodeGenOptLevel::Aggressive;
  }
}

std::unique_ptr<llvm::TargetMachine>
p3::createTargetMachine(llvm::StringRef Triple, unsigned OptLevel,
                         llvm::StringRef CPU, llvm::StringRef Features,
                         DiagnosticsEngine &Diags) {
  std::string Err;
  llvm::Triple TheTriple(Triple.str());
  const llvm::Target *T = llvm::TargetRegistry::lookupTarget(TheTriple, Err);
  if (!T) {
    Diags.error("unsupported target '" + Triple + "': " + Err);
    return nullptr;
  }
  llvm::TargetOptions Options;
  // Each function and global in its own section, for the link-time garbage
  // collection (item 18).
  Options.FunctionSections = true;
  Options.DataSections = true;
  // PIC so the objects link into position-independent executables, which
  // is what clang/gcc produce by default on modern Linux and macOS.
  std::unique_ptr<llvm::TargetMachine> TM(T->createTargetMachine(
      TheTriple, CPU, Features, Options, llvm::Reloc::PIC_, std::nullopt,
      toCodeGenOptLevel(OptLevel)));
  if (!TM)
    Diags.error("could not create target machine for '" + Triple + "'");
  return TM;
}

void p3::internalizeFunctions(llvm::Module &M,
                              llvm::ArrayRef<std::string> Names) {
  for (const std::string &N : Names)
    if (llvm::Function *F = M.getFunction(N);
        F && F->hasAvailableExternallyLinkage())
      F->setLinkage(llvm::GlobalValue::InternalLinkage);
}

void p3::linkRuntimeIR(llvm::Module &M, llvm::StringRef Path,
                        llvm::StringRef CPU, llvm::StringRef Features,
                        DiagnosticsEngine &Diags, bool Internalize) {
  if (!llvm::sys::fs::exists(Path))
    return;
  llvm::SMDiagnostic Err;
  std::unique_ptr<llvm::Module> RT = llvm::parseIRFile(Path, Err, M.getContext());
  if (!RT) {
    Diags.warning("cannot read the runtime's LLVM IR '" + Path + "' (" +
                  Err.getMessage() + "); runtime functions are not inlined");
    return;
  }
  // The file has no target of its own (utils/gen-runtime-ir.py).
  RT->setTargetTriple(M.getTargetTriple());
  RT->setDataLayout(M.getDataLayout());
  // The runtime IR is generic: give its functions the program's target so
  // that the parts that are inlined use the selected CPU and features.
  // (Internalize: the names of the runtime's functions, which become the
  // program's own internal copies once linked; -fno-internalize-runtime
  // keeps them available_externally.)
  std::vector<std::string> Names;
  for (llvm::Function &F : *RT)
    if (!F.isDeclaration()) {
      if (!CPU.empty())
        F.addFnAttr("target-cpu", CPU);
      if (!Features.empty())
        F.addFnAttr("target-features", Features);
      if (Internalize && F.hasAvailableExternallyLinkage())
        Names.push_back(F.getName().str());
    }
  if (llvm::Linker::linkModules(M, std::move(RT))) {
    Diags.warning("cannot link the runtime's LLVM IR '" + Path +
                  "'; runtime functions are not inlined");
    return;
  }
  internalizeFunctions(M, Names);
}

static void markAvailableExternally(llvm::Module &M) {
  for (llvm::Function &F : M)
    if (!F.isDeclaration() && F.hasExternalLinkage())
      F.setLinkage(llvm::GlobalValue::AvailableExternallyLinkage);
  for (llvm::GlobalVariable &G : M.globals())
    if (!G.isDeclaration() && G.hasExternalLinkage())
      G.setLinkage(llvm::GlobalValue::AvailableExternallyLinkage);
}

void p3::linkUnitIR(llvm::Module &M, llvm::ArrayRef<std::string> ObjectPaths,
                     DiagnosticsEngine &Diags) {
  for (const std::string &Obj : ObjectPaths) {
    llvm::SmallString<256> Path(Obj);
    llvm::sys::path::replace_extension(Path, "ll");
    if (!llvm::sys::fs::exists(Path))
      continue;
    llvm::SMDiagnostic Err;
    std::unique_ptr<llvm::Module> U =
        llvm::parseIRFile(Path, Err, M.getContext());
    if (!U) {
      Diags.warning("cannot read the unit's LLVM IR '" + Path + "' (" +
                    Err.getMessage() + "); its routines are not inlined");
      continue;
    }
    U->setTargetTriple(M.getTargetTriple());
    U->setDataLayout(M.getDataLayout());
    // Importing a unit with mutable internal state would duplicate it (the
    // inlined code and the object would use different copies). A mutable
    // global that no code refers to cannot be observed: it does not block
    // the import (optimization2 item 6, first stage).
    bool MutableInternal = llvm::any_of(U->globals(), [](llvm::GlobalVariable &G) {
      return G.hasLocalLinkage() && !G.isConstant() && !G.use_empty();
    });
    if (MutableInternal)
      continue;
    markAvailableExternally(*U);
    shareDSOLocal(M, *U);
    if (llvm::Linker::linkModules(M, std::move(U)))
      Diags.warning("cannot link the unit's LLVM IR '" + Path +
                    "'; its routines are not inlined");
  }
}

bool p3::linkUnitIRWhole(llvm::Module &M, llvm::ArrayRef<std::string> IRPaths,
                         DiagnosticsEngine &Diags) {
  for (const std::string &Path : IRPaths) {
    llvm::SMDiagnostic Err;
    std::unique_ptr<llvm::Module> U =
        llvm::parseIRFile(Path, Err, M.getContext());
    if (!U) {
      Diags.error("cannot read the unit's LLVM IR '" + Path + "' (" +
                  Err.getMessage() + ")");
      return false;
    }
    U->setTargetTriple(M.getTargetTriple());
    U->setDataLayout(M.getDataLayout());
    // Full definitions: the objects leave the link, so each unit's state
    // has one copy, the program's (no mutable-state exception here).
    shareDSOLocal(M, *U);
    if (llvm::Linker::linkModules(M, std::move(U))) {
      Diags.error("cannot link the unit's LLVM IR '" + Path + "'");
      return false;
    }
  }
  // The units' Pascal symbols (pas.<unit>..., see CodeGen's collectExports)
  // are now the program's own; C names (cdecl thunks, `external name`)
  // and main stay external.
  auto Own = [](llvm::GlobalValue &G) {
    if (!G.isDeclaration() && G.hasExternalLinkage() &&
        G.getName().starts_with("pas."))
      G.setLinkage(llvm::GlobalValue::InternalLinkage);
  };
  for (llvm::Function &F : M)
    Own(F);
  for (llvm::GlobalVariable &G : M.globals())
    Own(G);
  return true;
}

bool p3::writeModuleIR(llvm::Module &M, llvm::StringRef Path,
                        DiagnosticsEngine &Diags) {
  std::error_code EC;
  llvm::raw_fd_ostream OS(Path, EC, llvm::sys::fs::OF_Text);
  if (EC) {
    Diags.warning("cannot open '" + Path + "': " + EC.message());
    return false;
  }
  M.print(OS, nullptr);
  return true;
}

bool p3::verifyModule(llvm::Module &M, DiagnosticsEngine &Diags) {
  std::string Msg;
  llvm::raw_string_ostream OS(Msg);
  if (!llvm::verifyModule(M, &OS))
    return true;
  Diags.fatal("internal compiler error: generated invalid LLVM IR:\n" +
              llvm::Twine(Msg));
  return false;
}

bool p3::checkAsm(llvm::ArrayRef<AsmUse> Uses, llvm::TargetMachine &TM,
                  llvm::LLVMContext &Ctx, DiagnosticsEngine &Diags) {
  struct Handler final : llvm::DiagnosticHandler {
    std::vector<std::string> Errors;
    bool handleDiagnostics(const llvm::DiagnosticInfo &DI) override {
      if (DI.getSeverity() == llvm::DS_Error) {
        std::string Text;
        llvm::raw_string_ostream OS(Text);
        llvm::DiagnosticPrinterRawOStream DP(OS);
        DI.print(DP);
        Errors.push_back(std::move(Text));
      }
      return true;
    }
  };
  bool Ok = true;
  std::set<std::pair<const char *, std::string>> Seen; // (a generic's copies)
  for (const AsmUse &U : Uses) {
    llvm::Module M("asm", Ctx);
    M.setTargetTriple(TM.getTargetTriple());
    M.setDataLayout(TM.createDataLayout());
    llvm::IRBuilder<> B(Ctx);
    auto *F = llvm::Function::Create(
        llvm::FunctionType::get(B.getVoidTy(), false),
        llvm::Function::ExternalLinkage, "asm", M);
    F->addFnAttr("target-cpu", U.CPU);
    F->addFnAttr("target-features", U.Features);
    B.SetInsertPoint(llvm::BasicBlock::Create(Ctx, "entry", F));
    llvm::SmallVector<llvm::Value *, 8> Ptrs;
    for (llvm::Type *T : U.Operands)
      if (T) {
        Ptrs.push_back(B.CreateAlloca(T));
      } else {
        auto *G = new llvm::GlobalVariable(M, B.getInt8Ty(), false,
                                           llvm::GlobalValue::ExternalLinkage,
                                           nullptr, "asm_symbol"); // (no register's name)
        G->setDSOLocal(true);
        Ptrs.push_back(G);
      }
    llvm::CallInst *Call = B.CreateCall(U.Text, Ptrs);
    for (size_t I = 0; I < Ptrs.size(); ++I)
      if (U.Operands[I])
        Call->addParamAttr(I, llvm::Attribute::get(
                                  Ctx, llvm::Attribute::ElementType,
                                  U.Operands[I]));
    B.CreateRetVoid();

    auto H = std::make_unique<Handler>();
    Handler *Errors = H.get();
    auto Old = Ctx.getDiagnosticHandler();
    Ctx.setDiagnosticHandler(std::move(H));
    llvm::SmallString<0> Out;
    llvm::raw_svector_ostream OS(Out);
    llvm::legacy::PassManager PM;
    if (!TM.addPassesToEmitFile(PM, OS, nullptr,
                                llvm::CodeGenFileType::ObjectFile))
      PM.run(M);
    // <inline asm>:LINE:COLUMN: MESSAGE, then the line and a caret
    for (llvm::StringRef E : Errors->Errors) {
      SourceLocation At = U.Loc;
      E = E.split('\n').first;
      if (E.consume_front("<inline asm>:")) {
        unsigned Line = 0;
        E.split(':').first.getAsInteger(10, Line);
        if (Line && U.Text->getDialect() == llvm::InlineAsm::AD_Intel)
          --Line; // (LLVM's .intel_syntax)
        if (Line && Line <= U.Lines.size())
          At = U.Lines[Line - 1];
        E = E.split(':').second.split(": ").second;
      }
      Ok = false;
      if (Seen.insert({At.getPointer(), E.str()}).second)
        Diags.error(At, "in the asm block: " + E);
    }
    Ctx.setDiagnosticHandler(std::move(Old));
  }
  return Ok;
}

bool p3::emitOutput(llvm::Module &M, llvm::TargetMachine &TM, OutputKind Kind,
                     llvm::StringRef Path, DiagnosticsEngine &Diags) {
  std::error_code EC;
  llvm::raw_fd_ostream OS(Path, EC,
                          Kind == OutputKind::Object ? llvm::sys::fs::OF_None
                                                     : llvm::sys::fs::OF_Text);
  if (EC) {
    Diags.error("cannot open output file '" + Path + "': " + EC.message());
    return false;
  }

  if (Kind == OutputKind::LLVMIR) {
    M.print(OS, nullptr);
    return true;
  }

  llvm::legacy::PassManager PM;
  auto FileType = Kind == OutputKind::Object ? llvm::CodeGenFileType::ObjectFile
                                             : llvm::CodeGenFileType::AssemblyFile;
  if (TM.addPassesToEmitFile(PM, OS, nullptr, FileType)) {
    Diags.error("target '" + TM.getTargetTriple().str() +
                "' cannot emit this kind of file");
    return false;
  }
  PM.run(M);
  OS.flush();
  if (OS.has_error()) {
    Diags.error("error writing '" + Path + "': " + OS.error().message());
    OS.clear_error();
    return false;
  }
  return true;
}
