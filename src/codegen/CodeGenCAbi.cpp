// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- CodeGenCAbi.cpp - records passed to and from C routines --------------===//
//
// An external (C) routine may take and return records by value (a C struct):
// the C ABI of the target says in which registers, or in which memory, they
// go, and LLVM leaves that to the front end. The classification here is
// that of clang's x86-64 System V, Win64, 32-bit x86 and AArch64 (AAPCS64 and Apple)
// lowering, for the structs of C types a Pascal record can be (Sema's
// isCRecord): integers, reals, pointers, arrays and nested structs.
//
//   x86-64 System V  <= 16 bytes: each eightbyte is INTEGER (one iN or ptr)
//                    or SSE (float, <2 x float> or double), passed as one
//                    LLVM parameter each, in registers if enough are left;
//                    else, and returned, in memory: byval / sret.
//   Win64            1, 2, 4 or 8 bytes: an integer of that size; else a
//                    pointer to a copy the caller makes (sret to return).
//   32-bit x86       in memory, on the stack: byval; returned the same way
//                    (sret), but on Windows (MinGW-w64) one of 1, 2, 4 or 8
//                    bytes as an integer, or as the one real it has.
//   AArch64          1 to 4 floats or doubles: an array of them; <= 16 bytes
//                    otherwise: i64 or [2 x i64] (returned as iN or
//                    [2 x i64]); larger: a pointer to a copy (sret).
//
//===----------------------------------------------------------------------===//

#include "CodeGenInternal.h"
#include "llvm/IR/AttributeMask.h"

using namespace p3;
using namespace p3::detail;

namespace {

/// A scalar inside a record: where it is, and what it is.
struct Leaf {
  uint64_t Off, Size;
  enum Kind { Int, Ptr, F32, F64, Other } K;
};

/// The scalars of Ty from byte Off. Bad: more than a handful (a big array),
/// which only a record in memory has.
void collectLeaves(const llvm::DataLayout &DL, llvm::Type *Ty, uint64_t Off,
                   llvm::SmallVectorImpl<Leaf> &Out, bool &Bad) {
  if (Out.size() > 32) {
    Bad = true;
    return;
  }
  if (auto *S = llvm::dyn_cast<llvm::StructType>(Ty)) {
    const llvm::StructLayout *SL = DL.getStructLayout(S);
    for (unsigned I = 0; I < S->getNumElements(); ++I)
      collectLeaves(DL, S->getElementType(I), Off + SL->getElementOffset(I), Out,
                    Bad);
  } else if (auto *A = llvm::dyn_cast<llvm::ArrayType>(Ty)) {
    uint64_t ES = DL.getTypeAllocSize(A->getElementType());
    for (uint64_t I = 0; I < A->getNumElements() && !Bad; ++I)
      collectLeaves(DL, A->getElementType(), Off + I * ES, Out, Bad);
  } else if (Ty->isIntegerTy()) {
    Out.push_back({Off, DL.getTypeAllocSize(Ty), Leaf::Int});
  } else if (Ty->isPointerTy()) {
    Out.push_back({Off, DL.getTypeAllocSize(Ty), Leaf::Ptr});
  } else if (Ty->isFloatTy()) {
    Out.push_back({Off, 4, Leaf::F32});
  } else if (Ty->isDoubleTy()) {
    Out.push_back({Off, 8, Leaf::F64});
  } else {
    Out.push_back({Off, DL.getTypeAllocSize(Ty), Leaf::Other});
  }
}

enum class CAbi { SysV, Win64, X86, X86Windows, AArch64, AArch64Apple, Unsupported };

CAbi abiOf(const llvm::Triple &T) {
  if (T.getArch() == llvm::Triple::x86_64)
    return T.isOSWindows() ? CAbi::Win64 : CAbi::SysV;
  if (T.getArch() == llvm::Triple::x86)
    return T.isOSWindows() ? CAbi::X86Windows : CAbi::X86;
  if (T.getArch() == llvm::Triple::aarch64 && !T.isOSWindows())
    return T.isOSDarwin() ? CAbi::AArch64Apple : CAbi::AArch64;
  return CAbi::Unsupported;
}

} // namespace


bool CodeGenModule::isCRecordByValue(VarDecl *P){
  return P->getType()->isRecord() && !P->isVarParam() && !P->isConstParam();
}


/// The plan for a record of type Rec: IsRet for a result. FreeInt and
/// FreeSSE: the registers System V has left for the parameters.
static CArgPlan classifyRecord(CodeGenModule &CG, const llvm::DataLayout &DL,
                               llvm::Type *Mem, bool IsRet, CAbi Abi,
                               unsigned &FreeInt, unsigned &FreeSSE) {
  llvm::LLVMContext &Ctx = Mem->getContext();
  CArgPlan P;
  P.Mem = Mem;
  uint64_t Size = DL.getTypeAllocSize(Mem);
  P.Align = static_cast<unsigned>(DL.getABITypeAlign(Mem).value());
  llvm::SmallVector<Leaf, 8> Leaves;
  bool Bad = false;
  collectLeaves(DL, Mem, 0, Leaves, Bad);
  auto *I64 = llvm::Type::getInt64Ty(Ctx);

  switch (Abi) {
  case CAbi::SysV: {
    P.K = CArgPlan::ByVal;
    bool Mixed = Bad || Size > 16;
    for (const Leaf &L : Leaves)
      Mixed |= L.K == Leaf::Other;
    if (Mixed)
      return P;
    unsigned NEb = static_cast<unsigned>((Size + 7) / 8);
    enum { None, Int, SSE } Cls[2] = {None, None};
    unsigned Count[2] = {0, 0};
    bool HasDouble[2] = {false, false}, OnlyPtr[2] = {false, false};
    for (const Leaf &L : Leaves) {
      unsigned E = static_cast<unsigned>(L.Off / 8);
      ++Count[E];
      if (L.K == Leaf::F32 || L.K == Leaf::F64) {
        if (Cls[E] == None)
          Cls[E] = SSE;
        HasDouble[E] |= L.K == Leaf::F64;
      } else {
        Cls[E] = Int;
        OnlyPtr[E] = L.K == Leaf::Ptr && Count[E] == 1;
      }
    }
    unsigned NInt = 0, NSSE = 0;
    for (unsigned E = 0; E < NEb; ++E)
      (Cls[E] == SSE ? NSSE : NInt)++;
    if (!IsRet && (NInt > FreeInt || NSSE > FreeSSE))
      return P; // not enough registers: all of it in memory
    if (!IsRet) {
      FreeInt -= NInt;
      FreeSSE -= NSSE;
    }
    P.K = CArgPlan::Coerce;
    for (unsigned E = 0; E < NEb; ++E) {
      uint64_t Bytes = std::min<uint64_t>(8, Size - 8 * E);
      if (Cls[E] == SSE) {
        if (HasDouble[E])
          P.Parts.push_back(llvm::Type::getDoubleTy(Ctx));
        else if (Count[E] == 1)
          P.Parts.push_back(llvm::Type::getFloatTy(Ctx));
        else
          P.Parts.push_back(llvm::FixedVectorType::get(
              llvm::Type::getFloatTy(Ctx), 2));
      } else if (OnlyPtr[E] && Count[E] == 1) {
        P.Parts.push_back(llvm::PointerType::getUnqual(Ctx));
      } else {
        P.Parts.push_back(llvm::Type::getIntNTy(Ctx, static_cast<unsigned>(Bytes * 8)));
      }
    }
    return P;
  }
  case CAbi::Win64:
    if (Size == 1 || Size == 2 || Size == 4 || Size == 8) {
      P.K = CArgPlan::Coerce;
      P.Parts.push_back(llvm::Type::getIntNTy(Ctx, static_cast<unsigned>(Size * 8)));
    } else {
      P.K = CArgPlan::Indirect;
    }
    return P;
  case CAbi::X86:
  case CAbi::X86Windows:
    P.K = CArgPlan::ByVal;
    if (Abi == CAbi::X86Windows && IsRet &&
        (Size == 1 || Size == 2 || Size == 4 || Size == 8)) {
      P.K = CArgPlan::Coerce;
      bool Real = Leaves.size() == 1 && Leaves[0].Size == Size;
      if (Real && Leaves[0].K == Leaf::F32)
        P.Parts.push_back(llvm::Type::getFloatTy(Ctx));
      else if (Real && Leaves[0].K == Leaf::F64)
        P.Parts.push_back(llvm::Type::getDoubleTy(Ctx));
      else
        P.Parts.push_back(llvm::Type::getIntNTy(Ctx, static_cast<unsigned>(Size * 8)));
    }
    return P;
  case CAbi::AArch64:
  case CAbi::AArch64Apple: {
    // A homogeneous floating-point aggregate: 1 to 4 floats, or doubles
    bool HFA = !Bad && !Leaves.empty() && Leaves.size() <= 4;
    for (const Leaf &L : Leaves)
      HFA &= L.K == Leaves[0].K && (L.K == Leaf::F32 || L.K == Leaf::F64);
    if (HFA && Leaves.size() * Leaves[0].Size == Size) {
      P.K = CArgPlan::Coerce;
      llvm::Type *Base = Leaves[0].K == Leaf::F32 ? llvm::Type::getFloatTy(Ctx)
                                                  : llvm::Type::getDoubleTy(Ctx);
      P.Parts.push_back(llvm::ArrayType::get(Base, Leaves.size()));
      P.AlignStack = Abi == CAbi::AArch64;
    } else if (Size <= 16) {
      P.K = CArgPlan::Coerce;
      if (IsRet && Size <= 8)
        P.Parts.push_back(llvm::Type::getIntNTy(Ctx, static_cast<unsigned>(Size * 8)));
      else
        P.Parts.push_back(Size <= 8 ? static_cast<llvm::Type *>(I64)
                                    : llvm::ArrayType::get(I64, 2));
    } else {
      P.K = CArgPlan::Indirect;
    }
    return P;
  }
  case CAbi::Unsupported:
    break;
  }
  llvm::report_fatal_error(
      "passing a record to a C routine is not supported on this target");
}


CRoutinePlan CodeGenModule::planExternal(RoutineDecl *R){
  CRoutinePlan Plan;
  Plan.Routine = R;
  llvm::Triple T(M.getTargetTriple());
  CAbi Abi = abiOf(T);
  unsigned FreeInt = 6, FreeSSE = 8;
  llvm::SmallVector<llvm::Type *, 8> Tys;

  if (R->isFunction()) {
    Type *RT = R->getResultType();
    if (RT->isRecord()) {
      CArgPlan A = classifyRecord(*this, DL, memType(RT), true, Abi, FreeInt,
                                  FreeSSE);
      Plan.RetMem = A.Mem;
      Plan.RetAlign = A.Align;
      if (A.K == CArgPlan::Coerce) {
        Plan.RK = CRoutinePlan::RCoerce;
        Plan.RetTy = A.Parts.size() == 1
                         ? A.Parts[0]
                         : llvm::StructType::get(M.getContext(), A.Parts);
      } else {
        Plan.RK = CRoutinePlan::RSret;
        Plan.RetTy = B.getVoidTy();
        Tys.push_back(B.getPtrTy());
        FreeInt = FreeInt ? FreeInt - 1 : 0;
      }
    } else {
      Plan.RK = CRoutinePlan::RScalar;
      Plan.RetTy = regType(RT);
    }
  } else {
    Plan.RetTy = B.getVoidTy();
  }

  for (VarDecl *P : R->getParams()) {
    CArgPlan A;
    A.First = Tys.size();
    Type *PT = P->getType();
    if (isCRecordByValue(P)) {
      A = classifyRecord(*this, DL, memType(PT), false, Abi, FreeInt, FreeSSE);
      A.First = Tys.size();
      switch (A.K) {
      case CArgPlan::Coerce:
        Tys.append(A.Parts.begin(), A.Parts.end());
        break;
      default: // ByVal, Indirect: a pointer
        Tys.push_back(B.getPtrTy());
        break;
      }
    } else {
      bool Ptr = P->isVarParam() || PT->isUntyped() || isConstRefPtr(P) ||
                 llvm::isa<RoutineType>(PT) || PT->isRecord();
      Tys.push_back(Ptr ? static_cast<llvm::Type *>(B.getPtrTy()) : regType(PT));
      unsigned &Free = !Ptr && PT->isReal() ? FreeSSE : FreeInt;
      Free = Free ? Free - 1 : 0;
    }
    Plan.Args.push_back(A);
  }
  Plan.FnTy = llvm::FunctionType::get(Plan.RetTy, Tys, R->isVarArgs());
  return Plan;
}


/// The attribute of a value of type T, LT in LLVM, that C passes or returns
/// (None: not one narrower than int). Who receives it may rely on it having
/// been extended to 32 bits (Apple's arm64 ABI does, and clang-built code on
/// x86-64): sign- or zero-extended by its Pascal type (smallint -3 is
/// 0xFFFFFFFD, not 0x0000FFFD).
llvm::Attribute::AttrKind CodeGenModule::narrowAttr(Type *T, llvm::Type *LT){
  if (!LT->isIntegerTy() || LT->getIntegerBitWidth() >= 32)
    return llvm::Attribute::None;
  return isSignedOrdinal(T) ? llvm::Attribute::SExt : llvm::Attribute::ZExt;
}


/// The attributes C's ABI puts on the declaration, and on each call.
template <class Fn>
void CodeGenModule::addCPlanAttrs(Fn *F, const CRoutinePlan &Plan, RoutineDecl *R,
                                  bool Decl){
  llvm::LLVMContext &Ctx = M.getContext();
  if (Plan.RK == CRoutinePlan::RSret) {
    F->addParamAttr(0, llvm::Attribute::NoAlias);
    F->addParamAttr(0, llvm::Attribute::getWithStructRetType(Ctx, Plan.RetMem));
    F->addParamAttr(0, llvm::Attribute::getWithAlignment(
                           Ctx, llvm::Align(Plan.RetAlign)));
  }
  // (a C bool is returned zero-extended; other narrow results are left as
  // they always were)
  if (Decl && Plan.RK == CRoutinePlan::RScalar && Plan.RetTy->isIntegerTy(1))
    F->addRetAttr(llvm::Attribute::ZExt);
  unsigned I = 0;
  for (VarDecl *P : R->getParams()) {
    const CArgPlan &A = Plan.Args[I++];
    switch (A.K) {
    case CArgPlan::Scalar:
      if (auto K = narrowAttr(P->getType(), Plan.FnTy->getParamType(A.First));
          !P->isVarParam() && K != llvm::Attribute::None)
        F->addParamAttr(A.First, K);
      break;
    case CArgPlan::Coerce:
      if (A.AlignStack)
        F->addParamAttr(A.First, llvm::Attribute::getWithStackAlignment(
                                     Ctx, llvm::Align(8)));
      break;
    case CArgPlan::ByVal:
      F->addParamAttr(A.First, llvm::Attribute::getWithByValType(Ctx, A.Mem));
      // (System V: at least 8, the stack slot's; 32-bit x86: always 4)
      F->addParamAttr(
          A.First,
          llvm::Attribute::getWithAlignment(
              Ctx, llvm::Align(abiOf(llvm::Triple(M.getTargetTriple())) == CAbi::SysV
                                   ? std::max(A.Align, 8u)
                                   : 4)));
      break;
    case CArgPlan::Indirect:
      F->addParamAttr(A.First,
                      llvm::Attribute::getWithAlignment(Ctx, llvm::Align(A.Align)));
      break;
    }
  }
}

/// F, declared for another routine of the same C name and type, loses the
/// attributes that R's declaration does not have: smallint and word are both
/// i16, and a record returned in memory is a pointer like any other.
void CodeGenModule::keepCommonCAttrs(llvm::Function *F, const CRoutinePlan &Plan,
                                     RoutineDecl *R){
  std::unique_ptr<llvm::Function> Own(
      llvm::Function::Create(Plan.FnTy, llvm::Function::ExternalLinkage));
  addCPlanAttrs(Own.get(), Plan, R, /*Decl=*/true);
  for (unsigned I = 0; I < F->arg_size(); ++I)
    if (F->getAttributes().getParamAttrs(I) != Own->getAttributes().getParamAttrs(I))
      F->removeParamAttrs(I, llvm::AttributeMask(F->getAttributes().getParamAttrs(I)));
}


template void CodeGenModule::addCPlanAttrs<llvm::Function>(
    llvm::Function *, const CRoutinePlan &, RoutineDecl *, bool);
template void CodeGenModule::addCPlanAttrs<llvm::CallInst>(
    llvm::CallInst *, const CRoutinePlan &, RoutineDecl *, bool);


void CodeGenModule::emitCRecordArg(llvm::Value *Addr, const CArgPlan &Plan,
                                   llvm::SmallVectorImpl<llvm::Value *> &Values){
  uint64_t Size = DL.getTypeAllocSize(Plan.Mem);
  llvm::Align RecAlign(Plan.Align);
  switch (Plan.K) {
  case CArgPlan::Scalar:
    llvm_unreachable("a scalar is not a record argument");
  case CArgPlan::ByVal:
    Values.push_back(Addr); // (the call copies it)
    return;
  case CArgPlan::Indirect: {
    llvm::Value *Tmp = createTemp(Plan.Mem, "cbyval");
    B.CreateMemCpy(Tmp, RecAlign, Addr, RecAlign, Size);
    Values.push_back(Tmp);
    return;
  }
  case CArgPlan::Coerce: {
    llvm::Type *TmpTy = Plan.Parts.size() == 1
                            ? Plan.Parts[0]
                            : llvm::StructType::get(M.getContext(), Plan.Parts);
    llvm::Value *Tmp = createTemp(TmpTy, "ccoerce");
    auto *Alloca = llvm::cast<llvm::AllocaInst>(Tmp);
    uint64_t TmpSize = DL.getTypeAllocSize(TmpTy);
    if (TmpSize > Size) // (bytes the record does not have: zero)
      B.CreateMemSet(Tmp, B.getInt8(0), TmpSize, Alloca->getAlign());
    B.CreateMemCpy(Tmp, Alloca->getAlign(), Addr, RecAlign, Size);
    for (size_t I = 0; I < Plan.Parts.size(); ++I)
      Values.push_back(B.CreateLoad(
          Plan.Parts[I],
          Plan.Parts.size() == 1 ? Tmp : B.CreateStructGEP(TmpTy, Tmp, I)));
    return;
  }
  }
}
