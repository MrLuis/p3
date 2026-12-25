// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===-- MergeChecks.cpp - One check for neighbouring indexes --------------===//
//
// a[i], a[i + 1], a[i + 2], a[i + 3] have a check each, of the index and of
// the addition. Where such checks follow each other in a loop, this pass
// tests them all at once and runs a copy of the code without them:
//
//      check i     ...  check i + 3
//   ->
//      if i and i + 3 are both in range: the copy, without the checks
//      else:                             the code as it was
//
// The error stays exact, because nothing is moved: when any of the checks
// would fail, the original code runs, up to the one that does. No reasoning
// about memory is needed: checks are merged only when they compare with the
// same SSA value, so a length read again after a store that may change it is
// another length.
//
// Shared by both compilers, like LatePasses.cpp, and with the same rule: it
// depends on nothing of p3 but that header.
//
//===----------------------------------------------------------------------===//
#include "p3/CodeGen/LatePasses.h"

#include "llvm/ADT/MapVector.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/DebugInfo.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/MDBuilder.h"
#include "llvm/IR/Module.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Target/TargetMachine.h"
#include "llvm/Transforms/AggressiveInstCombine/AggressiveInstCombine.h"
#include "llvm/Transforms/InstCombine/InstCombine.h"
#include "llvm/Transforms/Scalar/EarlyCSE.h"
#include "llvm/Transforms/Scalar/SimplifyCFG.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"
#include "llvm/Transforms/Utils/Cloning.h"

#include <optional>
#include <vector>

namespace {

/// The largest constant added to an index that is looked at.
constexpr int64_t MaxOffset = 1 << 16;
/// The most instructions that are copied for one merged check.
constexpr size_t MaxCopied = 250;
/// The fewest checks that a merged one must replace.
constexpr unsigned MinReplaced = 3;

/// A value as Base + Offset. Base may be narrower than the value, which is
/// then sign-extended somewhere between the additions. The two are equal only
/// where none of the additions wraps.
struct Sum {
  llvm::Value *Base;
  int64_t Offset;
  /// Every partial sum lies between Base and Base + Offset, or one that is
  /// extended may not.
  bool Monotone = true;
};

/// A block that ends in a check: it goes on to Next, or to an error.
struct Check {
  llvm::BasicBlock *BB;
  llvm::BasicBlock *Next;
  /// What it checks: that the index X is below Length, or that Add does not
  /// overflow. Neither: another check, which stays.
  llvm::Value *Length = nullptr;
  Sum X = {nullptr, 0};
  llvm::WithOverflowInst *Add = nullptr;
};

/// The checks of one Base against one Length.
struct Group {
  int64_t MaxIndex = -1;
  unsigned Indexes = 0;
  /// Which checks (positions in the chain) the merged one replaces.
  llvm::SmallVector<size_t, 16> Replaced;
};

Sum decompose(llvm::Value *V) {
  Sum S = {V, 0};
  bool Extended = false;
  while (true) {
    llvm::Value *L = nullptr;
    llvm::ConstantInt *C = nullptr;
    if (auto *X = llvm::dyn_cast<llvm::CastInst>(S.Base);
        X && X->getSrcTy()->isIntegerTy(32) &&
        (llvm::isa<llvm::SExtInst>(X) ||
         (llvm::isa<llvm::ZExtInst>(X) && X->hasNonNeg()))) {
      S.Base = X->getOperand(0);
      S.Monotone &= S.Offset >= 0;
      Extended = true;
      continue;
    }
    if (auto *E = llvm::dyn_cast<llvm::ExtractValueInst>(S.Base)) {
      auto *O = llvm::dyn_cast<llvm::WithOverflowInst>(E->getAggregateOperand());
      if (O && E->getIndices()[0] == 0 &&
          O->getIntrinsicID() == llvm::Intrinsic::sadd_with_overflow) {
        L = O->getLHS();
        C = llvm::dyn_cast<llvm::ConstantInt>(O->getRHS());
      }
    } else if (auto *A = llvm::dyn_cast<llvm::BinaryOperator>(S.Base)) {
      if (A->getOpcode() == llvm::Instruction::Add ||
          (A->getOpcode() == llvm::Instruction::Or &&
           llvm::cast<llvm::PossiblyDisjointInst>(A)->isDisjoint())) {
        L = A->getOperand(0);
        C = llvm::dyn_cast<llvm::ConstantInt>(A->getOperand(1));
      }
    }
    if (!C || C->getBitWidth() > 64 || C->getSExtValue() > MaxOffset ||
        C->getSExtValue() < -MaxOffset)
      return S;
    int64_t Off = S.Offset + C->getSExtValue();
    if (Off > MaxOffset || Off < -MaxOffset)
      return S;
    // (before an extension: what is extended must be in range by itself)
    if (Extended && C->isNegative())
      S.Monotone = false;
    S.Base = L;
    S.Offset = Off;
  }
}

/// A block that only reports an error: control does not come back from it.
bool isErrorBlock(llvm::BasicBlock *BB) {
  return llvm::isa<llvm::UnreachableInst>(BB->getTerminator());
}

/// The check that BB ends in, if it does.
std::optional<Check> checkAtEnd(llvm::BasicBlock *BB) {
  auto *Br = llvm::dyn_cast<llvm::CondBrInst>(BB->getTerminator());
  if (!Br)
    return std::nullopt;
  llvm::BasicBlock *True = Br->getSuccessor(0), *False = Br->getSuccessor(1);
  if (isErrorBlock(True) == isErrorBlock(False))
    return std::nullopt;
  bool OkIfTrue = isErrorBlock(False);
  Check C;
  C.BB = BB;
  C.Next = OkIfTrue ? True : False;
  llvm::Value *Cond = Br->getCondition();
  if (auto *Cmp = llvm::dyn_cast<llvm::ICmpInst>(Cond)) {
    llvm::CmpPredicate P =
        OkIfTrue ? Cmp->getPredicate() : Cmp->getInversePredicate();
    llvm::Value *L = Cmp->getOperand(0), *R = Cmp->getOperand(1);
    if (P == llvm::ICmpInst::ICMP_UGT) {
      std::swap(L, R);
      P = llvm::ICmpInst::ICMP_ULT;
    }
    if (P == llvm::ICmpInst::ICMP_ULT && L->getType()->isIntegerTy() &&
        L->getType()->getIntegerBitWidth() >= 32 && !llvm::isa<llvm::Constant>(L)) {
      C.X = decompose(L);
      C.Length = R;
    }
  } else if (auto *E = llvm::dyn_cast<llvm::ExtractValueInst>(Cond)) {
    auto *O = llvm::dyn_cast<llvm::WithOverflowInst>(E->getAggregateOperand());
    if (O && E->getIndices()[0] == 1 && !OkIfTrue &&
        O->getIntrinsicID() == llvm::Intrinsic::sadd_with_overflow &&
        llvm::isa<llvm::ConstantInt>(O->getRHS()))
      C.Add = O;
  }
  return C;
}

/// Whether a second copy of BB's instructions may exist.
bool canCopy(llvm::BasicBlock &BB) {
  for (llvm::Instruction &I : BB) {
    if (llvm::isa<llvm::AllocaInst>(I) || I.getType()->isTokenTy())
      return false;
    if (auto *CB = llvm::dyn_cast<llvm::CallBase>(&I))
      if (CB->isInlineAsm() || CB->cannotDuplicate() || CB->isConvergent() ||
          CB->hasFnAttr(llvm::Attribute::ReturnsTwice) ||
          CB->getIntrinsicID() ==
              llvm::Intrinsic::experimental_noalias_scope_decl)
        return false;
  }
  return true;
}

/// Whether an instruction of BB uses a value that VMap has a copy of.
bool usesValuesOf(llvm::BasicBlock &BB, llvm::ValueToValueMapTy &VMap) {
  for (llvm::Instruction &I : BB)
    for (llvm::Value *Op : I.operands())
      if (llvm::isa<llvm::Instruction>(Op) &&
          llvm::cast<llvm::Instruction>(Op)->getParent() != &BB &&
          VMap.count(Op))
        return true;
  return false;
}

using GroupMap =
    llvm::MapVector<std::pair<llvm::Value *, llvm::Value *>, Group>;

/// The groups of Chain worth a merged check at the end of its first block.
GroupMap findGroups(llvm::ArrayRef<Check> Chain, llvm::DominatorTree &DT) {
  llvm::Instruction *At = Chain.front().BB->getTerminator();
  auto Known = [&](llvm::Value *V) { // is V computed by then?
    auto *I = llvm::dyn_cast<llvm::Instruction>(V);
    return !I || DT.dominates(I, At);
  };
  GroupMap Groups;
  for (size_t I = 0; I < Chain.size(); ++I) {
    const Check &C = Chain[I];
    if (!C.Length || C.X.Offset < 0 || !C.X.Monotone ||
        !Known(C.X.Base) || !Known(C.Length))
      continue;
    Group &G = Groups[{C.X.Base, C.Length}];
    G.MaxIndex = std::max(G.MaxIndex, C.X.Offset);
    ++G.Indexes;
    G.Replaced.push_back(I);
  }
  // 0 <= Base and Base + MaxIndex < Length: then no sum of Base and up to
  // MaxIndex + 1 overflows, in the type of Length, and the test sees to it
  // for a narrower one. (One group is enough to prove an addition.)
  for (size_t I = 0; I < Chain.size(); ++I) {
    if (!Chain[I].Add)
      continue;
    Sum L = decompose(Chain[I].Add->getLHS());
    int64_t From = L.Offset;
    const llvm::APInt &Step =
        llvm::cast<llvm::ConstantInt>(Chain[I].Add->getRHS())->getValue();
    if (Step.getSignificantBits() > 32)
      continue;
    int64_t To = From + Step.getSExtValue();
    for (auto &[Key, G] : Groups)
      if (Key.first == L.Base && From >= 0 && To >= 0 &&
          L.Monotone && From <= G.MaxIndex + 1 && To <= G.MaxIndex + 1) {
        G.Replaced.push_back(I);
        break;
      }
  }
  Groups.remove_if([](auto &P) {
    return P.second.Indexes < 2 || P.second.Replaced.size() < MinReplaced;
  });
  return Groups;
}

/// Adds the test and the copy for Chain, whose first and last checks are
/// among those that Groups replaces.
void versionChain(llvm::ArrayRef<Check> Chain, GroupMap &Groups,
                  llvm::DominatorTree &DT, llvm::LoopInfo &LI) {
  llvm::BasicBlock *First = Chain.front().BB, *Last = Chain.back().BB;
  llvm::Function *F = First->getParent();
  llvm::LLVMContext &Ctx = F->getContext();

  // Where the two ways meet again: a block of its own.
  llvm::BasicBlock *Next = Chain.back().Next;
  llvm::BasicBlock *Join = llvm::BasicBlock::Create(Ctx, "in.range.join", F, Next);
  llvm::UncondBrInst::Create(Next, Join)
      ->setDebugLoc(Last->getTerminator()->getDebugLoc());
  Last->getTerminator()->replaceSuccessorWith(Next, Join);
  for (llvm::PHINode &P : Next->phis())
    P.replaceIncomingBlockWith(Last, Join);
  if (llvm::Loop *L = LI.getLoopFor(Next); L && L->contains(Last))
    L->addBasicBlockToLoop(Join, LI);
  DT.recalculate(*F);

  // The original code, from the end of the first block: the slow way.
  llvm::BasicBlock *Slow =
      llvm::SplitBlock(First, First->getTerminator(), &DT, &LI);
  Slow->setName(First->getName() + ".checked");

  llvm::SmallVector<llvm::BasicBlock *, 16> Old = {Slow};
  for (const Check &C : Chain.drop_front())
    Old.push_back(C.BB);
  llvm::DenseSet<size_t> Replaced;
  for (auto &[Key, G] : Groups)
    Replaced.insert(G.Replaced.begin(), G.Replaced.end());

  llvm::ValueToValueMapTy VMap;
  llvm::SmallVector<llvm::BasicBlock *, 16> New;
  for (llvm::BasicBlock *BB : Old) {
    llvm::BasicBlock *Copy = llvm::CloneBasicBlock(BB, VMap, ".merged", F);
    VMap[BB] = Copy;
    New.push_back(Copy);
    if (llvm::Loop *L = LI.getLoopFor(BB))
      L->addBasicBlockToLoop(Copy, LI);
  }
  llvm::remapInstructionsInBlocks(New, VMap);

  for (size_t I = 0; I < New.size(); ++I) {
    llvm::BasicBlock *Next = I + 1 < New.size() ? New[I + 1] : Join;
    if (!Replaced.contains(I))
      continue; // (its error block, a copy's too, is the original's)
    llvm::Instruction *T = New[I]->getTerminator();
    llvm::UncondBrInst::Create(Next, T->getIterator())
        ->setDebugLoc(T->getDebugLoc());
    T->eraseFromParent();
    // The addition, now that it is known not to overflow.
    if (llvm::WithOverflowInst *O = Chain[I].Add) {
      auto It = VMap.find(O);
      if (It == VMap.end()) // (computed before the test)
        continue;
      auto *CO = llvm::cast<llvm::WithOverflowInst>(It->second);
      llvm::IRBuilder<> B(CO);
      llvm::Value *Add = B.CreateNSWAdd(CO->getLHS(), CO->getRHS());
      for (llvm::User *U : llvm::make_early_inc_range(CO->users()))
        if (auto *E = llvm::dyn_cast<llvm::ExtractValueInst>(U);
            E && E->getIndices()[0] == 0) {
          E->replaceAllUsesWith(Add);
          E->eraseFromParent();
        }
    }
  }

  // The checks that stay in the copy: an error block that uses a value of the
  // copied code is copied too, and any other is shared.
  for (size_t I = 0; I < New.size(); ++I) {
    if (Replaced.contains(I))
      continue;
    llvm::Instruction *T = New[I]->getTerminator();
    for (unsigned N = 0; N < T->getNumSuccessors(); ++N) {
      llvm::BasicBlock *S = T->getSuccessor(N);
      if (!isErrorBlock(S))
        continue;
      if (!usesValuesOf(*S, VMap)) {
        for (llvm::PHINode &P : S->phis())
          P.addIncoming(P.getIncomingValueForBlock(Old[I]), New[I]);
        continue;
      }
      llvm::BasicBlock *Copy = llvm::CloneBasicBlock(S, VMap, ".merged", F);
      for (llvm::PHINode &P : llvm::make_early_inc_range(Copy->phis())) {
        P.replaceAllUsesWith(P.getIncomingValueForBlock(Old[I]));
        P.eraseFromParent();
      }
      llvm::remapInstructionsInBlocks({Copy}, VMap);
      T->setSuccessor(N, Copy);
    }
  }

  // The test.
  llvm::Instruction *OldTerm = First->getTerminator();
  llvm::IRBuilder<> B(OldTerm);
  llvm::Value *Fast = nullptr;
  for (auto &[Key, G] : Groups) {
    auto [Base, Length] = Key;
    // The first check looks at its own operands whatever happens; the others
    // are looked at earlier than they were, perhaps where they were not.
    if (G.Replaced.front() != 0) {
      Base = B.CreateFreeze(Base);
      Length = B.CreateFreeze(Length);
    }
    llvm::Type *T = Length->getType();
    // max(Length - MaxIndex, 0), which is not negative as a signed number:
    // an unsigned comparison with it rejects a negative Base too.
    llvm::Value *Room = B.CreateBinaryIntrinsic(
        llvm::Intrinsic::ssub_sat, Length,
        llvm::ConstantInt::get(T, G.MaxIndex));
    Room = B.CreateBinaryIntrinsic(llvm::Intrinsic::smax, Room,
                                   llvm::ConstantInt::get(T, 0));
    if (Base->getType() != T) {
      // No sum up to Base + MaxIndex + 1 leaves the narrower type either.
      int64_t Most = llvm::APInt::getSignedMaxValue(
                         Base->getType()->getIntegerBitWidth())
                         .getSExtValue();
      Room = B.CreateBinaryIntrinsic(
          llvm::Intrinsic::smin, Room,
          llvm::ConstantInt::get(T, Most - G.MaxIndex));
      Base = B.CreateSExt(Base, T);
    }
    llvm::Value *Ok = B.CreateICmpULT(Base, Room, "in.range");
    Fast = Fast ? B.CreateAnd(Fast, Ok) : Ok;
  }
  B.CreateCondBr(Fast, New.front(), Slow,
                 llvm::MDBuilder(Ctx).createLikelyBranchWeights());
  OldTerm->eraseFromParent();
  DT.recalculate(*F);

  // What the code after them uses comes from the way that was taken.
  for (llvm::BasicBlock *BB : Old)
    for (llvm::Instruction &I : *BB) {
      llvm::PHINode *P = nullptr;
      for (llvm::Use &U : llvm::make_early_inc_range(I.uses())) {
        if (U.getUser() == P || !DT.dominates(Join, U))
          continue;
        if (!P) {
          P = llvm::PHINode::Create(I.getType(), 2, I.getName() + ".either");
          P->insertBefore(Join->begin());
          P->addIncoming(&I, Old.back());
          P->addIncoming(VMap[&I], New.back());
        }
        U.set(P);
      }
      llvm::SmallVector<llvm::DbgVariableRecord *, 4> Dbg;
      llvm::findDbgUsers(&I, Dbg);
      for (llvm::DbgVariableRecord *R : Dbg)
        if (DT.dominates(Join, R->getParent()))
          R->replaceVariableLocationOp(
              &I, P ? static_cast<llvm::Value *>(P)
                    : llvm::PoisonValue::get(I.getType()));
    }
}

bool mergeInFunction(llvm::Function &F, llvm::DominatorTree &DT,
                     llvm::LoopInfo &LI) {
  bool Changed = false;
  llvm::SmallPtrSet<llvm::BasicBlock *, 32> Done;
  std::vector<llvm::BasicBlock *> Blocks;
  for (llvm::BasicBlock &BB : F)
    Blocks.push_back(&BB);
  for (llvm::BasicBlock *Start : Blocks) {
    // Only in loops: elsewhere the copy would cost more than it gives.
    if (Done.contains(Start) || !LI.getLoopFor(Start) ||
        !DT.isReachableFromEntry(Start))
      continue;
    // (a chain is looked at from its first check)
    if (auto *P = Start->getSinglePredecessor())
      if (!Done.contains(P) && LI.getLoopFor(P) == LI.getLoopFor(Start))
        if (auto C = checkAtEnd(P); C && C->Next == Start)
          continue;
    std::vector<Check> Chain;
    size_t Size = 0;
    for (llvm::BasicBlock *BB = Start; !Done.contains(BB);) {
      auto C = checkAtEnd(BB);
      if (!C || LI.getLoopFor(BB) != LI.getLoopFor(Start))
        break;
      if (!Chain.empty()) { // (the first block is not copied)
        if (BB->getSinglePredecessor() != Chain.back().BB || !canCopy(*BB) ||
            llvm::isa<llvm::PHINode>(BB->front()))
          break;
        Size += BB->size();
        if (Size > MaxCopied)
          break;
      }
      Chain.push_back(*C);
      BB = C->Next;
    }
    for (const Check &C : Chain)
      Done.insert(C.BB);
    // From the first check that starts a group, to the last one replaced.
    llvm::ArrayRef<Check> Rest = Chain;
    while (Rest.size() >= MinReplaced) {
      GroupMap Groups = findGroups(Rest, DT);
      size_t Lo = Rest.size(), Hi = 0;
      for (auto &[Key, G] : Groups)
        for (size_t I : G.Replaced) {
          Lo = std::min(Lo, I);
          Hi = std::max(Hi, I);
        }
      if (Groups.empty() || Lo != 0) {
        Rest = Rest.drop_front(Groups.empty() ? 1 : Lo);
        continue;
      }
      versionChain(Rest.take_front(Hi + 1), Groups, DT, LI);
      Changed = true;
      Rest = Rest.drop_front(Hi + 1);
    }
  }
  return Changed;
}

} // namespace

void p3::mergeIndexChecks(llvm::Module &M, llvm::TargetMachine &TM) {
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

  llvm::FunctionPassManager Cleanup;
  Cleanup.addPass(llvm::EarlyCSEPass(/*UseMemorySSA=*/true));
  Cleanup.addPass(llvm::InstCombinePass());
  Cleanup.addPass(llvm::SimplifyCFGPass());
  Cleanup.addPass(llvm::AggressiveInstCombinePass());
  Cleanup.addPass(llvm::InstCombinePass());

  for (llvm::Function &F : M) {
    if (F.isDeclaration() || F.hasOptSize() || F.hasOptNone())
      continue;
    if (!mergeInFunction(F, FAM.getResult<llvm::DominatorTreeAnalysis>(F),
                         FAM.getResult<llvm::LoopAnalysis>(F)))
      continue;
    FAM.invalidate(F, llvm::PreservedAnalyses::none());
    FAM.invalidate(F, Cleanup.run(F, FAM));
  }
}
