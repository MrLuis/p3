// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- LatePasses.cpp - the optimizer: LLVM's pipeline and p3's passes ------===//
//
// Shared by both compilers: the C++ p3 calls p3::optimizeModule, and the
// self-hosted one, which reaches LLVM through its C API, links this file's
// library and calls p3_optimize_module. It needs LLVM's C++ interface: p3's
// passes use its analyses (loop information, scalar evolution), and a
// pipeline run by name through the C API differs at O1 (see runPipeline).
// This file must therefore depend on nothing of p3 but its own header.
//
//===----------------------------------------------------------------------===//
#include "p3/CodeGen/LatePasses.h"
#include "p3/Basic/LibraryPath.h"

#include "llvm/Transforms/Utils/ModuleUtils.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/DebugInfoMetadata.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Intrinsics.h"
#include "llvm/IR/IntrinsicsAArch64.h"
#include "llvm/IR/IntrinsicsX86.h"
#include "llvm/IR/Module.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/PGOOptions.h"
#include "llvm/CodeGen/TargetSubtargetInfo.h"
#include "llvm/Target/TargetMachine.h"
#include "llvm/TargetParser/Triple.h"
#include "llvm/Transforms/Utils/LoopSimplify.h"
#include "llvm/Transforms/Utils/ModuleUtils.h"
#include "llvm/Transforms/Utils/ScalarEvolutionExpander.h"

#include <map>
#include <optional>
#include <set>
#include <tuple>
#include <string>
#include <vector>

/// Is CB a call of _setjmp, or of another function that returns twice?
static bool isSetJmpCall(const llvm::CallBase &CB) {
  if (CB.hasFnAttr(llvm::Attribute::ReturnsTwice))
    return true;
  const llvm::Function *Callee = CB.getCalledFunction();
  if (!Callee)
    return false;
  llvm::StringRef Name = Callee->getName();
  return Name == "_setjmp" || Name == "setjmp" || Name == "__pas_setjmp" ||
         Name == "sigsetjmp";
}

namespace {
/// The code of a function that may run after an exception has landed in it:
/// what the second return of a _setjmp reaches, up to the end of the
/// function. After the _setjmp of a try that is its handler and all that
/// follows; after that of a constructor call it is only the call that frees
/// the object and raises again.
class LandingCode {
  llvm::SmallPtrSet<const llvm::BasicBlock *, 32> Blocks;
  /// The first such call of each block: the rest of the block runs again.
  llvm::DenseMap<const llvm::BasicBlock *, const llvm::CallBase *> Calls;

  /// The block that Call's second return goes on to, where its result is not
  /// 0, or null if its block does not end in just that test.
  static const llvm::BasicBlock *landingOf(const llvm::CallBase &Call) {
    auto *Br =
        llvm::dyn_cast<llvm::CondBrInst>(Call.getParent()->getTerminator());
    if (!Br)
      return nullptr;
    auto *Cmp = llvm::dyn_cast<llvm::ICmpInst>(Br->getCondition());
    if (!Cmp || !Cmp->isEquality() || Cmp->getOperand(0) != &Call)
      return nullptr;
    auto *Zero = llvm::dyn_cast<llvm::ConstantInt>(Cmp->getOperand(1));
    if (!Zero || !Zero->isZero())
      return nullptr;
    return Br->getSuccessor(
        Cmp->getPredicate() == llvm::CmpInst::ICMP_NE ? 0 : 1);
  }

public:
  explicit LandingCode(const llvm::Function &F) {
    llvm::SmallVector<const llvm::BasicBlock *, 32> Work;
    for (const llvm::BasicBlock &BB : F)
      for (const llvm::Instruction &I : BB)
        if (auto *CB = llvm::dyn_cast<llvm::CallBase>(&I))
          if (isSetJmpCall(*CB)) {
            Calls.try_emplace(&BB, CB);
            if (const llvm::BasicBlock *Landing = landingOf(*CB))
              Work.push_back(Landing);
            else // not understood: wherever the block goes
              Work.append(llvm::succ_begin(&BB), llvm::succ_end(&BB));
          }
    while (!Work.empty()) {
      const llvm::BasicBlock *BB = Work.pop_back_val();
      if (Blocks.insert(BB).second)
        Work.append(llvm::succ_begin(BB), llvm::succ_end(BB));
    }
  }

  bool contains(const llvm::Instruction &I) const {
    if (Blocks.contains(I.getParent()))
      return true;
    const llvm::CallBase *Call = Calls.lookup(I.getParent());
    return Call && Call->comesBefore(&I);
  }
};
} // namespace

/// Makes the program's variables that only main uses into locals of main,
/// which can be in registers.
///
/// Not those used where main goes on after an exception: _longjmp puts the
/// registers back to what they were at the _setjmp, so what was stored since
/// has to be in memory. (LLVM does not know that control goes there from the
/// code in between; see pinInMemory in the code generator.)
static bool promoteMainGlobals(llvm::Module &M) {
  llvm::Function *Main = M.getFunction("main");
  if (!Main || Main->isDeclaration())
    return false;

  const LandingCode Landings(*Main);

  const llvm::DataLayout &DL = M.getDataLayout();
  struct Candidate {
    llvm::GlobalVariable *GV;
    llvm::Align Align;
  };
  llvm::SmallVector<Candidate, 16> Candidates;
  for (llvm::GlobalVariable &GV : M.globals()) {
    if (!GV.hasLocalLinkage() || GV.isDeclaration() || GV.isConstant() ||
        !GV.hasInitializer() || GV.isThreadLocal() ||
        GV.isExternallyInitialized() || GV.hasSection())
      continue;
    if (!GV.getName().starts_with("pas."))
      continue;
    llvm::TypeSize AllocSize = DL.getTypeAllocSize(GV.getValueType());
    if (AllocSize > 4096)
      continue;
    GV.removeDeadConstantUsers();
    if (GV.use_empty())
      continue;

    llvm::Align RequiredAlign =
        GV.getAlign().value_or(DL.getPrefTypeAlign(GV.getValueType()));
    if (AllocSize >= 16)
      RequiredAlign = std::max(RequiredAlign, llvm::Align(16));

    bool Safe = true;
    llvm::SmallVector<llvm::User *, 16> Work;
    llvm::SmallPtrSet<const llvm::User *, 32> Seen;
    for (llvm::User *U : GV.users())
      if (Seen.insert(U).second)
        Work.push_back(U);

    while (!Work.empty() && Safe) {
      llvm::User *U = Work.pop_back_val();
      if (auto *CE = llvm::dyn_cast<llvm::ConstantExpr>(U)) {
        unsigned Op = CE->getOpcode();
        if (Op != llvm::Instruction::GetElementPtr &&
            Op != llvm::Instruction::BitCast &&
            Op != llvm::Instruction::AddrSpaceCast) {
          Safe = false;
          break;
        }
        for (llvm::User *CU : CE->users()) {
          if (!llvm::isa<llvm::Instruction>(CU)) {
            Safe = false;
            break;
          }
          if (Seen.insert(CU).second)
            Work.push_back(CU);
        }
        continue;
      }
      auto *I = llvm::dyn_cast<llvm::Instruction>(U);
      if (!I || I->getFunction() != Main || Landings.contains(*I)) {
        Safe = false;
        break;
      }
      if (auto *LI = llvm::dyn_cast<llvm::LoadInst>(I)) {
        RequiredAlign = std::max(RequiredAlign, LI->getAlign());
        continue;
      }
      if (auto *SI = llvm::dyn_cast<llvm::StoreInst>(I)) {
        llvm::Value *Val = SI->getValueOperand();
        if (Val == &GV ||
            (llvm::isa<llvm::User>(Val) &&
             Seen.count(llvm::cast<llvm::User>(Val)))) {
          Safe = false;
          break;
        }
        RequiredAlign = std::max(RequiredAlign, SI->getAlign());
        continue;
      }
      if (llvm::isa<llvm::GetElementPtrInst>(I) ||
          llvm::isa<llvm::BitCastInst>(I) ||
          llvm::isa<llvm::AddrSpaceCastInst>(I)) {
        for (llvm::User *IU : I->users())
          if (Seen.insert(IU).second)
            Work.push_back(IU);
        continue;
      }
      if (auto *CB = llvm::dyn_cast<llvm::CallBase>(I)) {
        if (CB->getCalledOperand() == &GV) {
          Safe = false;
          break;
        }
        if (auto *MI = llvm::dyn_cast<llvm::MemIntrinsic>(I)) {
          if (auto DA = MI->getDestAlign())
            RequiredAlign = std::max(RequiredAlign, *DA);
          if (auto *MTI = llvm::dyn_cast<llvm::MemTransferInst>(MI))
            if (auto SA = MTI->getSourceAlign())
              RequiredAlign = std::max(RequiredAlign, *SA);
        }
        for (unsigned ArgNo = 0; ArgNo < CB->arg_size(); ++ArgNo) {
          llvm::Value *Arg = CB->getArgOperand(ArgNo);
          if (Arg == &GV ||
              (llvm::isa<llvm::User>(Arg) &&
               Seen.count(llvm::cast<llvm::User>(Arg)))) {
            if (!CB->doesNotCapture(ArgNo)) {
              Safe = false;
              break;
            }
            if (auto PA = CB->getParamAlign(ArgNo))
              RequiredAlign = std::max(RequiredAlign, *PA);
          }
        }
        continue;
      }
      Safe = false;
    }
    if (Safe)
      Candidates.push_back({&GV, RequiredAlign});
  }

  if (Candidates.empty())
    return false;

  llvm::BasicBlock &Entry = Main->getEntryBlock();
  auto AllocaIt = Entry.begin();
  while (AllocaIt != Entry.end() && llvm::isa<llvm::AllocaInst>(*AllocaIt))
    ++AllocaIt;
  llvm::Instruction *InsertAnchor =
      AllocaIt != Entry.end() ? &*AllocaIt : Entry.getTerminator();

  for (const Candidate &C : Candidates) {
    llvm::GlobalVariable *GV = C.GV;
    // Expand any ConstantExpr users in Main into instructions before replacing GV.
    llvm::SmallVector<llvm::ConstantExpr *, 8> CEs;
    for (llvm::User *U : GV->users())
      if (auto *CE = llvm::dyn_cast<llvm::ConstantExpr>(U))
        CEs.push_back(CE);
    while (!CEs.empty()) {
      llvm::ConstantExpr *CE = CEs.pop_back_val();
      llvm::SmallVector<llvm::Use *, 8> Uses;
      for (llvm::Use &U : CE->uses())
        Uses.push_back(&U);
      for (llvm::Use *U : Uses) {
        if (auto *I = llvm::dyn_cast<llvm::Instruction>(U->getUser())) {
          llvm::Instruction *Mat = CE->getAsInstruction();
          if (auto *PN = llvm::dyn_cast<llvm::PHINode>(I))
            Mat->insertBefore(
                PN->getIncomingBlock(*U)->getTerminator()->getIterator());
          else
            Mat->insertBefore(I->getIterator());
          U->set(Mat);
        }
      }
      if (CE->use_empty())
        CE->destroyConstant();
    }
    GV->removeDeadConstantUsers();

    auto *AI = new llvm::AllocaInst(GV->getValueType(), 0, nullptr, C.Align,
                                    GV->getName(), Entry.begin());
    auto *InitStore =
        new llvm::StoreInst(GV->getInitializer(), AI, InsertAnchor->getIterator());
    InitStore->setAlignment(AI->getAlign());
    GV->replaceAllUsesWith(AI);
    GV->clearMetadata();
    GV->eraseFromParent();
  }
  for (llvm::BasicBlock &BB : *Main)
    for (llvm::Instruction &I : BB)
      if (auto *CI = llvm::dyn_cast<llvm::CallInst>(&I))
        if (CI->getTailCallKind() == llvm::CallInst::TCK_Tail)
          CI->setTailCallKind(llvm::CallInst::TCK_None);
  return true;
}

static bool foldVectorRecurrences(llvm::Module &M, llvm::TargetMachine &TM) {
  llvm::LoopAnalysisManager LAM;
  llvm::FunctionAnalysisManager FAM;
  llvm::CGSCCAnalysisManager CGAM;
  llvm::ModuleAnalysisManager MAM;
  llvm::PassBuilder PB(&TM);
  PB.registerModuleAnalyses(MAM);
  PB.registerCGSCCAnalyses(CGAM);
  PB.registerFunctionAnalyses(FAM);
  PB.registerLoopAnalyses(LAM);
  PB.crossRegisterProxies(LAM, FAM, CGAM, MAM);

  bool ChangedAny = false;
  llvm::Type *I64 = llvm::Type::getInt64Ty(M.getContext());

  for (llvm::Function &F : M) {
    if (F.isDeclaration())
      continue;
    llvm::LoopSimplifyPass().run(F, FAM);
    auto &LI = FAM.getResult<llvm::LoopAnalysis>(F);
    auto &SE = FAM.getResult<llvm::ScalarEvolutionAnalysis>(F);
    llvm::SmallVector<llvm::Loop *, 8> Worklist;
    for (llvm::Loop *L : LI)
      Worklist.push_back(L);
    while (!Worklist.empty()) {
      llvm::Loop *L = Worklist.pop_back_val();
      for (llvm::Loop *Sub : *L)
        Worklist.push_back(Sub);

      llvm::BasicBlock *Header = L->getHeader();
      llvm::BasicBlock *Latch = L->getLoopLatch();
      llvm::BasicBlock *Preheader = L->getLoopPreheader();
      if (!Header || !Latch || !Preheader || Header != Latch ||
          L->getBlocks().size() != 1 || L->getExitingBlock() != Latch ||
          !L->getUniqueExitBlock())
        continue;

      const llvm::SCEV *BTC = SE.getBackedgeTakenCount(L);
      if (llvm::isa<llvm::SCEVCouldNotCompute>(BTC) ||
          !BTC->getType()->isIntegerTy())
        continue;
      unsigned Width = BTC->getType()->getIntegerBitWidth();
      if (Width > 64)
        continue;
      if (Width > 32) {
        auto *SC = llvm::dyn_cast<llvm::SCEVConstant>(BTC);
        if (!SC || SC->getAPInt().isAllOnes())
          continue;
      }

      struct Candidate {
        llvm::PHINode *PN;
        llvm::BinaryOperator *BO;
        llvm::Value *Init;
        llvm::Value *Step;
        bool IsAdd;
      };
      llvm::SmallVector<Candidate, 4> Recs;

      for (llvm::PHINode &PN : Header->phis()) {
        auto *VTy = llvm::dyn_cast<llvm::FixedVectorType>(PN.getType());
        if (!VTy || !VTy->getElementType()->isIntegerTy())
          continue;
        if (PN.getNumIncomingValues() != 2)
          continue;
        llvm::Value *Init = PN.getIncomingValueForBlock(Preheader);
        llvm::Value *Back = PN.getIncomingValueForBlock(Latch);
        auto *BO = llvm::dyn_cast<llvm::BinaryOperator>(Back);
        if (!BO || BO->getParent() != Header)
          continue;
        bool IsAdd = BO->getOpcode() == llvm::Instruction::Add;
        bool IsSub = BO->getOpcode() == llvm::Instruction::Sub;
        if (!IsAdd && !IsSub)
          continue;
        llvm::Value *Step = nullptr;
        if (BO->getOperand(0) == &PN)
          Step = BO->getOperand(1);
        else if (IsAdd && BO->getOperand(1) == &PN)
          Step = BO->getOperand(0);
        if (!Step || !L->isLoopInvariant(Step))
          continue;

        bool Pure = true;
        for (llvm::User *U : PN.users()) {
          if (U != BO) {
            auto *UI = llvm::dyn_cast<llvm::Instruction>(U);
            if (!UI || L->contains(UI)) {
              Pure = false;
              break;
            }
          }
        }
        for (llvm::User *U : BO->users()) {
          if (U != &PN) {
            auto *UI = llvm::dyn_cast<llvm::Instruction>(U);
            if (!UI || L->contains(UI)) {
              Pure = false;
              break;
            }
          }
        }
        if (!Pure)
          continue;
        Recs.push_back({&PN, BO, Init, Step, IsAdd});
      }

      if (Recs.empty())
        continue;

      const llvm::SCEV *BTC64 = SE.getZeroExtendExpr(BTC, I64);
      const llvm::SCEV *TC64 = SE.getAddExpr(BTC64, SE.getOne(I64));
      llvm::SCEVExpander Exp(SE, "vec.tc");
      llvm::Value *TCVal =
          Exp.expandCodeFor(TC64, I64, Preheader->getTerminator());
      llvm::IRBuilder<> B(Preheader->getTerminator());

      for (const Candidate &C : Recs) {
        auto *VTy = llvm::cast<llvm::FixedVectorType>(C.PN->getType());
        llvm::Value *TCElem = B.CreateZExtOrTrunc(TCVal, VTy->getElementType());
        llvm::Value *TCSplat =
            B.CreateVectorSplat(VTy->getElementCount(), TCElem, "vec.tc");
        llvm::Value *Delta = B.CreateMul(C.Step, TCSplat, "vec.delta");
        llvm::Value *FinalVal =
            C.IsAdd ? B.CreateAdd(C.Init, Delta, "vec.fold")
                    : B.CreateSub(C.Init, Delta, "vec.fold");
        llvm::Value *PenultVal = nullptr;

        llvm::SmallVector<llvm::Use *, 4> OutBO, OutPN;
        for (llvm::Use &U : C.BO->uses())
          if (U.getUser() != C.PN)
            OutBO.push_back(&U);
        for (llvm::Use &U : C.PN->uses())
          if (U.getUser() != C.BO)
            OutPN.push_back(&U);
        for (llvm::Use *U : OutBO)
          U->set(FinalVal);
        if (!OutPN.empty()) {
          PenultVal = C.IsAdd ? B.CreateSub(FinalVal, C.Step, "vec.penult")
                              : B.CreateAdd(FinalVal, C.Step, "vec.penult");
          for (llvm::Use *U : OutPN)
            U->set(PenultVal);
        }
        ChangedAny = true;
      }
    }
  }
  return ChangedAny;
}

static bool isVectorizablePureType(llvm::Type *T) {
  return T && (T->isIntegerTy(1) || T->isIntegerTy(8) || T->isIntegerTy(16) ||
               T->isIntegerTy(32) || T->isIntegerTy(64) || T->isFloatTy() ||
               T->isDoubleTy());
}

static bool isVectorizablePureInst(const llvm::Instruction &I) {
  if (!isVectorizablePureType(I.getType()))
    return false;
  if (auto *BO = llvm::dyn_cast<llvm::BinaryOperator>(&I)) {
    switch (BO->getOpcode()) {
    case llvm::Instruction::Add:
    case llvm::Instruction::Sub:
    case llvm::Instruction::Mul:
    case llvm::Instruction::Shl:
    case llvm::Instruction::LShr:
    case llvm::Instruction::AShr:
    case llvm::Instruction::And:
    case llvm::Instruction::Or:
    case llvm::Instruction::Xor:
    case llvm::Instruction::FAdd:
    case llvm::Instruction::FSub:
    case llvm::Instruction::FMul:
    case llvm::Instruction::FDiv:
      return isVectorizablePureType(BO->getOperand(0)->getType());
    default:
      return false;
    }
  }
  if (auto *UO = llvm::dyn_cast<llvm::UnaryOperator>(&I))
    return UO->getOpcode() == llvm::Instruction::FNeg;
  if (auto *CI = llvm::dyn_cast<llvm::CastInst>(&I)) {
    switch (CI->getOpcode()) {
    case llvm::Instruction::UIToFP:
    case llvm::Instruction::SIToFP:
    case llvm::Instruction::FPExt:
    case llvm::Instruction::FPTrunc:
    case llvm::Instruction::SExt:
    case llvm::Instruction::ZExt:
    case llvm::Instruction::Trunc:
      return isVectorizablePureType(CI->getSrcTy());
    default:
      return false;
    }
  }
  if (auto *Cmp = llvm::dyn_cast<llvm::CmpInst>(&I))
    return isVectorizablePureType(Cmp->getOperand(0)->getType());
  if (auto *Sel = llvm::dyn_cast<llvm::SelectInst>(&I))
    return isVectorizablePureType(Sel->getTrueValue()->getType());
  return false;
}

/// Vectorizes counted `for` loops (step = 1) containing pure setup, a single
/// side-effect-free `while` loop, and post-while scalar integer reductions across
/// 4 lanes in lockstep (`<4 x T>` -> `2 x <2 x double>` NEON / AVX2), followed by
/// reusing the scalar loop as a 0..3 remainder tail.
static bool tryVectorizeLoopWithWhile(llvm::Loop *OuterL, llvm::LoopInfo &LI,
                                      llvm::ScalarEvolution &SE) {
  constexpr unsigned VF = 4;
  llvm::BasicBlock *OuterPre = OuterL->getLoopPreheader();
  llvm::BasicBlock *OuterHeader = OuterL->getHeader();
  llvm::BasicBlock *OuterLatch = OuterL->getLoopLatch();
  if (!OuterPre || !OuterHeader || !OuterLatch)
    return false;
  llvm::SmallVector<llvm::BasicBlock *, 4> OuterExits;
  OuterL->getExitBlocks(OuterExits);
  llvm::BasicBlock *OuterExit = nullptr;
  for (llvm::BasicBlock *Ex : OuterExits) {
    if (llvm::isa<llvm::UnreachableInst>(Ex->getTerminator()))
      continue;
    if (OuterExit && OuterExit != Ex)
      return false;
    OuterExit = Ex;
  }
  auto *LatchBr = llvm::dyn_cast<llvm::CondBrInst>(OuterLatch->getTerminator());
  if (!OuterExit || !LatchBr || OuterExit->getSinglePredecessor() != OuterLatch)
    return false;
  if (!((LatchBr->getSuccessor(0) == OuterExit &&
         LatchBr->getSuccessor(1) == OuterHeader) ||
        (LatchBr->getSuccessor(1) == OuterExit &&
         LatchBr->getSuccessor(0) == OuterHeader)))
    return false;
  if (OuterL->getSubLoops().size() != 1)
    return false;
  llvm::Loop *InnerL = OuterL->getSubLoops()[0];
  if (!InnerL->getSubLoops().empty())
    return false;

  const llvm::SCEV *OuterBTC = SE.getExitCount(OuterL, OuterLatch);
  if (llvm::isa<llvm::SCEVCouldNotCompute>(OuterBTC) ||
      !OuterBTC->getType()->isIntegerTy())
    return false;
  unsigned BTCWidth = OuterBTC->getType()->getIntegerBitWidth();
  if (BTCWidth > 64)
    return false;
  if (BTCWidth > 32) {
    auto *SC = llvm::dyn_cast<llvm::SCEVConstant>(OuterBTC);
    if (!SC || SC->getAPInt().isAllOnes())
      return false;
  }

  // Partition OuterHeader PHIs into one +1 induction variable and integer
  // accumulator reductions.
  llvm::PHINode *IV = nullptr;
  llvm::Value *IVInit = nullptr;
  llvm::SmallVector<llvm::PHINode *, 4> RedPHIs;
  llvm::SmallVector<llvm::Value *, 4> RedInits;
  llvm::SmallVector<llvm::Value *, 4> RedNexts;
  for (llvm::PHINode &PN : OuterHeader->phis()) {
    if (PN.getNumIncomingValues() != 2 || !PN.getType()->isIntegerTy())
      return false;
    unsigned BitW = PN.getType()->getIntegerBitWidth();
    if (BitW != 32 && BitW != 64)
      return false;
    llvm::Value *InitV = PN.getIncomingValueForBlock(OuterPre);
    llvm::Value *BackV = PN.getIncomingValueForBlock(OuterLatch);
    if (!InitV || !BackV)
      return false;
    bool MatchedIV = false;
    if (!IV) {
      if (const auto *AR = llvm::dyn_cast<llvm::SCEVAddRecExpr>(SE.getSCEV(&PN));
          AR && AR->getLoop() == OuterL && AR->isAffine()) {
        if (const auto *Step =
                llvm::dyn_cast<llvm::SCEVConstant>(AR->getStepRecurrence(SE));
            Step && Step->getAPInt().isOne()) {
          bool OnlyInside = true;
          for (llvm::User *U : PN.users()) {
            auto *UI = llvm::dyn_cast<llvm::Instruction>(U);
            if (!UI || !OuterL->contains(UI)) {
              OnlyInside = false;
              break;
            }
          }
          if (OnlyInside) {
            IV = &PN;
            IVInit = InitV;
            MatchedIV = true;
          }
        }
      }
    }
    if (!MatchedIV) {
      auto *BI = llvm::dyn_cast<llvm::Instruction>(BackV);
      if (!BI || !OuterL->contains(BI))
        return false;
      RedPHIs.push_back(&PN);
      RedInits.push_back(InitV);
      RedNexts.push_back(BackV);
    }
  }
  if (!IV || RedPHIs.empty())
    return false;

  // Walk linear pure setup chain from OuterHeader to InnerL's header.
  llvm::BasicBlock *InnerHeader = InnerL->getHeader();
  llvm::BasicBlock *InnerLatch = InnerL->getLoopLatch();
  if (!InnerHeader || !InnerLatch)
    return false;
  llvm::SmallVector<llvm::BasicBlock *, 4> SetupBBs;
  llvm::SmallPtrSet<llvm::BasicBlock *, 8> OuterHandled;
  llvm::BasicBlock *Cur = OuterHeader;
  while (Cur != InnerHeader) {
    if (Cur == OuterLatch || InnerL->contains(Cur) ||
        !OuterHandled.insert(Cur).second)
      return false;
    if (Cur != OuterHeader && !Cur->phis().empty())
      return false;
    for (llvm::Instruction &I : *Cur) {
      if (llvm::isa<llvm::PHINode>(&I) || I.isTerminator())
        continue;
      if (!isVectorizablePureInst(I))
        return false;
      for (llvm::Value *Op : I.operands()) {
        auto *OI = llvm::dyn_cast<llvm::Instruction>(Op);
        if (OI && OuterL->contains(OI) &&
            !llvm::is_contained(RedPHIs, llvm::dyn_cast<llvm::PHINode>(OI))) {
          if (!OuterHandled.count(OI->getParent()))
            return false;
        } else if (llvm::is_contained(RedPHIs, llvm::dyn_cast<llvm::PHINode>(Op))) {
          return false;
        }
      }
    }
    auto *UTerm = llvm::dyn_cast<llvm::UncondBrInst>(Cur->getTerminator());
    if (!UTerm)
      return false;
    SetupBBs.push_back(Cur);
    Cur = UTerm->getSuccessor();
  }
  if (SetupBBs.empty() || InnerL->getLoopPreheader() != SetupBBs.back())
    return false;

  // Walk linear inner `while` chain B_0 -> ... -> InnerLatch inside InnerL.
  struct InnerStep {
    llvm::BasicBlock *BB = nullptr;
    llvm::Value *Cond = nullptr;
    bool StayOnTrue = false;
    llvm::BasicBlock *ExitBB = nullptr;
  };
  llvm::SmallVector<InnerStep, 8> InnerSteps;
  llvm::SmallPtrSet<llvm::BasicBlock *, 8> InnerSeen;
  Cur = InnerHeader;
  while (true) {
    if (!InnerL->contains(Cur) || !InnerSeen.insert(Cur).second ||
        InnerSeen.size() > 8)
      return false;
    if (Cur == InnerHeader) {
      for (llvm::PHINode &PN : Cur->phis()) {
        if (PN.getNumIncomingValues() != 2 ||
            !isVectorizablePureType(PN.getType()))
          return false;
        if (!PN.getIncomingValueForBlock(SetupBBs.back()) ||
            !PN.getIncomingValueForBlock(InnerLatch))
          return false;
      }
    } else if (!Cur->phis().empty()) {
      return false;
    }
    for (llvm::Instruction &I : *Cur) {
      if (llvm::isa<llvm::PHINode>(&I) || I.isTerminator())
        continue;
      if (!isVectorizablePureInst(I))
        return false;
      for (llvm::Value *Op : I.operands())
        if (llvm::is_contained(RedPHIs, llvm::dyn_cast<llvm::PHINode>(Op)))
          return false;
    }
    if (auto *UTerm = llvm::dyn_cast<llvm::UncondBrInst>(Cur->getTerminator())) {
      llvm::BasicBlock *Succ = UTerm->getSuccessor();
      InnerSteps.push_back({Cur, nullptr, false, nullptr});
      if (Succ == InnerHeader) {
        if (Cur != InnerLatch)
          return false;
        break;
      }
      Cur = Succ;
      continue;
    }
    auto *CTerm = llvm::dyn_cast<llvm::CondBrInst>(Cur->getTerminator());
    if (!CTerm)
      return false;
    llvm::BasicBlock *S0 = CTerm->getSuccessor(0), *S1 = CTerm->getSuccessor(1);
    bool In0 = InnerL->contains(S0), In1 = InnerL->contains(S1);
    if (In0 == In1)
      return false;
    llvm::BasicBlock *NextIn = In0 ? S0 : S1;
    llvm::BasicBlock *ExBB = In0 ? S1 : S0;
    if (!OuterL->contains(ExBB))
      return false;
    InnerSteps.push_back({Cur, CTerm->getCondition(), In0, ExBB});
    if (NextIn == InnerHeader) {
      if (Cur != InnerLatch)
        return false;
      break;
    }
    Cur = NextIn;
  }
  if (InnerSteps.size() != InnerL->getBlocks().size())
    return false;

  // Trace each inner exit edge through PostInner to OuterLatch first so we know
  // every ExitPath's LatchPred.
  struct ExitPath {
    unsigned StepIdx = 0;
    llvm::BasicBlock *LatchPred = nullptr;
    llvm::CallInst *TrapCall = nullptr;
  };
  llvm::SmallVector<ExitPath, 4> ExitPaths;
  llvm::SmallPtrSet<llvm::BasicBlock *, 16> PostInnerBBs;
  for (unsigned SI = 0; SI < InnerSteps.size(); ++SI) {
    llvm::BasicBlock *Ex = InnerSteps[SI].ExitBB;
    if (!Ex)
      continue;
    llvm::BasicBlock *Prev = InnerSteps[SI].BB;
    llvm::BasicBlock *Walk = Ex;
    llvm::CallInst *FoundTrap = nullptr;
    llvm::CallInst *OvCall = nullptr;
    unsigned Hops = 0;
    while (Walk != OuterLatch) {
      if (++Hops > 8 || !OuterL->contains(Walk) || InnerL->contains(Walk) ||
          Walk == OuterHeader)
        return false;
      if (!Walk->phis().empty())
        return false;
      PostInnerBBs.insert(Walk);
      for (llvm::Instruction &I : *Walk) {
        if (I.isTerminator())
          continue;
        if (auto *II = llvm::dyn_cast<llvm::IntrinsicInst>(&I)) {
          if (II->getIntrinsicID() == llvm::Intrinsic::sadd_with_overflow ||
              II->getIntrinsicID() == llvm::Intrinsic::ssub_with_overflow) {
            if (OvCall)
              return false;
            OvCall = II;
            continue;
          }
          return false;
        }
        if (auto *EV = llvm::dyn_cast<llvm::ExtractValueInst>(&I)) {
          if (EV->getAggregateOperand() != OvCall || EV->getNumIndices() != 1 ||
              EV->getIndices()[0] > 1)
            return false;
          continue;
        }
        if (!isVectorizablePureInst(I))
          return false;
      }
      if (auto *UTerm = llvm::dyn_cast<llvm::UncondBrInst>(Walk->getTerminator())) {
        Prev = Walk;
        Walk = UTerm->getSuccessor();
        continue;
      }
      auto *CTerm = llvm::dyn_cast<llvm::CondBrInst>(Walk->getTerminator());
      if (!CTerm || !OvCall)
        return false;
      auto *EV = llvm::dyn_cast<llvm::ExtractValueInst>(CTerm->getCondition());
      if (!EV || EV->getAggregateOperand() != OvCall ||
          EV->getNumIndices() != 1 || EV->getIndices()[0] != 1)
        return false;
      llvm::BasicBlock *TrapBB = CTerm->getSuccessor(0);
      llvm::BasicBlock *OkBB = CTerm->getSuccessor(1);
      if (!llvm::isa<llvm::UnreachableInst>(TrapBB->getTerminator()))
        return false;
      if (TrapBB->size() > 3 || TrapBB->getSinglePredecessor() != Walk)
        return false;
      llvm::CallInst *TrapC = nullptr;
      for (llvm::Instruction &TI : *TrapBB) {
        if (TI.isTerminator())
          continue;
        auto *CI = llvm::dyn_cast<llvm::CallInst>(&TI);
        if (!CI || TrapC)
          return false;
        for (llvm::Value *Arg : CI->args())
          if (auto *AI = llvm::dyn_cast<llvm::Instruction>(Arg);
              AI && OuterL->contains(AI))
            return false;
        TrapC = CI;
      }
      if (!TrapC || OkBB->getSinglePredecessor() != Walk)
        return false;
      if (FoundTrap)
        return false;
      FoundTrap = TrapC;
      Prev = Walk;
      Walk = OkBB;
    }
    ExitPaths.push_back({SI, Prev, FoundTrap});
  }
  if (ExitPaths.empty())
    return false;

  // Validate OuterLatch instructions and identify any non-reduction live-out
  // PHIs (e.g. from LLVM merging exit edges in -fno-overflow-checks mode).
  for (llvm::Instruction &I : *OuterLatch) {
    if (llvm::isa<llvm::PHINode>(&I) || I.isTerminator())
      continue;
    if (!isVectorizablePureInst(I))
      return false;
  }

  llvm::SmallVector<llvm::PHINode *, 4> LatchLiveOutPHIs;
  llvm::SmallDenseMap<unsigned, unsigned, 8> StepToExitPath;
  for (size_t EI = 0; EI < ExitPaths.size(); ++EI)
    StepToExitPath[ExitPaths[EI].StepIdx] = EI;
  for (llvm::PHINode &PN : OuterLatch->phis()) {
    if (llvm::is_contained(RedNexts, static_cast<llvm::Value *>(&PN)))
      continue;
    if (!isVectorizablePureType(PN.getType()) ||
        PN.getNumIncomingValues() != ExitPaths.size())
      return false;
    for (const ExitPath &EP : ExitPaths) {
      llvm::Value *InV = PN.getIncomingValueForBlock(EP.LatchPred);
      if (!InV)
        return false;
      if (auto *AI = llvm::dyn_cast<llvm::Instruction>(InV))
        if (OuterL->contains(AI) && !OuterHandled.count(AI->getParent()) &&
            !InnerL->contains(AI))
          return false;
    }
    for (llvm::User *U : PN.users()) {
      auto *UI = llvm::dyn_cast<llvm::Instruction>(U);
      if (!UI || UI->getParent() != OuterLatch ||
          llvm::isa<llvm::PHINode>(UI))
        return false;
    }
    LatchLiveOutPHIs.push_back(&PN);
  }

  // Inner values may only be used inside InnerL or via LatchLiveOutPHIs.
  for (const InnerStep &St : InnerSteps) {
    for (llvm::Instruction &I : *St.BB) {
      for (llvm::User *U : I.users()) {
        auto *UI = llvm::dyn_cast<llvm::Instruction>(U);
        if (!UI)
          return false;
        if (InnerL->contains(UI))
          continue;
        auto *PN = llvm::dyn_cast<llvm::PHINode>(UI);
        if (!PN || !llvm::is_contained(LatchLiveOutPHIs, PN))
          return false;
      }
    }
  }

  struct RedExitDelta {
    bool IsIdentity = true;
    int64_t Delta = 0; // signed constant delta added to Red
    bool HasOv = false;
    llvm::CallInst *TrapCall = nullptr;
  };
  struct RedSpec {
    llvm::PHINode *PHI = nullptr;
    llvm::Value *Init = nullptr;
    llvm::Value *BackVal = nullptr;
    llvm::Value *DirectLatchDelta = nullptr;
    bool DirectIsSub = false;
    llvm::SmallVector<RedExitDelta, 4> PerExit;
    bool AnyOv = false;
  };
  auto isValidLatchDeltaExpr = [&](auto &Self, llvm::Value *V,
                                   llvm::PHINode *SkipRed) -> bool {
    if (OuterL->isLoopInvariant(V))
      return true;
    if (auto *PN = llvm::dyn_cast<llvm::PHINode>(V))
      return llvm::is_contained(LatchLiveOutPHIs, PN) || PN == IV;
    auto *I = llvm::dyn_cast<llvm::Instruction>(V);
    if (!I || V == SkipRed)
      return false;
    if (OuterHandled.count(I->getParent()))
      return true;
    if (I->getParent() != OuterLatch || !isVectorizablePureInst(*I))
      return false;
    for (llvm::Value *Op : I->operands())
      if (!Self(Self, Op, SkipRed))
        return false;
    return true;
  };
  llvm::SmallVector<RedSpec, 4> Specs;
  for (size_t RI = 0; RI < RedPHIs.size(); ++RI) {
    RedSpec Spec;
    Spec.PHI = RedPHIs[RI];
    Spec.Init = RedInits[RI];
    Spec.BackVal = RedNexts[RI];
    auto *BackPHI = llvm::dyn_cast<llvm::PHINode>(Spec.BackVal);
    if (!BackPHI) {
      auto *BO = llvm::dyn_cast<llvm::BinaryOperator>(Spec.BackVal);
      if (!BO || BO->getParent() != OuterLatch)
        return false;
      bool IsSub = BO->getOpcode() == llvm::Instruction::Sub;
      if (!IsSub && BO->getOpcode() != llvm::Instruction::Add)
        return false;
      llvm::Value *DeltaV = nullptr;
      if (BO->getOperand(0) == Spec.PHI)
        DeltaV = BO->getOperand(1);
      else if (!IsSub && BO->getOperand(1) == Spec.PHI)
        DeltaV = BO->getOperand(0);
      else
        return false;
      if (!isValidLatchDeltaExpr(isValidLatchDeltaExpr, DeltaV, Spec.PHI))
        return false;
      Spec.DirectLatchDelta = DeltaV;
      Spec.DirectIsSub = IsSub;
      Specs.push_back(std::move(Spec));
      continue;
    }
    if (BackPHI->getParent() != OuterLatch)
      return false;
    int Sign = 0; // +1 non-neg, -1 non-pos
    for (const ExitPath &EP : ExitPaths) {
      llvm::Value *V = BackPHI->getIncomingValueForBlock(EP.LatchPred);
      RedExitDelta D;
      if (V == Spec.PHI) {
        D.IsIdentity = true;
        D.Delta = 0;
      } else {
        bool IsSub = false;
        bool HasOv = false;
        llvm::Value *Other = nullptr;
        if (auto *EV = llvm::dyn_cast<llvm::ExtractValueInst>(V)) {
          auto *II = llvm::dyn_cast<llvm::IntrinsicInst>(EV->getAggregateOperand());
          if (!II || EV->getNumIndices() != 1 || EV->getIndices()[0] != 0 ||
              !EP.TrapCall)
            return false;
          if (II->getIntrinsicID() == llvm::Intrinsic::sadd_with_overflow)
            IsSub = false;
          else if (II->getIntrinsicID() == llvm::Intrinsic::ssub_with_overflow)
            IsSub = true;
          else
            return false;
          HasOv = true;
          if (II->getArgOperand(0) == Spec.PHI)
            Other = II->getArgOperand(1);
          else if (!IsSub && II->getArgOperand(1) == Spec.PHI)
            Other = II->getArgOperand(0);
          else
            return false;
        } else if (auto *BO = llvm::dyn_cast<llvm::BinaryOperator>(V)) {
          if (BO->getOpcode() == llvm::Instruction::Add)
            IsSub = false;
          else if (BO->getOpcode() == llvm::Instruction::Sub)
            IsSub = true;
          else
            return false;
          if (BO->getOperand(0) == Spec.PHI)
            Other = BO->getOperand(1);
          else if (!IsSub && BO->getOperand(1) == Spec.PHI)
            Other = BO->getOperand(0);
          else
            return false;
        } else {
          return false;
        }
        auto *CI = llvm::dyn_cast<llvm::ConstantInt>(Other);
        if (!CI || CI->getBitWidth() > 64)
          return false;
        int64_t CVal = CI->getSExtValue();
        if (CVal == INT64_MIN)
          return false;
        int64_t SignedD = IsSub ? -CVal : CVal;
        D.IsIdentity = SignedD == 0;
        D.Delta = SignedD;
        D.HasOv = HasOv;
        D.TrapCall = EP.TrapCall;
        if (HasOv)
          Spec.AnyOv = true;
        if (SignedD > 0) {
          if (Sign < 0)
            return false;
          Sign = 1;
        } else if (SignedD < 0) {
          if (Sign > 0)
            return false;
          Sign = -1;
        }
      }
      Spec.PerExit.push_back(D);
    }
    Specs.push_back(std::move(Spec));
  }

  // Only RedNexts may be used outside OuterL.
  for (llvm::BasicBlock *BB : OuterL->getBlocks()) {
    for (llvm::Instruction &I : *BB) {
      if (llvm::is_contained(RedNexts, static_cast<llvm::Value *>(&I)))
        continue;
      for (llvm::User *U : I.users()) {
        auto *UI = llvm::dyn_cast<llvm::Instruction>(U);
        if (!UI || !OuterL->contains(UI))
          return false;
      }
    }
  }

  // Build the 4-wide lockstep loop!
  llvm::Function *F = OuterHeader->getParent();
  llvm::LLVMContext &Ctx = F->getContext();
  llvm::Type *I1 = llvm::Type::getInt1Ty(Ctx);
  llvm::Type *I64 = llvm::Type::getInt64Ty(Ctx);
  auto *VecI1Ty = llvm::FixedVectorType::get(I1, VF);
  auto VecTy = [&](llvm::Type *T) {
    return llvm::FixedVectorType::get(T, VF);
  };

  auto *GuardBB = llvm::BasicBlock::Create(Ctx, "wvec.guard", F, OuterHeader);
  auto *VecHeaderBB = llvm::BasicBlock::Create(Ctx, "wvec.hdr", F, OuterHeader);
  auto *VecInnerBB = llvm::BasicBlock::Create(Ctx, "wvec.inner", F, OuterHeader);
  auto *VecPostBB = llvm::BasicBlock::Create(Ctx, "wvec.post", F, OuterHeader);
  auto *VecLatchBB = llvm::BasicBlock::Create(Ctx, "wvec.latch", F, OuterHeader);
  auto *TailCheckBB =
      llvm::BasicBlock::Create(Ctx, "wvec.tailchk", F, OuterHeader);
  auto *AfterLoopBB =
      llvm::BasicBlock::Create(Ctx, "wvec.after", F, OuterExit);

  // GuardBB: compute TC64, VecIters = TC64 / 4, VecDoneElems = TC64 & ~3.
  OuterPre->getTerminator()->replaceSuccessorWith(OuterHeader, GuardBB);
  llvm::IRBuilder<> B(GuardBB);
  B.CreateBr(VecHeaderBB);
  const llvm::SCEV *BTC64 = SE.getZeroExtendExpr(OuterBTC, I64);
  const llvm::SCEV *TC64Scev = SE.getAddExpr(BTC64, SE.getOne(I64));
  llvm::SCEVExpander Exp(SE, "wvec.tc");
  llvm::Value *TCVal =
      Exp.expandCodeFor(TC64Scev, I64, GuardBB->getTerminator());
  GuardBB->getTerminator()->eraseFromParent();
  B.SetInsertPoint(GuardBB);
  llvm::Value *VecIters = B.CreateLShr(TCVal, 2, "wvec.iters");
  llvm::Value *VecDoneElems = B.CreateAnd(
      TCVal, llvm::ConstantInt::get(I64, ~uint64_t(3)), "wvec.doneelems");
  llvm::Value *HasVec =
      B.CreateICmpUGT(TCVal, llvm::ConstantInt::get(I64, 3), "wvec.hasvec");
  B.CreateCondBr(HasVec, VecHeaderBB, TailCheckBB);

  // VecHeaderBB: setup IV_vec, reduction PHIs, and cloned SetupBBs.
  B.SetInsertPoint(VecHeaderBB);
  llvm::PHINode *VecK = B.CreatePHI(I64, 2, "wvec.k");
  VecK->addIncoming(llvm::ConstantInt::get(I64, 0), GuardBB);
  llvm::SmallVector<llvm::PHINode *, 4> VecRedPHIs;
  for (const RedSpec &Sp : Specs) {
    llvm::PHINode *RP =
        B.CreatePHI(Sp.PHI->getType(), 2, Sp.PHI->getName() + ".wvec");
    RP->addIncoming(Sp.Init, GuardBB);
    VecRedPHIs.push_back(RP);
  }

  llvm::DenseMap<llvm::Value *, llvm::Value *> VecMap;
  llvm::DenseMap<llvm::Value *, llvm::Value *> SplatCache;
  auto GetVec = [&](llvm::Value *Scalar) -> llvm::Value * {
    if (auto *V = VecMap.lookup(Scalar))
      return V;
    if (auto *V = SplatCache.lookup(Scalar))
      return V;
    llvm::Value *Sp = B.CreateVectorSplat(VF, Scalar, "wvec.splat");
    SplatCache[Scalar] = Sp;
    return Sp;
  };
  auto EmitVecInst = [&](llvm::Instruction &I, bool StripPoison) -> llvm::Value * {
    if (auto *BO = llvm::dyn_cast<llvm::BinaryOperator>(&I)) {
      llvm::Value *V = B.CreateBinOp(BO->getOpcode(), GetVec(BO->getOperand(0)),
                                     GetVec(BO->getOperand(1)), I.getName());
      if (auto *VI = llvm::dyn_cast<llvm::Instruction>(V)) {
        if (!StripPoison)
          VI->copyIRFlags(BO);
      }
      return V;
    }
    if (auto *UO = llvm::dyn_cast<llvm::UnaryOperator>(&I)) {
      llvm::Value *V = B.CreateUnOp(UO->getOpcode(), GetVec(UO->getOperand(0)),
                                    I.getName());
      if (auto *VI = llvm::dyn_cast<llvm::Instruction>(V); VI && !StripPoison)
        VI->copyIRFlags(UO);
      return V;
    }
    if (auto *CI = llvm::dyn_cast<llvm::CastInst>(&I)) {
      llvm::Value *V = B.CreateCast(CI->getOpcode(), GetVec(CI->getOperand(0)),
                                    VecTy(CI->getType()), I.getName());
      if (auto *VI = llvm::dyn_cast<llvm::Instruction>(V); VI && !StripPoison)
        VI->copyIRFlags(CI);
      return V;
    }
    if (auto *FC = llvm::dyn_cast<llvm::FCmpInst>(&I))
      return B.CreateFCmp(FC->getPredicate(), GetVec(FC->getOperand(0)),
                          GetVec(FC->getOperand(1)), I.getName());
    if (auto *IC = llvm::dyn_cast<llvm::ICmpInst>(&I))
      return B.CreateICmp(IC->getPredicate(), GetVec(IC->getOperand(0)),
                          GetVec(IC->getOperand(1)), I.getName());
    if (auto *SI = llvm::dyn_cast<llvm::SelectInst>(&I))
      return B.CreateSelect(GetVec(SI->getCondition()),
                            GetVec(SI->getTrueValue()),
                            GetVec(SI->getFalseValue()), I.getName());
    llvm_unreachable("unexpected instruction");
  };

  llvm::Value *KShift = B.CreateShl(VecK, 2, "wvec.k4");
  llvm::Value *KOff = B.CreateZExtOrTrunc(KShift, IV->getType(), "wvec.ivoff");
  llvm::Value *BaseIV = B.CreateAdd(IVInit, KOff, "wvec.ivbase");
  llvm::Value *SplatBaseIV = B.CreateVectorSplat(VF, BaseIV, "wvec.ivsplat");
  llvm::SmallVector<llvm::Constant *, 4> LaneIdxs;
  for (unsigned J = 0; J < VF; ++J)
    LaneIdxs.push_back(llvm::ConstantInt::get(IV->getType(), J));
  llvm::Value *VecIV = B.CreateAdd(
      SplatBaseIV, llvm::ConstantVector::get(LaneIdxs), "wvec.iv");
  VecMap[IV] = VecIV;

  for (llvm::BasicBlock *SBB : SetupBBs)
    for (llvm::Instruction &I : *SBB)
      if (!llvm::isa<llvm::PHINode>(&I) && !I.isTerminator())
        VecMap[&I] = EmitVecInst(I, /*StripPoison=*/false);
  B.CreateBr(VecInnerBB);

  // VecInnerBB: lockstep simulation across InnerSteps.
  B.SetInsertPoint(VecInnerBB);
  llvm::PHINode *ActivePHI = B.CreatePHI(VecI1Ty, 2, "wvec.act");
  ActivePHI->addIncoming(llvm::ConstantVector::getAllOnesValue(VecI1Ty),
                         VecHeaderBB);
  llvm::SmallVector<llvm::PHINode *, 4> TookExitPHIs(InnerSteps.size(), nullptr);
  for (unsigned SI = 0; SI < InnerSteps.size(); ++SI) {
    if (!InnerSteps[SI].ExitBB)
      continue;
    TookExitPHIs[SI] = B.CreatePHI(VecI1Ty, 2, "wvec.took");
    TookExitPHIs[SI]->addIncoming(llvm::Constant::getNullValue(VecI1Ty),
                                  VecHeaderBB);
  }
  llvm::SmallVector<std::pair<llvm::PHINode *, llvm::PHINode *>, 4> InnerPHIMap;
  for (llvm::PHINode &PN : InnerHeader->phis()) {
    llvm::PHINode *VP =
        B.CreatePHI(VecTy(PN.getType()), 2, PN.getName() + ".wvec");
    llvm::Value *InitScalar = PN.getIncomingValueForBlock(SetupBBs.back());
    llvm::Value *InitV = VecMap.lookup(InitScalar);
    if (!InitV)
      InitV = llvm::IRBuilder<>(VecHeaderBB->getTerminator())
                  .CreateVectorSplat(VF, InitScalar, "wvec.pin");
    VP->addIncoming(InitV, VecHeaderBB);
    VecMap[&PN] = VP;
    InnerPHIMap.push_back({&PN, VP});
  }

  llvm::SmallVector<llvm::PHINode *, 4> LiveOutCapPHIs;
  llvm::SmallVector<llvm::Value *, 4> CurCaps;
  for (llvm::PHINode *LO : LatchLiveOutPHIs) {
    llvm::Type *VT = VecTy(LO->getType());
    llvm::PHINode *CP = B.CreatePHI(VT, 2, LO->getName() + ".cap");
    CP->addIncoming(llvm::Constant::getNullValue(VT), VecHeaderBB);
    LiveOutCapPHIs.push_back(CP);
    CurCaps.push_back(CP);
  }

  llvm::Value *CurActive = ActivePHI;
  llvm::SmallVector<llvm::Value *, 4> TookExitNexts(InnerSteps.size(), nullptr);
  SplatCache.clear();
  for (unsigned SI = 0; SI < InnerSteps.size(); ++SI) {
    const InnerStep &St = InnerSteps[SI];
    for (llvm::Instruction &I : *St.BB)
      if (!llvm::isa<llvm::PHINode>(&I) && !I.isTerminator())
        VecMap[&I] = EmitVecInst(I, /*StripPoison=*/true);
    if (St.ExitBB) {
      llvm::Value *CondVec = GetVec(St.Cond);
      llvm::Value *StayVec =
          St.StayOnTrue ? CondVec : B.CreateNot(CondVec, "wvec.stay");
      llvm::Value *LeaveVec =
          St.StayOnTrue ? B.CreateNot(CondVec, "wvec.leave") : CondVec;
      llvm::Value *ExitedHere = B.CreateAnd(CurActive, LeaveVec, "wvec.ex");
      llvm::Value *TookNext =
          B.CreateOr(TookExitPHIs[SI], ExitedHere, "wvec.tookn");
      TookExitPHIs[SI]->addIncoming(TookNext, VecInnerBB);
      TookExitNexts[SI] = TookNext;
      if (!LatchLiveOutPHIs.empty()) {
        unsigned EI = StepToExitPath[SI];
        llvm::BasicBlock *LP = ExitPaths[EI].LatchPred;
        for (size_t LI = 0; LI < LatchLiveOutPHIs.size(); ++LI) {
          llvm::Value *InV = LatchLiveOutPHIs[LI]->getIncomingValueForBlock(LP);
          CurCaps[LI] = B.CreateSelect(ExitedHere, GetVec(InV), CurCaps[LI],
                                       "wvec.capn");
        }
      }
      CurActive = B.CreateAnd(CurActive, StayVec, "wvec.actn");
    }
  }
  ActivePHI->addIncoming(CurActive, VecInnerBB);
  for (size_t LI = 0; LI < LatchLiveOutPHIs.size(); ++LI)
    LiveOutCapPHIs[LI]->addIncoming(CurCaps[LI], VecInnerBB);
  for (auto &[OrigP, VP] : InnerPHIMap) {
    llvm::Value *BackScalar = OrigP->getIncomingValueForBlock(InnerLatch);
    VP->addIncoming(GetVec(BackScalar), VecInnerBB);
  }
  llvm::Value *AnyActive = B.CreateOrReduce(CurActive);
  B.CreateCondBr(AnyActive, VecInnerBB, VecPostBB);

  // VecPostBB -> VecLatchBB: reduce exit deltas per outer accumulator.
  B.SetInsertPoint(VecPostBB);
  llvm::BasicBlock *CurPostBB = VecPostBB;
  for (size_t LI = 0; LI < LatchLiveOutPHIs.size(); ++LI)
    VecMap[LatchLiveOutPHIs[LI]] = CurCaps[LI];
  auto BuildLatchVec = [&](auto &Self, llvm::Value *V) -> llvm::Value * {
    if (auto *Existing = VecMap.lookup(V))
      return Existing;
    if (auto *I = llvm::dyn_cast<llvm::Instruction>(V);
        I && I->getParent() == OuterLatch) {
      for (llvm::Value *Op : I->operands())
        Self(Self, Op);
      llvm::Value *Res = EmitVecInst(*I, /*StripPoison=*/false);
      VecMap[V] = Res;
      return Res;
    }
    return GetVec(V);
  };
  llvm::SmallVector<llvm::Value *, 4> VecRedNexts;
  llvm::SmallDenseMap<llvm::CallInst *, llvm::BasicBlock *, 2> TrapMap;

  for (size_t RI = 0; RI < Specs.size(); ++RI) {
    const RedSpec &Sp = Specs[RI];
    llvm::Value *RedCur = VecRedPHIs[RI];
    llvm::Value *RedNext = nullptr;
    if (Sp.DirectLatchDelta) {
      llvm::Value *VecD = BuildLatchVec(BuildLatchVec, Sp.DirectLatchDelta);
      if (Sp.DirectIsSub)
        VecD = B.CreateNeg(VecD, "wvec.negd");
      llvm::Value *BatchDelta = B.CreateAddReduce(VecD);
      RedNext = B.CreateAdd(RedCur, BatchDelta, "wvec.redn");
      VecRedNexts.push_back(RedNext);
      continue;
    }
    llvm::Type *RTy = Sp.PHI->getType();
    llvm::Type *VecRTy = VecTy(RTy);
    llvm::Value *LaneDelta = llvm::Constant::getNullValue(VecRTy);
    llvm::CallInst *FirstOvTrap = nullptr;
    for (size_t EI = 0; EI < ExitPaths.size(); ++EI) {
      const RedExitDelta &D = Sp.PerExit[EI];
      if (D.IsIdentity)
        continue;
      if (D.HasOv && !FirstOvTrap)
        FirstOvTrap = D.TrapCall;
      llvm::Value *Mask = TookExitNexts[ExitPaths[EI].StepIdx];
      llvm::Value *DVec =
          B.CreateVectorSplat(VF, llvm::ConstantInt::get(RTy, D.Delta, true));
      LaneDelta = B.CreateSelect(Mask, DVec, LaneDelta, "wvec.ld");
    }
    llvm::Value *BatchDelta = B.CreateAddReduce(LaneDelta);
    if (Sp.AnyOv && FirstOvTrap) {
      llvm::BasicBlock *TrapBB = TrapMap.lookup(FirstOvTrap);
      if (!TrapBB) {
        TrapBB = llvm::BasicBlock::Create(Ctx, "wvec.trap", F, VecLatchBB);
        llvm::IRBuilder<> TB(TrapBB);
        TB.Insert(FirstOvTrap->clone());
        TB.CreateUnreachable();
        TrapMap[FirstOvTrap] = TrapBB;
      }
      llvm::BasicBlock *OkBB =
          llvm::BasicBlock::Create(Ctx, "wvec.ok", F, VecLatchBB);
      llvm::Value *Ov = B.CreateBinaryIntrinsic(
          llvm::Intrinsic::sadd_with_overflow, RedCur, BatchDelta, nullptr,
          "wvec.ov");
      llvm::Value *OvFlag = B.CreateExtractValue(Ov, 1, "wvec.ovf");
      RedNext = B.CreateExtractValue(Ov, 0, "wvec.redn");
      B.CreateCondBr(OvFlag, TrapBB, OkBB);
      CurPostBB = OkBB;
      B.SetInsertPoint(CurPostBB);
    } else {
      RedNext = B.CreateAdd(RedCur, BatchDelta, "wvec.redn");
    }
    VecRedNexts.push_back(RedNext);
  }
  B.CreateBr(VecLatchBB);

  B.SetInsertPoint(VecLatchBB);
  llvm::Value *VecKNext =
      B.CreateAdd(VecK, llvm::ConstantInt::get(I64, 1), "wvec.kn");
  VecK->addIncoming(VecKNext, VecLatchBB);
  for (size_t RI = 0; RI < Specs.size(); ++RI)
    VecRedPHIs[RI]->addIncoming(VecRedNexts[RI], VecLatchBB);
  llvm::Value *VecDone = B.CreateICmpEQ(VecKNext, VecIters, "wvec.done");
  B.CreateCondBr(VecDone, TailCheckBB, VecHeaderBB);

  // TailCheckBB -> OuterHeader (remainder 1..3) or AfterLoopBB (remainder 0).
  B.SetInsertPoint(TailCheckBB);
  llvm::Value *IVTailOff =
      B.CreateZExtOrTrunc(VecDoneElems, IV->getType(), "wvec.tailoff");
  llvm::Value *IVTailStart = B.CreateAdd(IVInit, IVTailOff, "wvec.tailiv");
  llvm::SmallVector<llvm::PHINode *, 4> RedTailStarts;
  for (size_t RI = 0; RI < Specs.size(); ++RI) {
    llvm::PHINode *RTS = B.CreatePHI(Specs[RI].PHI->getType(), 2,
                                     Specs[RI].PHI->getName() + ".tail");
    RTS->addIncoming(Specs[RI].Init, GuardBB);
    RTS->addIncoming(VecRedNexts[RI], VecLatchBB);
    RedTailStarts.push_back(RTS);
  }
  llvm::Value *HasTail = B.CreateICmpNE(VecDoneElems, TCVal, "wvec.hastail");
  B.CreateCondBr(HasTail, OuterHeader, AfterLoopBB);

  // Rewire OuterHeader preheader incoming edge -> TailCheckBB.
  IV->replaceIncomingBlockWith(OuterPre, TailCheckBB);
  IV->setIncomingValueForBlock(TailCheckBB, IVTailStart);
  for (size_t RI = 0; RI < Specs.size(); ++RI) {
    Specs[RI].PHI->replaceIncomingBlockWith(OuterPre, TailCheckBB);
    Specs[RI].PHI->setIncomingValueForBlock(TailCheckBB, RedTailStarts[RI]);
  }

  // Rewire OuterLatch -> AfterLoopBB -> OuterExit and merge FinalRed.
  OuterLatch->getTerminator()->replaceSuccessorWith(OuterExit, AfterLoopBB);
  B.SetInsertPoint(AfterLoopBB);
  llvm::SmallVector<llvm::PHINode *, 4> FinalReds;
  for (size_t RI = 0; RI < Specs.size(); ++RI) {
    llvm::PHINode *FR = B.CreatePHI(Specs[RI].PHI->getType(), 2,
                                    Specs[RI].PHI->getName() + ".final");
    FR->addIncoming(RedTailStarts[RI], TailCheckBB);
    FR->addIncoming(Specs[RI].BackVal, OuterLatch);
    FinalReds.push_back(FR);
  }
  B.CreateBr(OuterExit);

  for (llvm::PHINode &PN : OuterExit->phis())
    PN.replaceIncomingBlockWith(OuterLatch, AfterLoopBB);

  for (size_t RI = 0; RI < Specs.size(); ++RI) {
    llvm::Value *OldExt = Specs[RI].BackVal;
    llvm::PHINode *NewExt = FinalReds[RI];
    llvm::SmallVector<llvm::Use *, 4> ExtUses;
    for (llvm::Use &U : OldExt->uses()) {
      auto *UI = llvm::dyn_cast<llvm::Instruction>(U.getUser());
      if (UI && !OuterL->contains(UI) && UI != NewExt)
        ExtUses.push_back(&U);
    }
    for (llvm::Use *U : ExtUses)
      U->set(NewExt);
  }
  return true;
}

static bool vectorizeCountedLoopsWithWhile(llvm::Module &M,
                                           llvm::TargetMachine &TM) {
  bool ChangedAny = false;
  for (llvm::Function &F : M) {
    if (F.isDeclaration())
      continue;
    llvm::SmallPtrSet<llvm::BasicBlock *, 8> VectorizedHeaders;
    bool ChangedFn;
    do {
      ChangedFn = false;
      llvm::LoopAnalysisManager LAM;
      llvm::FunctionAnalysisManager FAM;
      llvm::CGSCCAnalysisManager CGAM;
      llvm::ModuleAnalysisManager MAM;
      llvm::PassBuilder PB(&TM);
      PB.registerModuleAnalyses(MAM);
      PB.registerCGSCCAnalyses(CGAM);
      PB.registerFunctionAnalyses(FAM);
      PB.registerLoopAnalyses(LAM);
      PB.crossRegisterProxies(LAM, FAM, CGAM, MAM);
      llvm::LoopSimplifyPass().run(F, FAM);
      auto &LI = FAM.getResult<llvm::LoopAnalysis>(F);
      auto &SE = FAM.getResult<llvm::ScalarEvolutionAnalysis>(F);

      llvm::SmallVector<llvm::Loop *, 8> Worklist;
      for (llvm::Loop *L : LI)
        Worklist.push_back(L);
      while (!Worklist.empty()) {
        llvm::Loop *L = Worklist.pop_back_val();
        for (llvm::Loop *Sub : *L)
          Worklist.push_back(Sub);
        llvm::BasicBlock *Hdr = L->getHeader();
        if (VectorizedHeaders.count(Hdr))
          continue;
        if (tryVectorizeLoopWithWhile(L, LI, SE)) {
          VectorizedHeaders.insert(Hdr);
          ChangedFn = true;
          ChangedAny = true;
          break;
        }
      }
    } while (ChangedFn);
  }
  return ChangedAny;
}

/// LLVM's pipeline for OptLevel and SizeLevel, built by calling PassBuilder:
/// a pipeline asked for by name ("default<O1>", all the C API offers) turns
/// loop and SLP vectorization off at O1, whatever the options say.
static void runPipeline(llvm::Module &M, llvm::TargetMachine &TM,
                        unsigned OptLevel, unsigned SizeLevel,
                        std::optional<llvm::PGOOptions> PGOOpt) {
  llvm::LoopAnalysisManager LAM;
  llvm::FunctionAnalysisManager FAM;
  llvm::CGSCCAnalysisManager CGAM;
  llvm::ModuleAnalysisManager MAM;

  llvm::PipelineTuningOptions PTO;
  PTO.SLPVectorization = SizeLevel > 0 || OptLevel >= 2;
  llvm::PassBuilder PB(&TM, PTO, PGOOpt, /*PIC=*/nullptr);
  PB.registerModuleAnalyses(MAM);
  PB.registerCGSCCAnalyses(CGAM);
  PB.registerFunctionAnalyses(FAM);
  PB.registerLoopAnalyses(LAM);
  PB.crossRegisterProxies(LAM, FAM, CGAM, MAM);

  // LLVM has no Os and Oz pipelines: -Os runs O2's and -Oz O1's (the
  // definitions are marked optsize or minsize).
  llvm::OptimizationLevel Level;
  if (SizeLevel == 1)
    Level = llvm::OptimizationLevel::O2;
  else if (SizeLevel == 2)
    Level = llvm::OptimizationLevel::O1;
  else
    switch (OptLevel) {
    case 0:  Level = llvm::OptimizationLevel::O0; break;
    case 1:  Level = llvm::OptimizationLevel::O1; break;
    case 2:  Level = llvm::OptimizationLevel::O2; break;
    default: Level = llvm::OptimizationLevel::O3; break;
    }
  llvm::ModulePassManager MPM =
      OptLevel == 0 && SizeLevel == 0 ? PB.buildO0DefaultPipeline(Level)
                                      : PB.buildPerModuleDefaultPipeline(Level);
  MPM.run(M, MAM);
}

/// p3's passes, on M as the -O2 or -O3 pipeline left it, with that pipeline
/// again after each pass that changes M, to clean up.
static void runLatePasses(llvm::Module &M, llvm::TargetMachine &TM,
                          unsigned OptLevel) {
  auto Rerun = [&] { runPipeline(M, TM, OptLevel, 0, std::nullopt); };
  if (promoteMainGlobals(M))
    Rerun();
  if (foldVectorRecurrences(M, TM))
    Rerun();
  if (vectorizeCountedLoopsWithWhile(M, TM))
    Rerun();
}

/// p3.vector.lookup16(table, indices), as the target does it best: lane k of
/// the result is lane indices[k] of the table, or 0 for an index of 16 or
/// more (what NEON's tbl does; for pshufb, which uses the low four bits
/// unless the top one is set, the indices are saturated first).
bool p3::lowerTargetBuiltins(llvm::Module &M, llvm::TargetMachine &TM) {
  llvm::Function *Marker = M.getFunction("p3.vector.lookup16");
  if (!Marker)
    return false;
  llvm::Triple TT(M.getTargetTriple());
  llvm::SmallVector<llvm::CallInst *, 8> Calls;
  for (llvm::User *U : Marker->users())
    if (auto *CI = llvm::dyn_cast<llvm::CallInst>(U))
      Calls.push_back(CI);
  for (llvm::CallInst *CI : Calls) {
    llvm::IRBuilder<> B(CI);
    llvm::Value *T = CI->getArgOperand(0), *I = CI->getArgOperand(1);
    auto *VT = llvm::cast<llvm::FixedVectorType>(T->getType());
    bool SSSE3 = false;
    if (TT.isX86())
      if (const llvm::TargetSubtargetInfo *STI =
              TM.getSubtargetImpl(*CI->getFunction()))
        SSSE3 = STI->checkFeatures("+ssse3");
    llvm::Value *R;
    if (SSSE3) {
      llvm::Value *Sat = B.CreateBinaryIntrinsic(
          llvm::Intrinsic::uadd_sat, I,
          llvm::ConstantVector::getSplat(VT->getElementCount(),
                                         B.getInt8(0x70)),
          nullptr, "vlookup.sat");
      R = B.CreateIntrinsic(llvm::Intrinsic::x86_ssse3_pshuf_b_128, {},
                            {T, Sat}, nullptr, "vlookup");
    } else if (TT.isAArch64()) {
      R = B.CreateIntrinsic(llvm::Intrinsic::aarch64_neon_tbl1,
                            {VT, I->getType()}, {T, I}, nullptr, "vlookup");
    } else {
      R = llvm::Constant::getNullValue(VT);
      for (unsigned K = 0; K < VT->getNumElements(); ++K) {
        llvm::Value *Idx = B.CreateExtractElement(I, B.getInt32(K), "idx");
        llvm::Value *Lane = B.CreateExtractElement(
            T, B.CreateAnd(Idx, B.getInt8(15)), "lane");
        llvm::Value *In = B.CreateICmpULT(Idx, B.getInt8(16), "in");
        llvm::Value *V = B.CreateSelect(In, Lane, B.getInt8(0), "val");
        R = B.CreateInsertElement(R, V, B.getInt32(K), "vlookup");
      }
    }
    CI->replaceAllUsesWith(R);
    CI->eraseFromParent();
  }
  if (Marker->use_empty())
    Marker->eraseFromParent();
  return true;
}

void p3::shareDSOLocal(llvm::Module &M, llvm::Module &U) {
  for (llvm::GlobalValue &G : U.global_values()) {
    llvm::GlobalValue *Other = M.getNamedValue(G.getName());
    if (!Other || G.hasLocalLinkage() || Other->hasLocalLinkage() ||
        G.isDSOLocal() == Other->isDSOLocal())
      continue;
    G.setDSOLocal(true);
    Other->setDSOLocal(true);
  }
}

void p3::keepFramePointers(llvm::Module &M) {
  for (llvm::Function &F : M)
    if (!F.isDeclaration())
      F.addFnAttr("frame-pointer", "all");
}

void p3::fixAsmFrames(llvm::Module &M) {
  if (!llvm::Triple(M.getTargetTriple()).isX86())
    return;
  const llvm::DataLayout &DL = M.getDataLayout();
  llvm::Align Stack = DL.getStackAlignment().valueOrOne();
  for (llvm::Function &F : M) {
    // (what irAsm gives a routine with an asm block)
    if (F.isDeclaration() || !F.hasFnAttribute(llvm::Attribute::NoRedZone))
      continue;
    F.addFnAttr("no-realign-stack");
    llvm::SmallVector<llvm::AllocaInst *, 4> Over;
    for (llvm::Instruction &I : F.getEntryBlock())
      if (auto *A = llvm::dyn_cast<llvm::AllocaInst>(&I);
          A && A->isStaticAlloca() && A->getAlign() > Stack)
        Over.push_back(A);
    for (llvm::AllocaInst *A : Over) {
      // (only an alloca can have these)
      for (llvm::User *U : llvm::make_early_inc_range(A->users()))
        if (auto *II = llvm::dyn_cast<llvm::IntrinsicInst>(U);
            II && II->isLifetimeStartOrEnd())
          II->eraseFromParent();
      uint64_t Align = A->getAlign().value();
      uint64_t Size = A->getAllocationSize(DL)->getFixedValue();
      llvm::IRBuilder<> B(A);
      llvm::AllocaInst *Room = B.CreateAlloca(
          llvm::ArrayType::get(B.getInt8Ty(), Size + Align - Stack.value()));
      Room->setAlignment(Stack);
      llvm::Type *Int = DL.getIntPtrType(M.getContext());
      llvm::Value *At = B.CreatePtrAdd(
          Room, llvm::ConstantInt::get(Int, Align - Stack.value()));
      At = B.CreateIntrinsic(llvm::Intrinsic::ptrmask, {At->getType(), Int},
                             {At, llvm::ConstantInt::getSigned(
                                      Int, -(int64_t)Align)});
      At->takeName(A);
      A->replaceAllUsesWith(At);
      A->eraseFromParent();
    }
  }
}

void p3::addUnwindTables(llvm::Module &M) {
  // (a bare-metal target: they would only take up flash)
  llvm::Triple T(M.getTargetTriple());
  if (!T.isOSLinux() && !T.isOSDarwin() && !T.isOSWindows() &&
      !T.isOSFreeBSD())
    return;
  for (llvm::Function &F : M)
    if (!F.isDeclaration())
      F.setUWTableKind(llvm::UWTableKind::Default);
}

void p3::instrumentCoverage(llvm::Module &M, const std::string &File) {
  llvm::LLVMContext &C = M.getContext();
  llvm::Type *Int8 = llvm::Type::getInt8Ty(C);
  llvm::Type *Int32 = llvm::Type::getInt32Ty(C);
  llvm::PointerType *Ptr = llvm::PointerType::getUnqual(C);

  struct Line {
    std::string File, Routine;
    unsigned RoutineLine, Number;
    std::vector<llvm::Instruction *> Marks; ///< one per block it is in
  };
  std::vector<Line> Lines;
  for (llvm::Function &F : M) {
    llvm::DISubprogram *SP = F.getSubprogram();
    if (F.isDeclaration() || !SP)
      continue;
    std::map<std::pair<std::string, unsigned>, Line> Found;
    for (llvm::BasicBlock &BB : F) {
      std::set<std::pair<std::string, unsigned>> Seen;
      for (llvm::Instruction &I : BB) {
        const llvm::DebugLoc &DL = I.getDebugLoc();
        if (!DL || !DL.getLine() || llvm::isa<llvm::PHINode>(I) ||
            llvm::isa<llvm::AllocaInst>(I) || I.isEHPad())
          continue;
        auto *Scope = llvm::cast<llvm::DIScope>(DL.getScope());
        llvm::SmallString<256> Path(Scope->getFilename());
        if (!llvm::sys::path::is_absolute(Path)) {
          Path = Scope->getDirectory();
          llvm::sys::path::append(Path, Scope->getFilename());
        }
        std::pair<std::string, unsigned> Key(std::string(Path), DL.getLine());
        if (!Seen.insert(Key).second)
          continue;
        Line &L = Found[Key];
        L.File = Key.first;
        L.Routine = SP->getName().str();
        L.RoutineLine = SP->getLine();
        L.Number = Key.second;
        L.Marks.push_back(&I);
      }
    }
    // The heading's line holds only the routine's entry code, unless the
    // whole routine is on it. A unit's initialization with no statements has
    // only its 'end.'.
    if (F.getName().ends_with("$init") && Found.size() <= 1)
      continue;
    bool OnlyHeading = llvm::all_of(Found, [&](const auto &E) {
      return E.second.Number == SP->getLine();
    });
    for (auto &E : Found)
      if (OnlyHeading || E.second.Number != SP->getLine())
        Lines.push_back(std::move(E.second));
  }
  if (Lines.empty())
    return;

  auto *HitsType = llvm::ArrayType::get(Int8, Lines.size());
  auto *Hits = new llvm::GlobalVariable(
      M, HitsType, false, llvm::GlobalValue::PrivateLinkage,
      llvm::ConstantAggregateZero::get(HitsType), "p3.cov.hits");
  std::map<std::string, llvm::Constant *> Strings;
  llvm::IRBuilder<> B(C);
  auto Text = [&](const std::string &S) {
    llvm::Constant *&G = Strings[S];
    if (!G)
      G = B.CreateGlobalString(S, "p3.cov.str", 0, &M);
    return G;
  };
  auto *EntryType = llvm::StructType::get(C, {Ptr, Ptr, Int32, Int32, Ptr});
  std::vector<llvm::Constant *> Entries;
  for (size_t N = 0; N < Lines.size(); ++N) {
    llvm::Constant *Index[] = {llvm::ConstantInt::get(Int32, 0),
                               llvm::ConstantInt::get(Int32, N)};
    llvm::Constant *Hit = llvm::ConstantExpr::getInBoundsGetElementPtr(
        HitsType, Hits, Index);
    for (llvm::Instruction *I : Lines[N].Marks) {
      B.SetInsertPoint(I);
      B.SetCurrentDebugLocation(I->getDebugLoc());
      B.CreateStore(llvm::ConstantInt::get(Int8, 1), Hit);
    }
    Entries.push_back(llvm::ConstantStruct::get(
        EntryType,
        {Text(Lines[N].File), Text(Lines[N].Routine),
         llvm::ConstantInt::get(Int32, Lines[N].RoutineLine),
         llvm::ConstantInt::get(Int32, Lines[N].Number), Hit}));
  }
  auto *TableType = llvm::ArrayType::get(EntryType, Entries.size());
  auto *Table = new llvm::GlobalVariable(
      M, TableType, true, llvm::GlobalValue::PrivateLinkage,
      llvm::ConstantArray::get(TableType, Entries), "p3.cov.table");
  auto *Ctor = llvm::Function::Create(
      llvm::FunctionType::get(llvm::Type::getVoidTy(C), false),
      llvm::GlobalValue::InternalLinkage, "p3.cov.register", M);
  B.SetInsertPoint(llvm::BasicBlock::Create(C, "", Ctor));
  B.SetCurrentDebugLocation(llvm::DebugLoc());
  llvm::FunctionCallee Register = M.getOrInsertFunction(
      "__pas_cov_register", llvm::Type::getVoidTy(C), Ptr, Int32, Ptr);
  B.CreateCall(Register, {Table, llvm::ConstantInt::get(Int32, Entries.size()),
                          Text(File)});
  B.CreateRetVoid();
  llvm::appendToGlobalCtors(M, Ctor, 65535);
}

void p3_instrument_coverage(LLVMModuleRef M, const char *File) {
  p3::instrumentCoverage(*llvm::unwrap(M), File);
}

void p3_keep_frame_pointers(LLVMModuleRef M) {
  p3::keepFramePointers(*llvm::unwrap(M));
}

void p3_share_dso_local(LLVMModuleRef M, LLVMModuleRef U) {
  p3::shareDSOLocal(*llvm::unwrap(M), *llvm::unwrap(U));
}

void p3_fix_asm_frames(LLVMModuleRef M) {
  p3::fixAsmFrames(*llvm::unwrap(M));
}

void p3_add_unwind_tables(LLVMModuleRef M) {
  p3::addUnwindTables(*llvm::unwrap(M));
}

void p3_lower_target_builtins(LLVMModuleRef M, LLVMTargetMachineRef TM) {
  p3::lowerTargetBuiltins(*llvm::unwrap(M),
                          *reinterpret_cast<llvm::TargetMachine *>(TM));
}

/// On Linux LLVM leaves it to the driver to pull the profile runtime out of
/// its library (clang passes -u __llvm_profile_runtime): the module refers to
/// it, as LLVM's own modules do on other systems. Without this the program
/// counts and writes nothing.
static void referToProfileRuntime(llvm::Module &M) {
  llvm::Triple TT(M.getTargetTriple());
  if (!TT.isOSLinux() || M.getFunction("__llvm_profile_runtime_user"))
    return;
  llvm::Type *Int32 = llvm::Type::getInt32Ty(M.getContext());
  auto *Var = llvm::cast<llvm::GlobalVariable>(
      M.getOrInsertGlobal("__llvm_profile_runtime", Int32));
  Var->setVisibility(llvm::GlobalValue::HiddenVisibility);
  auto *User = llvm::Function::Create(
      llvm::FunctionType::get(Int32, false),
      llvm::GlobalValue::LinkOnceODRLinkage, "__llvm_profile_runtime_user", M);
  User->addFnAttr(llvm::Attribute::NoInline);
  User->setVisibility(llvm::GlobalValue::HiddenVisibility);
  User->setComdat(M.getOrInsertComdat(User->getName()));
  llvm::IRBuilder<> B(llvm::BasicBlock::Create(M.getContext(), "", User));
  B.CreateRet(B.CreateLoad(Int32, Var));
  llvm::appendToCompilerUsed(M, {User});
}

void p3::optimizeModule(llvm::Module &M, llvm::TargetMachine &TM,
                        unsigned OptLevel, unsigned SizeLevel,
                        const std::string &ProfileGen,
                        const std::string &ProfileUse, bool MergeChecks) {
  std::optional<llvm::PGOOptions> PGOOpt;
  if (!ProfileUse.empty())
    PGOOpt.emplace(ProfileUse, "", "", "", llvm::PGOOptions::IRUse);
  else if (!ProfileGen.empty())
    // ("true": a bare option, the runtime's default file name)
    PGOOpt = llvm::PGOOptions(ProfileGen == "true" ? std::string() : ProfileGen,
                              "", "", "", llvm::PGOOptions::IRInstr);
  runPipeline(M, TM, OptLevel, SizeLevel, PGOOpt);
  if (!ProfileGen.empty() && ProfileUse.empty())
    referToProfileRuntime(M);
  if (OptLevel >= 2 && SizeLevel == 0 && ProfileGen.empty() &&
      ProfileUse.empty()) {
    runLatePasses(M, TM, OptLevel);
    if (MergeChecks)
      mergeIndexChecks(M, TM);
  }
}

void p3::reportChecks(llvm::Module &M, llvm::raw_ostream &OS) {
  struct Place {
    std::string File;
    unsigned Line = 0, Col = 0;
    std::string Msg;
    bool operator<(const Place &O) const {
      return std::tie(File, Line, Col, Msg) < std::tie(O.File, O.Line, O.Col, O.Msg);
    }
  };
  std::map<Place, unsigned> Found;
  auto Text = [](llvm::Value *V) -> std::optional<std::string> {
    llvm::StringRef S;
    if (V && llvm::getConstantStringInfo(V, S))
      return S.str();
    return std::nullopt;
  };
  // "file:line:col" (the text of an exception check) as a place.
  auto FromWhere = [](const std::string &W, Place &P) {
    size_t C2 = W.rfind(':');
    if (C2 == std::string::npos || C2 == 0)
      return false;
    size_t C1 = W.rfind(':', C2 - 1);
    if (C1 == std::string::npos)
      return false;
    P.File = W.substr(0, C1);
    P.Line = std::strtoul(W.c_str() + C1 + 1, nullptr, 10);
    P.Col = std::strtoul(W.c_str() + C2 + 1, nullptr, 10);
    return true;
  };
  // A PasLoc { file, line, column } as a place.
  auto FromLoc = [&](llvm::Value *V, Place &P) {
    auto *G = llvm::dyn_cast<llvm::GlobalVariable>(V->stripPointerCasts());
    auto *Rec = G && G->hasInitializer()
                    ? llvm::dyn_cast<llvm::ConstantStruct>(G->getInitializer())
                    : nullptr;
    if (!Rec || Rec->getNumOperands() != 3)
      return false;
    auto File = Text(Rec->getOperand(0));
    auto *Ln = llvm::dyn_cast<llvm::ConstantInt>(Rec->getOperand(1));
    auto *Co = llvm::dyn_cast<llvm::ConstantInt>(Rec->getOperand(2));
    if (!File || !Ln || !Co)
      return false;
    P.File = *File;
    P.Line = Ln->getZExtValue();
    P.Col = Co->getZExtValue();
    return true;
  };
  // The optimizer drops a parameter that is the same in every call of a
  // routine: what it was is then in the routine. Reads what a call (of the
  // checks, or in their routine) says into Msg and P; whether P was found.
  auto Read = [&](llvm::CallBase &CB, std::optional<std::string> &Msg, Place &P) {
    bool Found = false;
    for (unsigned A = 0, N = CB.arg_size(); A < N; ++A) {
      auto *G = llvm::dyn_cast<llvm::GlobalVariable>(
          CB.getArgOperand(A)->stripPointerCasts());
      if (!G)
        continue;
      if (G->getName().starts_with(".rterr")) {
        if (!Msg)
          Msg = Text(G);
      } else if (Found) {
        continue;
      } else if (G->getName().starts_with(".where")) {
        auto W = Text(G);
        Found = W && FromWhere(*W, P);
      } else if (G->getName().starts_with(".file") && A + 2 < N) {
        // (the fields of the PasLoc, as the routine prints them)
        auto File = Text(G);
        auto *Ln = llvm::dyn_cast<llvm::ConstantInt>(CB.getArgOperand(A + 1));
        auto *Co = llvm::dyn_cast<llvm::ConstantInt>(CB.getArgOperand(A + 2));
        if (File && Ln && Co) {
          P.File = *File;
          P.Line = Ln->getZExtValue();
          P.Col = Co->getZExtValue();
          Found = true;
        }
      } else {
        Found = FromLoc(G, P);
      }
    }
    return Found;
  };
  // (a copy of the routine for some calls is named with a suffix)
  auto Is = [](llvm::StringRef Name, llvm::StringRef Routine) {
    return Name.consume_front(Routine) && (Name.empty() || Name[0] == '.');
  };
  std::map<std::string, unsigned> Unplaced; // by message
  for (llvm::Function &F : M)
    for (llvm::BasicBlock &BB : F)
      for (llvm::Instruction &I : BB) {
        auto *CB = llvm::dyn_cast<llvm::CallBase>(&I);
        llvm::Function *Callee = CB ? CB->getCalledFunction() : nullptr;
        if (!Callee)
          continue;
        llvm::StringRef Name = Callee->getName();
        std::optional<std::string> Msg;
        if (Is(Name, "__pas_raise_overflow"))
          Msg = "integer overflow";
        else if (Is(Name, "__pas_raise_divzero"))
          Msg = "division by zero";
        else if (!Is(Name, "__pas_runtime_error_at"))
          continue;
        Place P;
        bool Placed = Read(*CB, Msg, P);
        // Then the calls in its routine, and in those that it calls (the raise
        // routines pass the place on, and that parameter can be gone too).
        llvm::SmallVector<llvm::Function *, 8> Bodies{Callee};
        for (size_t B = 0; B < Bodies.size() && (!Placed || !Msg); ++B)
          for (llvm::BasicBlock &CBB : *Bodies[B])
            for (llvm::Instruction &CI : CBB)
              if (auto *Inner = llvm::dyn_cast<llvm::CallBase>(&CI)) {
                Place Q;
                if (Read(*Inner, Msg, Q) && !Placed) {
                  P = Q;
                  Placed = true;
                }
                llvm::Function *Next = Inner->getCalledFunction();
                if (Next && !Next->isDeclaration() && !llvm::is_contained(Bodies, Next))
                  Bodies.push_back(Next);
              }
        P.Msg = Msg.value_or("run-time error");
        // (never left out: the count would say that there are fewer)
        if (!Placed)
          ++Unplaced[P.Msg];
        else if (!isLibraryPath(P.File))
          ++Found[P];
      }
  for (auto &[P, N] : Found) {
    OS << P.File << ':' << P.Line << ':' << P.Col << ": check remains: "
       << P.Msg;
    if (N > 1)
      OS << " (" << N << " copies)";
    OS << '\n';
  }
  size_t Total = Found.size();
  for (auto &[Msg, N] : Unplaced) {
    OS << "p3: check remains, its place is not known: " << Msg;
    if (N > 1)
      OS << " (" << N << " times)";
    OS << '\n';
    Total += N;
  }
  OS << "p3: " << Total << (Total == 1 ? " check remains\n" : " checks remain\n");
}

void p3_report_checks(LLVMModuleRef M) {
  p3::reportChecks(*llvm::unwrap(M), llvm::errs());
}

void p3_optimize_module(LLVMModuleRef M, LLVMTargetMachineRef TM,
                        unsigned OptLevel, unsigned SizeLevel,
                        int MergeChecks) {
  // LLVM's own conversion for target machines is private to its C API.
  p3::optimizeModule(*llvm::unwrap(M),
                     *reinterpret_cast<llvm::TargetMachine *>(TM), OptLevel,
                     SizeLevel, "", "", MergeChecks != 0);
}
