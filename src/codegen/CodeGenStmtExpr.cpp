// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- CodeGenStmtExpr.cpp - AST -> LLVM IR ---------------------------------------===//

#include "CodeGenInternal.h"
#include "llvm/IR/IntrinsicsAArch64.h"

using namespace p3;
using namespace p3::detail;


//===--------------------------------------------------------------------===//
// Calls
//===--------------------------------------------------------------------===//

llvm::Value *CodeGenModule::staticLinkFor(RoutineDecl *R){
  if (R->isClosure() && !R->getCapture().isValid()) // uses no frame
    return llvm::ConstantPointerNull::get(B.getPtrTy());
  return R->hasStaticLink() ? framePtrFor(R->getParent())
                            : llvm::ConstantPointerNull::get(B.getPtrTy());
}


/// The link argument of a direct call: null when the routine has no link
/// parameter (emitCallTo must not pass an extra null).
llvm::Value *CodeGenModule::callLink(RoutineDecl *R){
  return needsLink(R) ? staticLinkFor(R) : nullptr;
}


/// {function, static link} for a routine passed as a procedural argument.
llvm::Value *CodeGenModule::emitRoutineValue(Expr *Arg){
  Arg = skipParens(Arg); // (@f): the routine, not a value with an address
  if (auto *A = llvm::dyn_cast<AddrOfExpr>(Arg); A && A->getCode()) {
    // @TFoo.M of a static method
    llvm::Value *Pair = llvm::UndefValue::get(memType(A->getType()));
    Pair = B.CreateInsertValue(Pair, routineFunction(A->getCode()), 0);
    return B.CreateInsertValue(Pair, staticLinkFor(A->getCode()), 1);
  }
  if (auto *A = llvm::dyn_cast<AddrOfExpr>(Arg)) // @f (Turbo/FPC)
    Arg = A->getOperand();
  Decl *D = llvm::cast<NameRefExpr>(Arg)->getDecl();
  if (auto *V = llvm::dyn_cast<VarDecl>(D)) // forwarding a parameter
    return B.CreateLoad(memType(V->getType()), varAddress(V));
  auto *R = llvm::cast<RoutineDecl>(D);
  llvm::Value *Pair = llvm::UndefValue::get(memType(Arg->getType()));
  Pair = B.CreateInsertValue(Pair, routineFunction(R), 0);
  return B.CreateInsertValue(Pair, staticLinkFor(R), 1);
}


llvm::Value *CodeGenModule::emitCallTo(llvm::FunctionCallee Callee, llvm::Value *Link,
                        llvm::ArrayRef<VarDecl *> Params,
                        llvm::ArrayRef<Expr *> Args,
                        llvm::Value *Self,
                        Type *ResultTy, bool ToC,
                        llvm::Value *ResultDst,
                        uint32_t SliceMask, const CRoutinePlan *CPlan,
                        bool ThroughCDecl){
  llvm::SmallVector<llvm::Value *, 8> Values;
  if (Link) // external (C) routines have none
    Values.push_back(Link);
  llvm::Value *ResultTmp = nullptr;
  unsigned ResultArgNo = Values.size();
  bool ByPointer = returnsByPointer(ResultTy) && !ToC;
  if (ByPointer) {
    // (ResultDst: the destination of the assignment, see emitResultInPlace)
    ResultTmp = ResultDst ? ResultDst : createTemp(memType(ResultTy), "result");
    Values.push_back(ResultTmp);
  }
  if (CPlan && CPlan->RK == CRoutinePlan::RSret) {
    // a record C returns in memory: into a temporary, first
    ResultTmp = createTemp(memType(ResultTy), "cresult");
    Values.push_back(ResultTmp);
  }
  if (Self) // methods: after the result pointer
    Values.push_back(Self);
  // The arguments' results are held as usual; only a direct call's own
  // ansistring / dynarray result may move into its assignment target.
  bool NoHold = NoHoldAnsiResult;
  NoHoldAnsiResult = false;
  bool NoHoldDyn = NoHoldDynResult;
  NoHoldDynResult = false;
  unsigned FirstArg = Values.size();
  emitArgValues(Params, Args, Values, ToC, SliceMask, CPlan);
  NoHoldAnsiResult = NoHold;
  NoHoldDynResult = NoHoldDyn;
  auto *Call = B.CreateCall(Callee, Values);
  if (ByPointer)
    addResultCallAttrs(Call, ResultArgNo, ResultTy);
  if (ThroughCDecl) // the routine may be C's
    for (size_t I = 0; I < Params.size(); ++I)
      if (auto K = narrowAttr(Params[I]->getType(), Values[FirstArg + I]->getType());
          !Params[I]->isVarParam() && K != llvm::Attribute::None)
        Call->addParamAttr(FirstArg + I, K);
  if (CPlan) {
    addCPlanAttrs(Call, *CPlan, CPlan->Routine, /*Decl=*/false);
    if (auto *F = llvm::dyn_cast<llvm::Function>(Callee.getCallee()))
      Call->setCallingConv(F->getCallingConv()); // (stdcall, 32-bit x86)
  }
  llvm::Value *Result = Call;
  if (CPlan && CPlan->RK == CRoutinePlan::RCoerce) {
    // a record in registers: stored to a temporary, which holds its bytes
    llvm::Value *Tmp = createTemp(CPlan->RetTy, "cresult");
    B.CreateStore(Result, Tmp);
    return Tmp;
  }
  if (ResultTmp) // expressions use a string's address
    return ResultTmp;
  // A string or record result comes back by value; expressions use its
  // address. (An interface, {ptr, ptr}, is a value.)
  if (ResultTy && ResultTy->isSpan()) // {data, count}: a value
    return Result;
  if (Result->getType()->isArrayTy() ||
      (Result->getType()->isStructTy() &&
       Result->getType() != llvm::StructType::get(B.getPtrTy(), B.getPtrTy()))) {
    if (ResultTy && isManaged(ResultTy) &&
        (ResultTy->isRecord() || containsManagementOp(ResultTy)))
      return holdRecordResult(Result, ResultTy);
    llvm::Value *Tmp = createTemp(Result->getType(), "result");
    B.CreateStore(Result, Tmp);
    return Tmp;
  }
  if (ResultTy && isManaged(ResultTy)) {
    if (ResultTy->isAnsiString())
      return takeOrHoldAnsi(Result, NoHold);
    if (ResultTy->isDynArray())
      return takeOrHoldDyn(Result, ResultTy, NoHoldDyn);
    return holdResult(Result, ResultTy);
  }
  return Result;
}


Type *CodeGenModule::resultOf(RoutineDecl *R){
  return R->isFunction() ? R->getResultType() : nullptr;
}


/// Appends the values passed for Args (parameters Params) to Values.
/// ToC: to an external (C) routine, which takes callbacks as function
/// pointers, and maybe variadic arguments after Params.
void CodeGenModule::emitArgValues(llvm::ArrayRef<VarDecl *> Params,
                   llvm::ArrayRef<Expr *> Args,
                   llvm::SmallVectorImpl<llvm::Value *> &Values,
                   bool ToC, uint32_t SliceMask, const CRoutinePlan *CPlan){
  // `out` arguments holding managed values are released first, before
  // any other argument is evaluated (another may be the same variable).
  llvm::SmallDenseMap<size_t, llvm::Value *, 2> Released;
  for (size_t I = 0; I < std::min(Args.size(), Params.size()); ++I) {
    VarDecl *P = Params[I];
    if (!P->isOutParam() || !isManaged(P->getType()))
      continue;
    if (auto *OA = llvm::dyn_cast<OpenArrayType>(P->getType())) {
      llvm::Value *Desc = emitOpenArrayArg(Args[I], OA);
      llvm::Value *Slot = createTemp(B.getPtrTy(), "open.slot");
      B.CreateStore(Desc, Slot); // what finalizeValue takes
      finalizeValue(Slot, OA);
      if (containsManagementOp(OA))
        forEachOpenElement(
            Slot, OA,
            [&](llvm::Value *Elem) {
              emitZeroInit(Elem, OA->getElementType());
            },
            "out.zero");
      Released[I] = Desc;
      continue;
    }
    llvm::Value *Addr = emitAddress(Args[I]);
    finalizeValue(Addr, P->getType());
    // (zeroed: what Finalize released is not finalized again)
    if (containsManagementOp(P->getType()))
      emitZeroInit(Addr, P->getType());
    Released[I] = Addr;
  }
  // G1b: a dynamic array or string passed as var may be resized by the
  // callee: a const parameter or an element passed in the same call views
  // what it changes.
  bool VarContainerArg = false;
  for (VarDecl *P : Params)
    if ((P->isVarParam() || P->isOutParam()) &&
        (P->getType()->isDynArray() || P->getType()->isAnsiString()))
      VarContainerArg = true;
  struct RestoreFlag {
    bool &Ref;
    bool Saved;
    ~RestoreFlag() { Ref = Saved; }
  } Restore{CallVarContainerArg, CallVarContainerArg};
  struct RestoreEff {
    int &Ref;
    int Saved;
    ~RestoreEff() { Ref = Saved; }
  } RestoreE{CurCallEffects, CurCallEffects};
  CallVarContainerArg = VarContainerArg;
  CurCallEffects = PendingCalleeEffects;
  PendingCalleeEffects = -1;
  for (size_t I = 0; I < std::max(Args.size(), Params.size()); ++I) {
    // Arguments left out: the parameters' default values.
    Expr *Arg = I < Args.size() ? Args[I] : Params[I]->getDefault();
    if (!Arg)
      break;
    if (I >= Params.size()) {
      Values.push_back(emitVarArg(Arg));
      continue;
    }
    if (auto It = Released.find(I); It != Released.end()) {
      Values.push_back(It->second);
      continue;
    }
    VarDecl *P = Params[I];
    if (!ToC && P->isVarParam() && I < Args.size())
      holdVarArgOwners(Arg, VarContainerArg);
    if (CPlan && ToC && isCRecordByValue(P)) { // a C struct by value
      emitCRecordArg(emitAddress(Arg), CPlan->Args[I], Values);
      continue;
    }
    if (I < 32 && (SliceMask & (1u << I))) {
      AnsiSliceVal Sl = emitSliceExpr(Arg);
      Values.push_back(Sl.Ptr);
      Values.push_back(Sl.Len);
      continue;
    }
    if (isConstRefPtr(P) && Arg->isConstRefAddress()) { // the variable
      Values.push_back(emitAddress(Arg));
      continue;
    }
    if (P->getType()->isUntyped()) // Turbo/FPC: a variable, by reference
      Values.push_back(emitAddress(Arg));
    else if (auto *OA = llvm::dyn_cast<OpenArrayType>(P->getType()))
      Values.push_back(emitOpenArrayArg(Arg, OA));
    else if (P->getType()->isArrayOfConst())
      Values.push_back(emitConstArray(Arg));
    else if (llvm::Constant *CStr = cStringFor(P->getType(), Arg))
      Values.push_back(CStr);
    else if (llvm::isa<RoutineType>(P->getType()) && llvm::isa<NilExpr>(Arg))
      Values.push_back(ToC ? llvm::ConstantPointerNull::get(B.getPtrTy()) // a default
                           : emitRoutinePair(Arg, P->getType()));
    else if (llvm::isa<RoutineType>(P->getType()) && ToC) {
      llvm::Value *Pair = emitRoutineValue(Arg);
      Values.push_back(B.CreateExtractValue(Pair, 0));
    } else if (auto *RT = llvm::dyn_cast<RoutineType>(P->getType());
               RT && (RT->isOfObject() || RT->isReference()))
      Values.push_back(P->isVarParam() ? emitAddress(Arg) : emitRoutinePair(Arg, RT));
    else if (llvm::isa<RoutineType>(P->getType()))
      Values.push_back(emitRoutineValue(Arg));
    else if (P->getType()->isShortString() && !P->isVarParam())
      // Any string: a const parameter reads it there, a value parameter
      // copies what fits into its own variable.
      Values.push_back(emitPStr(Arg));
    else if (P->isVarParam() || P->getType()->isStructured()) {
      llvm::Value *Addr = emitAddress(Arg);
      // a moveonly value passed by value: the callee takes it over, so the
      // temporary holding it (from `move` or a call) is not finalized here
      if (!P->isVarParam() && !P->isConstParam() && !P->isConstRefParam() &&
          containsMoveOnly(P->getType()))
        if (llvm::Value *Live = TempLive.lookup(Addr))
          B.CreateStore(B.getFalse(), Live);
      Values.push_back(Addr);
    } else if (P->getType()->isSpan())
      Values.push_back(emitSpanValue(Arg, P->getType()));
    else if (P->getType()->isAnsiString()) {
      Values.push_back(emitAnsi(Arg));
      if (!ToC && P->isConstParam() && !P->isConstRefParam() &&
          I < Args.size() && ownerMayMove(Arg, VarContainerArg))
        holdOwner(Values.back(), P->getType());
    } else {
      Values.push_back(convertForAssign(visitExpr(Arg), Arg->getType(),
                                        P->getType(), Arg->getBeginLoc()));
      if (!ToC && P->isConstParam() && !P->isConstRefParam() &&
          P->getType()->isDynArray() && I < Args.size() &&
          ownerMayMove(Arg, VarContainerArg))
        holdOwner(Values.back(), P->getType());
    }
    if (isConstRefPtr(P)) { // a value: passed in a temporary
      llvm::Value *V = Values.pop_back_val();
      llvm::Value *Tmp = createTemp(memType(P->getType()));
      storeScalar(Tmp, V, P->getType());
      Values.push_back(Tmp);
    }
  }
}


/// A variadic argument of an external routine, with C's promotions:
/// ordinals to at least int, reals to double, string constants as C
/// strings.
llvm::Value *CodeGenModule::emitVarArg(Expr *Arg){
  Type *T = Arg->getType();
  if (T->isStringLiteral()) {
    if (auto *SL = llvm::dyn_cast<StringLiteralExpr>(Arg))
      return B.CreateGlobalString(SL->getValue(), ".cstr");
    auto *C = llvm::cast<ConstDecl>(
        llvm::cast<NameRefExpr>(unwrapConst(Arg))->getDecl());
    return B.CreateGlobalString(C->getValue().Str, ".cstr");
  }
  llvm::Value *V = visitExpr(Arg);
  if (T->isOrdinal() && V->getType()->getIntegerBitWidth() < 32)
    return isSignedOrdinal(T) ? B.CreateSExt(V, B.getInt32Ty())
                              : B.CreateZExt(V, B.getInt32Ty());
  return V; // (reals are doubles)
}


/// A string constant passed for a pchar parameter: a NUL-terminated copy.
llvm::Constant *CodeGenModule::cStringFor(Type *ParamTy, Expr *Arg){
  auto *P = llvm::dyn_cast<PointerType>(ParamTy);
  if (!P || P->isUntyped() || !P->getPointee() || !P->getPointee()->isChar())
    return nullptr;
  if (auto *SL = llvm::dyn_cast<StringLiteralExpr>(Arg))
    return B.CreateGlobalString(SL->getValue(), ".cstr");
  auto *N = llvm::dyn_cast<NameRefExpr>(unwrapConst(Arg));
  auto *C = N ? llvm::dyn_cast_or_null<ConstDecl>(N->getDecl()) : nullptr;
  if (!C)
    return nullptr;
  if (C->getValue().K == ConstValue::String)
    return B.CreateGlobalString(C->getValue().Str, ".cstr");
  if (C->getValue().K == ConstValue::Ordinal && C->getType()->getBase()->isChar())
    return B.CreateGlobalString(
        std::string(1, static_cast<char>(C->getValue().Int)), ".cstr");
  return nullptr;
}


llvm::Value *CodeGenModule::emitCall(RoutineDecl *R, llvm::ArrayRef<Expr *> Args,
                      llvm::Value *ResultDst){
  if (R->isAsync())
    return emitAsyncCall(R, staticLinkFor(R), nullptr, Args);
  if (R->isIterator())
    return emitIteratorCall(R, staticLinkFor(R), nullptr, Args);
  if (R->isExternal()) {
    CRoutinePlan Plan = ExternalPlans[R]; // (a copy: the map may grow)
    return emitCallTo(ExternalFns[R], nullptr, R->getParams(), Args, nullptr,
                      resultOf(R), /*ToC=*/true, nullptr, 0, &Plan);
  }
  if (CGOpts.OptLevel > 0 && !ResultDst && !R->isMethod() &&
      !R->hasStaticLink() && !R->hasHeapFrame() &&
      Args.size() <= R->getParams().size() && Args.size() <= 32) {
    uint32_t Mask = 0;
    for (size_t I = 0; I < Args.size(); ++I)
      if (isSliceExpr(Args[I]) && isSliceSafeParam(R, R->getParams()[I]))
        Mask |= (1u << I);
    if (Mask != 0 && routineWritesOnlyLocals(R))
      return emitCallTo(getOrCreateSliceSpec(R, Mask), callLink(R),
                        R->getParams(), Args, nullptr, resultOf(R),
                        /*ToC=*/false, nullptr, Mask);
  }
  PendingCalleeEffects = static_cast<int>(ownerEffects(R));
  // (proved code meets what the proof of R takes for granted)
  llvm::Function *Proved = Eliding ? ProvedFns.lookup(R) : nullptr;
  llvm::Value *Res =
      emitCallTo(Proved ? Proved : Functions[R], callLink(R), R->getParams(),
                 Args, nullptr, resultOf(R), /*ToC=*/false, ResultDst);
  PendingCalleeEffects = -1;
  return Res;
}


/// Call through a procedural / functional parameter or variable.
llvm::Value *CodeGenModule::emitIndirectCall(VarDecl *V, llvm::ArrayRef<Expr *> Args){
  auto *RT = llvm::cast<RoutineType>(V->getType());
  llvm::Value *Pair = B.CreateLoad(memType(RT), varAddress(V));
  // Parameters always hold a routine; variables may be nil.
  return emitCallThrough(Pair, RT, Args, V->isParam() ? SourceLocation()
                                                        : V->getLocation());
}


/// Calls the {function, static link} pair Pair of type RT. NilCheckLoc:
/// where to report a nil procedural value (invalid: no check).
llvm::Value *CodeGenModule::emitCallThrough(llvm::Value *Pair, RoutineType *RT,
                             llvm::ArrayRef<Expr *> Args,
                             SourceLocation NilCheckLoc){
  llvm::Value *Fn = B.CreateExtractValue(Pair, 0);
  if (NilCheckLoc.isValid() && rangeChecks(NilCheckLoc))
    emitRuntimeCheck(B.CreateIsNull(Fn), "call through a nil procedural value",
                     NilCheckLoc);
  if (RT->isOfObject()) { // {code, data}: Self comes from the pair
    llvm::Value *Self = B.CreateExtractValue(Pair, 1);
    return emitCallTo({routineFnType(RT->getParams(), RT->getResult(), true), Fn},
                      llvm::ConstantPointerNull::get(B.getPtrTy()), RT->getParams(),
                      Args, Self, RT->getResult());
  }
  if (RT->isCDecl()) { // a C entry (cthunk, external): no static link
    llvm::FunctionType *FTy =
        routineFnType(RT->getParams(), RT->getResult(), false, false);
    return emitCallTo({FTy, Fn}, nullptr, RT->getParams(), Args, nullptr,
                      RT->getResult(), /*ToC=*/false, nullptr, 0, nullptr,
                      /*ThroughCDecl=*/true);
  }
  llvm::FunctionType *FTy = routineFnType(RT->getParams(), RT->getResult());
  return emitCallTo({FTy, Fn}, B.CreateExtractValue(Pair, 1), RT->getParams(),
                    Args, nullptr, RT->getResult());
}


/// @obj.M, @TFoo.M, @M: {method's code, object or class}.
llvm::Value *CodeGenModule::emitMethodPointer(AddrOfExpr *A){
  RoutineDecl *R = A->getMethod();
  SourceLocation L = A->getBeginLoc();
  llvm::Value *Obj;
  bool SelfIsClass = false;
  if (auto *F = llvm::dyn_cast<FieldExpr>(A->getOperand())) {
    Expr *Base = F->getBase();
    if (Base->getType()->isRecord()) {
      Obj = emitAddress(Base);
    } else if (namesType(Base)) {
      Obj = vmtOf(llvm::cast<ClassType>(Base->getType()));
      SelfIsClass = true;
    } else {
      Obj = visitExpr(Base);
      SelfIsClass = Base->getType()->isClassRef();
    }
  } else {
    auto *N = llvm::cast<NameRefExpr>(A->getOperand());
    Obj = withBase(N->getWith());
    SelfIsClass = withIsClass(N->getWith());
  }
  llvm::Value *Code = Functions[R];
  if (R->isClassMethod()) {
    Obj = receiverClass(Obj, SelfIsClass, L);
    if (R->isDispatched())
      Code = loadVMTSlot(Obj, 6 + R->getVMTIndex(), "method");
  } else if (R->isDispatched()) {
    emitNilObjectCheck(Obj, L);
    Code = loadVirtual(Obj, static_cast<unsigned>(R->getVMTIndex()));
  }
  llvm::Value *Pair =
      llvm::UndefValue::get(llvm::StructType::get(B.getPtrTy(), B.getPtrTy()));
  Pair = B.CreateInsertValue(Pair, Code, 0);
  return B.CreateInsertValue(Pair, Obj, 1);
}


/// A procedural value of type T (Turbo/FPC): @routine, nil, or a
/// procedural variable / field / element.
llvm::Value *CodeGenModule::emitRoutinePair(Expr *E, Type *T){
  E = skipParens(E); // (@f): the routine, not a value with an address
  if (llvm::isa<NilExpr>(E))
    return llvm::Constant::getNullValue(memType(T));
  if (llvm::cast<RoutineType>(T)->isOfObject())
    return visitExpr(E);
  if (auto *A = llvm::dyn_cast<AddrOfExpr>(E)) {
    RoutineDecl *R = A->getCode(); // @TFoo.M of a static method
    if (!R)
      R = llvm::cast<RoutineDecl>(
          llvm::cast<NameRefExpr>(A->getOperand())->getDecl());
    llvm::Value *Pair = llvm::UndefValue::get(memType(T));
    Pair = B.CreateInsertValue(Pair, routineFunction(R), 0);
    return B.CreateInsertValue(Pair, staticLinkFor(R), 1);
  }
  if (llvm::cast<RoutineType>(T)->isReference()) // (also a call's result)
    return visitExpr(E);
  return B.CreateLoad(memType(T), emitAddress(E));
}


//===--------------------------------------------------------------------===//
// Objects and methods (objfpc)
//===--------------------------------------------------------------------===//

/// The object a with context stands for (Self for a method body), or the
/// address of a with statement's record.
//===--------------------------------------------------------------------===//
// Reference counting (COM interfaces, objfpc)
//===--------------------------------------------------------------------===//

/// The runtime's reference counting entry points (runtime/io.c).
llvm::FunctionCallee CodeGenModule::intfRuntime(llvm::StringRef Name){
  llvm::Type *Ptr = B.getPtrTy();
  if (Name == "__pas_intf_assign")
    return classRuntime(Name, B.getVoidTy(), {Ptr, Ptr, Ptr});
  // __pas_intf_addref(obj), __pas_intf_clear(addr), __pas_free_instance,
  // __pas_interfaced_construct(ed)(obj)
  return classRuntime(Name, B.getVoidTy(), {Ptr});
}


/// Releases the COM interfaces in the object of managed type T at Addr
/// and sets them to nil.
void CodeGenModule::callRecordOp(RoutineDecl *Op,
                                 llvm::ArrayRef<llvm::Value *> Values){
  llvm::SmallVector<llvm::Value *, 3> Args;
  if (needsLink(Op))
    Args.push_back(llvm::ConstantPointerNull::get(B.getPtrTy()));
  Args.append(Values.begin(), Values.end());
  B.CreateCall(Functions[Op], Args);
}


void CodeGenModule::finalizeValue(llvm::Value *Addr, Type *T, bool Ends){
  if (auto *OA = llvm::dyn_cast<OpenArrayType>(T)) {
    forEachOpenElement(
        Addr, OA,
        [&](llvm::Value *Elem) {
          finalizeValue(Elem, OA->getElementType(), Ends);
        },
        "fini");
    return;
  }
  if (T->isAnsiString()) {
    astrCall("__pas_astr_clear", B.getVoidTy(), {Addr});
    return;
  }
  if (auto *DA = llvm::dyn_cast<DynArrayType>(T)) {
    Type *Elem = DA->getElementType();
    llvm::Value *Call = astrCall(
        isManaged(Elem) ? "__pas_dyn_clear" : "__pas_dyn_clear_pod",
        B.getVoidTy(), {Addr});
    if (!dynMayRaise(Elem))
      if (auto *CB = llvm::dyn_cast<llvm::CallBase>(Call))
        NoRaiseCalls.insert(CB);
    return;
  }
  if (T->isInterface()) {
    B.CreateCall(intfRuntime("__pas_intf_clear"), {Addr});
    return;
  }
  if (T->isClosureType()) {
    B.CreateCall(classRuntime("__pas_closure_clear", B.getVoidTy(),
                              {B.getPtrTy()}),
                 {Addr});
    return;
  }
  if (T->isTask() || T->isToken() || T->isIterator()) {
    B.CreateCall(classRuntime(T->isTask()       ? "__pas_task_clear"
                              : T->isIterator() ? "__pas_gen_clear"
                                                : "__pas_token_clear",
                              B.getVoidTy(), {B.getPtrTy()}),
                 {Addr});
    return;
  }
  if (auto *A = llvm::dyn_cast<ArrayType>(T)) {
    forEachElement(
        Addr, A,
        [&](llvm::Value *Elem) {
          finalizeValue(Elem, A->getElementType(), Ends);
        },
        "fini");
    return;
  }
  auto *R = llvm::cast<RecordType>(T);
  // (before its fields are released; a record with AddRef counts its
  // copies, so it is finalized when overwritten too)
  // (a moveonly value is the only one, so overwriting it ends its life)
  if (R->getFinalizer() && (Ends || R->getAddRefOp() || R->isMoveOnly()))
    callRecordOp(R->getFinalizer(), {Addr});
  llvm::SmallVector<FieldDecl *, 4> Owned;
  if (R->isOverlaid()) // (no owned fields)
    forManagedFields(Addr, R, [&](FieldDecl *F) {
      finalizeValue(fieldAddress(Addr, R, F), F->getType(), Ends);
    });
  else
    for (FieldDecl *F : R->getAllFields())
      if (F->isOwned())
        Owned.push_back(F);
      else if (isManaged(F->getType()))
        finalizeValue(fieldAddress(Addr, R, F), F->getType(), Ends);
  if (Owned.empty())
    return;
  // the owned fields' objects, the last declared first; a destructor that
  // raises does not stop the others: its exception is raised afterwards
  llvm::Type *Ptr = B.getPtrTy();
  llvm::StructType *ExcTy = llvm::StructType::get(Ptr, Ptr, Ptr);
  llvm::IRBuilder<> Entry(&CurFn->getEntryBlock(),
                          CurFn->getEntryBlock().begin());
  llvm::Value *Exc = Entry.CreateAlloca(ExcTy, nullptr, "owned.exc");
  B.CreateStore(llvm::Constant::getNullValue(ExcTy), Exc);
  for (FieldDecl *F : llvm::reverse(Owned))
    freeOwnedField(fieldAddress(Addr, R, F), F, Exc);
  B.CreateCall(classRuntime("__pas_owned_done", B.getVoidTy(),
                            {Ptr, B.getInt32Ty()}),
               {Exc, B.getInt32(0)});
}


void CodeGenModule::forManagedFields(llvm::Value *Addr, RecordType *R,
                                     llvm::function_ref<void(FieldDecl *)> Fn){
  auto Fields = R->getAllFields();
  if (!R->isOverlaid()) {
    for (FieldDecl *F : Fields)
      if (isManaged(F->getType()))
        Fn(F);
    return;
  }
  llvm::Value *Tag = nullptr;
  unsigned Index = 0;
  for (const UnionVariant &UV : R->getVariants()) {
    unsigned This = Index++;
    bool Any = false;
    for (unsigned K = 0; K < UV.NumFields; ++K)
      Any |= isManaged(Fields[UV.FirstField + K]->getType());
    if (!Any)
      continue;
    if (!Tag)
      Tag = B.CreateLoad(B.getInt8Ty(), fieldAddress(Addr, R, Fields[0]),
                         "union.tag");
    auto *Then = newBlock("union.variant"), *Next = newBlock("union.next");
    B.CreateCondBr(B.CreateICmpEQ(Tag, B.getInt8(This)), Then, Next);
    B.SetInsertPoint(Then);
    for (unsigned K = 0; K < UV.NumFields; ++K)
      if (isManaged(Fields[UV.FirstField + K]->getType()))
        Fn(Fields[UV.FirstField + K]);
    B.CreateBr(Next);
    B.SetInsertPoint(Next);
  }
}


/// One more reference to each COM interface in the object of managed type
/// T at Addr (a copy was made).
void CodeGenModule::addRefValue(llvm::Value *Addr, Type *T){
  if (auto *OA = llvm::dyn_cast<OpenArrayType>(T)) {
    forEachOpenElement(
        Addr, OA,
        [&](llvm::Value *Elem) { addRefValue(Elem, OA->getElementType()); },
        "addref");
    return;
  }
  if (T->isAnsiString()) {
    astrCall("__pas_astr_addref", B.getVoidTy(),
             {B.CreateLoad(B.getPtrTy(), Addr, "s")});
    return;
  }
  if (T->isDynArray()) {
    astrCall("__pas_dyn_addref", B.getVoidTy(),
             {B.CreateLoad(B.getPtrTy(), Addr, "a")});
    return;
  }
  if (T->isInterface()) {
    llvm::Value *Obj = B.CreateLoad(B.getPtrTy(), Addr, "obj");
    B.CreateCall(intfRuntime("__pas_intf_addref"), {Obj});
    return;
  }
  if (T->isClosureType()) { // its frame
    llvm::Value *Frame = B.CreateLoad(
        B.getPtrTy(), B.CreateStructGEP(memType(T), Addr, 1), "frame");
    B.CreateCall(frameRuntime("__pas_frame_addref"), {Frame});
    return;
  }
  if (T->isTask() || T->isToken() || T->isIterator()) {
    llvm::Value *H = B.CreateLoad(B.getPtrTy(), Addr,
                                  T->isTask()       ? "task"
                                  : T->isIterator() ? "iter"
                                                    : "token");
    B.CreateCall(classRuntime(T->isTask()       ? "__pas_task_addref"
                              : T->isIterator() ? "__pas_gen_addref"
                                                : "__pas_token_addref",
                              B.getVoidTy(), {B.getPtrTy()}),
                 {H});
    return;
  }
  if (auto *A = llvm::dyn_cast<ArrayType>(T)) {
    forEachElement(
        Addr, A,
        [&](llvm::Value *Elem) { addRefValue(Elem, A->getElementType()); },
        "addref");
    return;
  }
  auto *R = llvm::cast<RecordType>(T);
  forManagedFields(Addr, R, [&](FieldDecl *F) {
    addRefValue(fieldAddress(Addr, R, F), F->getType());
  });
  if (R->getAddRefOp()) // (after its fields', as in Free Pascal)
    callRecordOp(R->getAddRefOp(), {Addr});
}


void CodeGenModule::copyByOps(llvm::Value *Dst, llvm::Value *Src, Type *T,
                              bool Fresh){
  if (auto *A = llvm::dyn_cast<ArrayType>(T)) {
    OrdinalBounds Bd = getOrdinalBounds(A->getIndexType());
    uint64_t Count = static_cast<uint64_t>(Bd.Hi - Bd.Lo + 1);
    llvm::BasicBlock *Pre = B.GetInsertBlock();
    auto *Loop = newBlock("copy.loop");
    auto *Done = newBlock("copy.done");
    B.CreateBr(Loop);
    B.SetInsertPoint(Loop);
    llvm::PHINode *I = B.CreatePHI(B.getInt64Ty(), 2, "i");
    I->addIncoming(B.getInt64(0), Pre);
    llvm::Value *DE =
        B.CreateInBoundsGEP(memType(A), Dst, {B.getInt64(0), I});
    llvm::Value *SE =
        B.CreateInBoundsGEP(memType(A), Src, {B.getInt64(0), I});
    copyManaged(DE, SE, A->getElementType(), Fresh);
    llvm::Value *Next = B.CreateAdd(I, B.getInt64(1));
    I->addIncoming(Next, B.GetInsertBlock());
    B.CreateCondBr(B.CreateICmpEQ(Next, B.getInt64(Count)), Done, Loop);
    B.SetInsertPoint(Done);
    return;
  }
  auto *R = llvm::cast<RecordType>(T);
  if (R->getCopyOp()) {
    callRecordOp(R->getCopyOp(), {Src, Dst});
    return;
  }
  // The fields with Copy operators are assigned one by one, the others
  // copied together; what is overwritten is released last, as Src may be
  // part of it.
  llvm::SmallVector<FieldDecl *, 8> Plain, ByOps;
  for (FieldDecl *F : R->getAllFields())
    if (isManaged(F->getType()))
      (containsCopyOp(F->getType()) ? ByOps : Plain).push_back(F);
  for (FieldDecl *F : Plain)
    addRefValue(fieldAddress(Src, R, F), F->getType());
  llvm::Value *Old = createTemp(memType(T), "old");
  copyAggregate(Old, Dst, T);
  copyAggregate(Dst, Src, T);
  // (their old values back, for their assignment to see)
  for (FieldDecl *F : ByOps) {
    llvm::Value *To = fieldAddress(Dst, R, F);
    copyAggregate(To, fieldAddress(Old, R, F), F->getType());
  }
  for (FieldDecl *F : ByOps) {
    llvm::Value *To = fieldAddress(Dst, R, F);
    copyManaged(To, fieldAddress(Src, R, F), F->getType(), Fresh);
  }
  if (Fresh)
    return;
  for (FieldDecl *F : Plain)
    finalizeValue(fieldAddress(Old, R, F), F->getType(), /*Ends=*/false);
}


/// *Dst := *Src for a record or array T with COM interfaces.
void CodeGenModule::copyManaged(llvm::Value *Dst, llvm::Value *Src, Type *T,
                                bool Fresh){
  if (containsCopyOp(T)) { // (a temporary Src stays: finalized as usual)
    copyByOps(Dst, Src, T, Fresh);
    return;
  }
  // A function result with Finalize operators moves: were it copied,
  // they would run on the temporary while Dst holds the same value.
  llvm::Value *Live = TempLive.lookup(Src);
  if (!Live)
    addRefValue(Src, T);
  // The old value is released last: Src and Dst may be the same object.
  llvm::Value *Old = nullptr;
  if (!Fresh) {
    Old = createTemp(memType(T), "old");
    copyAggregate(Old, Dst, T);
  }
  copyAggregate(Dst, Src, T);
  if (Live)
    B.CreateStore(B.getFalse(), Live);
  if (Old)
    finalizeValue(Old, T, /*Ends=*/false);
}


/// Addr^ := V for a COM interface.
void CodeGenModule::storeInterface(llvm::Value *Addr, llvm::Value *V){
  llvm::Value *Obj = B.CreateExtractValue(V, 0, "obj");
  llvm::Value *Table = B.CreateExtractValue(V, 1, "itable");
  B.CreateCall(intfRuntime("__pas_intf_assign"), {Addr, Obj, Table});
}


/// Stores V (scalar, of type T) at Addr: counted for COM interfaces.
void CodeGenModule::storeValue(llvm::Value *Addr, llvm::Value *V, Type *T,
                               bool AllowTBAA){
  if (T->isAnsiString())
    // A static string constant has refs < 0: storing it needs no count.
    astrCall(llvm::isa<llvm::Constant>(V) ? "__pas_astr_take"
                                          : "__pas_astr_assign",
             B.getVoidTy(), {Addr, V});
  else if (auto *DA = llvm::dyn_cast<DynArrayType>(T)) {
    Type *Elem = DA->getElementType();
    bool UsePod = !isManaged(Elem) && !llvm::isa<llvm::ConstantPointerNull>(V);
    llvm::Value *Call = astrCall(
        UsePod ? "__pas_dyn_assign_pod" : "__pas_dyn_assign",
        B.getVoidTy(), {Addr, V});
    if (!dynMayRaise(Elem))
      if (auto *CB = llvm::dyn_cast<llvm::CallBase>(Call))
        NoRaiseCalls.insert(CB);
  }
  else if (T->isClosureType())
    B.CreateCall(classRuntime("__pas_closure_assign", B.getVoidTy(),
                              {B.getPtrTy(), B.getPtrTy(), B.getPtrTy()}),
                 {Addr, B.CreateExtractValue(V, 0, "fn"),
                  B.CreateExtractValue(V, 1, "frame")});
  else if (T->isTask() || T->isToken() || T->isIterator())
    B.CreateCall(classRuntime(T->isTask()       ? "__pas_task_assign"
                              : T->isIterator() ? "__pas_gen_assign"
                                                : "__pas_token_assign",
                              B.getVoidTy(), {B.getPtrTy(), B.getPtrTy()}),
                 {Addr, V});
  else if (isManaged(T))
    storeInterface(Addr, V);
  else
    storeScalar(Addr, V, T, AllowTBAA);
}


/// Copies the record or array T at Src to Dst: counted if managed.
void CodeGenModule::copyValue(llvm::Value *Dst, llvm::Value *Src, Type *T,
                              bool Fresh){
  if (isManaged(T))
    copyManaged(Dst, Src, T, Fresh);
  else
    copyAggregate(Dst, Src, T);
}


/// A function's result V, a COM interface (a reference the caller now
/// holds): kept in a temporary until the statement ends. T: its type, if
/// that may be a dynamic array.
llvm::Value *CodeGenModule::holdResult(llvm::Value *V, Type *T){
  heldTemp(V, T);
  return V;
}


llvm::Value *CodeGenModule::takeOrHoldAnsi(llvm::Value *V, bool NoHold){
  if (NoHold) {
    TookAnsiResult = true;
    return V;
  }
  return holdResult(V);
}


llvm::Value *CodeGenModule::takeOrHoldDyn(llvm::Value *V, Type *T, bool NoHold){
  if (NoHold) {
    TookDynResult = true;
    return V;
  }
  return holdResult(V, T);
}


/// holdResult's temporary: its address.
llvm::Value *CodeGenModule::heldTemp(llvm::Value *V, Type *T, bool ToRoutineEnd){
  // (released by finalizeValue: also a closure's)
  bool Dyn = T && (T->isDynArray() || T->isClosureType() || T->isTask() ||
                   T->isToken() || T->isIterator());
  llvm::IRBuilder<> Entry(&CurFn->getEntryBlock(),
                          CurFn->getEntryBlock().begin());
  llvm::Value *Slot = Entry.CreateAlloca(
      V->getType(), nullptr,
      Dyn ? "dyn.tmp" : V->getType()->isPointerTy() ? "astr.tmp" : "intf.tmp");
  Entry.CreateStore(llvm::Constant::getNullValue(V->getType()), Slot);
  if (Dyn)
    RecordTemps[Slot] = T;
  clearTemp(Slot); // a loop's previous
  if (PinTemps)
    pinInMemory(Slot);
  B.CreateStore(V, Slot);
  if (!ToRoutineEnd)
    LiveTemps.push_back(Slot);
  if (CurRoutine)
    RoutineTemps.push_back(Slot);
  return Slot;
}


void CodeGenModule::holdOwner(llvm::Value *V, Type *T, bool ToRoutineEnd){
  bool Dyn = T->isDynArray();
  astrCall(Dyn ? "__pas_dyn_addref" : "__pas_astr_addref", B.getVoidTy(), {V});
  heldTemp(V, T, ToRoutineEnd);
}


bool CodeGenModule::ownerMayMove(Expr *E, bool VarContainerArg){
  // The callee of the call being emitted cannot change this kind of owner
  // (a span kept in a variable outlives the call: no skipping).
  if (CurCallEffects >= 0 && !SpanKeptInVar) {
    unsigned Bit = E->getType()->isAnsiString() ? 1 : 2;
    if (!(static_cast<unsigned>(CurCallEffects) & (Bit | 4)))
      return false;
  }
  return ownerMayMoveVar(E, VarContainerArg);
}


bool CodeGenModule::ownerMayMoveVar(Expr *E, bool VarContainerArg){
  E = skipParens(unwrapConst(E));
  if (auto *F = llvm::dyn_cast<FieldExpr>(E))
    return !F->getBase()->getType()->isRecord() ||
           ownerMayMoveVar(F->getBase(), true);
  if (llvm::isa<IndexExpr>(E) || llvm::isa<DerefExpr>(E))
    return true;
  auto *N = llvm::dyn_cast<NameRefExpr>(E);
  if (!N)
    return false; // a temporary: held by the statement already
  if (N->getWith())
    return true;
  auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
  if (!V)
    return false; // a constant
  if (V->isConstParam())
    return false; // its caller holds it
  // (a global has no owner, and neither has the program's own body a routine)
  if (V->isVarParam() || V->isCaptured() || V->isAliased() ||
      !V->getOwner() || V->getOwner() != CurRoutine)
    return true;
  return VarContainerArg;
}


void CodeGenModule::holdVarArgOwners(Expr *Arg, bool VarContainerArg){
  Expr *E = skipParens(unwrapConst(Arg));
  for (;;) {
    if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
      if (!F->getBase()->getType()->isRecord())
        return;
      E = skipParens(unwrapConst(F->getBase()));
      continue;
    }
    auto *I = llvm::dyn_cast<IndexExpr>(E);
    if (!I || I->getProperty())
      return;
    Expr *Base = skipParens(unwrapConst(I->getBase()));
    if (I->getBase()->getType()->isDynArray()) {
      auto *N = llvm::dyn_cast<NameRefExpr>(Base);
      if (N && !N->getWith() && ownerMayMove(Base, VarContainerArg))
        holdOwner(visitExpr(Base), Base->getType());
    } else if (!I->getBase()->getType()->isArray()) {
      return;
    }
    E = Base;
  }
}


/// A function's record result V, holding ansistrings the caller now owns:
/// kept in a temporary until the statement ends. Returns its address.
llvm::Value *CodeGenModule::holdRecordResult(llvm::Value *V, Type *T){
  llvm::Value *Slot = newRecordTemp(V->getType(), T);
  B.CreateStore(V, Slot);
  setTempLive(Slot);
  return Slot;
}


llvm::Value *CodeGenModule::newRecordTemp(llvm::Type *Ty, Type *T){
  llvm::IRBuilder<> Entry(&CurFn->getEntryBlock(),
                          CurFn->getEntryBlock().begin());
  llvm::Value *Slot = Entry.CreateAlloca(Ty, nullptr, "rec.tmp");
  Entry.CreateStore(llvm::Constant::getNullValue(Ty), Slot);
  RecordTemps[Slot] = T;
  llvm::Value *Live = nullptr;
  if (containsManagementOp(T)) {
    Live = Entry.CreateAlloca(B.getInt1Ty(), nullptr, "rec.live");
    Entry.CreateStore(B.getFalse(), Live);
    TempLive[Slot] = Live;
  }
  clearTemp(Slot); // a loop's previous
  if (PinTemps) {
    pinInMemory(Slot);
    if (Live)
      pinInMemory(Live);
  }
  LiveTemps.push_back(Slot);
  if (CurRoutine)
    RoutineTemps.push_back(Slot);
  return Slot;
}


void CodeGenModule::setTempLive(llvm::Value *Slot){
  if (llvm::Value *Live = TempLive.lookup(Slot))
    B.CreateStore(B.getTrue(), Live);
}


llvm::Value *CodeGenModule::carriedValue(VarDecl *V){
  llvm::Value *Addr = varAddress(V);
  Type *T = V->getType();
  if (!containsManagementOp(T))
    return Addr;
  llvm::Value *Slot = newRecordTemp(memType(T), T);
  copyAggregate(Slot, Addr, T);
  emitZeroInit(Addr, T);
  setTempLive(Slot);
  return Slot;
}


/// Releases the temporaries held since LiveTemps had Mark entries.
void CodeGenModule::releaseTemps(size_t Mark){
  for (size_t I = Mark; I < LiveTemps.size(); ++I)
    clearTemp(LiveTemps[I]);
  LiveTemps.resize(Mark);
}


/// Releases the ansistring or COM interface held in the temporary Slot.
void CodeGenModule::clearTemp(llvm::Value *Slot){
  if (llvm::Value *Live = TempLive.lookup(Slot)) {
    auto *LiveBB = newBlock("tmp.live"), *DoneBB = newBlock("tmp.done");
    B.CreateCondBr(B.CreateLoad(B.getInt1Ty(), Live), LiveBB, DoneBB);
    B.SetInsertPoint(LiveBB);
    B.CreateStore(B.getFalse(), Live);
    finalizeValue(Slot, RecordTemps.lookup(Slot));
    B.CreateBr(DoneBB);
    B.SetInsertPoint(DoneBB);
  } else if (Type *T = RecordTemps.lookup(Slot))
    finalizeValue(Slot, T);
  else if (llvm::cast<llvm::AllocaInst>(Slot)->getAllocatedType()->isPointerTy())
    astrCall("__pas_astr_clear", B.getVoidTy(), {Slot});
  else
    B.CreateCall(intfRuntime("__pas_intf_clear"), {Slot});
}


/// Is E a const parameter (whose value its caller owns)?
bool CodeGenModule::isConstParamRef(Expr *E){
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    if (auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl()))
      return V->isConstParam();
  return false;
}


void CodeGenModule::emitAnsiIndexCheck(llvm::Value *S, llvm::Value *X, SourceLocation L){
  if (rangeChecks(L))
    emitRuntimeCheck(
        B.CreateICmpNE(astrCall("__pas_astr_bad_index", B.getInt32Ty(), {S, X}),
                       B.getInt32(0)),
        "string index out of bounds", L);
}


llvm::Value *CodeGenModule::visitExpr(Expr *E){
  if (E->getLoweredCode()) { // a union value: built in its hidden variable
    visitStmt(E->getLoweredCode());
    if (auto *N = llvm::dyn_cast<NameRefExpr>(E->getLoweredResult()))
      if (E->getType()->isStructured())
        return carriedValue(llvm::cast<VarDecl>(N->getDecl()));
    return visitExpr(E->getLoweredResult());
  }
  if (E->getConversion())
    return emitConversion(E);
  return ExprVisitor<CodeGenModule, llvm::Value *>::visitExpr(E);
}


llvm::Value *CodeGenModule::emitConversion(Expr *E){
  RoutineDecl *Op = E->getConversion();
  E->suspendConversion();
  llvm::Value *V = emitCall(Op, {E});
  E->resumeConversion();
  return V;
}


//===--------------------------------------------------------------------===//
// goto
//===--------------------------------------------------------------------===//

llvm::BasicBlock *CodeGenModule::labelBlock(LabelDecl *L){
  llvm::BasicBlock *&BB = LabelBlocks[L];
  if (!BB)
    BB = newBlock("label." + L->getName().Name);
  return BB;
}


/// At entry of a block that is the target of non-local gotos:
/// switch (_setjmp(buf)) { case k: goto label_k; }
void CodeGenModule::emitSetJmpDispatch(Block &Blk, llvm::Value *Buf){
  llvm::Value *R = B.CreateCall(RT.SetJmp, {Buf}, "jmp");
  auto *Start = newBlock("body");
  llvm::SwitchInst *SW = B.CreateSwitch(R, Start);
  for (Decl *D : Blk.getDecls())
    if (auto *L = llvm::dyn_cast<LabelDecl>(D); L && L->isNonLocal())
      SW->addCase(B.getInt32(L->getIndex()), labelBlock(L));
  B.SetInsertPoint(Start);
}


//===--------------------------------------------------------------------===//
// Operators
//===--------------------------------------------------------------------===//

llvm::Value *CodeGenModule::emitShortCircuit(BinaryExpr *E){
  bool IsAnd = E->getOp() == BinaryOp::And;
  llvm::Value *L = visitExpr(E->getLHS());
  llvm::BasicBlock *LHSEnd = B.GetInsertBlock();
  auto *RHSBB = newBlock(IsAnd ? "and.rhs" : "or.rhs");
  auto *EndBB = newBlock(IsAnd ? "and.end" : "or.end");
  if (IsAnd)
    B.CreateCondBr(L, RHSBB, EndBB);
  else
    B.CreateCondBr(L, EndBB, RHSBB);

  llvm::SmallVector<LengthBound, 4> Bounds;
  llvm::SmallVector<ConstBound, 4> CBounds;
  bool HaveState = false;
  RangeState Saved;
  if (IsAnd && !RangeLocals.empty()) {
    collectLengthBounds(E->getLHS(), Bounds);
    collectConstBounds(E->getLHS(), CBounds);
    if (!Bounds.empty() || !CBounds.empty()) {
      Saved = saveRangeState();
      HaveState = true;
      applyLengthBounds(Bounds);
      applyConstBounds(CBounds);
    }
  }
  B.SetInsertPoint(RHSBB);
  llvm::Value *R = visitExpr(E->getRHS());
  if (HaveState)
    restoreRangeState(Saved);
  llvm::BasicBlock *RHSEnd = B.GetInsertBlock();
  B.CreateBr(EndBB);

  B.SetInsertPoint(EndBB);
  llvm::PHINode *Phi = B.CreatePHI(B.getInt1Ty(), 2, IsAnd ? "and" : "or");
  Phi->addIncoming(B.getInt1(!IsAnd), LHSEnd);
  Phi->addIncoming(R, RHSEnd);
  return Phi;
}


// Checks are skipped when a constant divisor makes them provably pass.
bool CodeGenModule::isConstNonZero(llvm::Value *V){
  auto *C = llvm::dyn_cast<llvm::ConstantInt>(V);
  return C && !C->isZero();
}

bool CodeGenModule::isConstNotMinusOne(llvm::Value *V){
  auto *C = llvm::dyn_cast<llvm::ConstantInt>(V);
  return C && !C->isMinusOne();
}


llvm::Constant *CodeGenModule::intConst(llvm::Value *Like, int64_t V){
  return llvm::ConstantInt::get(Like->getType(), static_cast<uint64_t>(V), true);
}


llvm::Value *CodeGenModule::emitDiv(llvm::Value *L, llvm::Value *R, bool Signed,
                     SourceLocation Loc){
  if (Signed) {
    ValueRange XL = rangeOfValue(L), XR = rangeOfValue(R);
    if (XL.Known && XL.Lo >= 0 && XR.Known && XR.Lo > 0)
      return B.CreateUDiv(L, R, "div");
  }
  if (!isConstNonZero(R))
    emitDivZeroCheck(B.CreateICmpEQ(R, intConst(R, 0)), Loc);
  if (!Signed)
    return B.CreateUDiv(L, R, "div");
  // INT_MIN div -1 overflows (and traps on x86).
  if (!isConstNotMinusOne(R)) {
    llvm::Value *Min = llvm::ConstantInt::get(
        L->getType(),
        llvm::APInt::getSignedMinValue(L->getType()->getIntegerBitWidth()));
    llvm::Value *IsMin = B.CreateICmpEQ(L, Min);
    llvm::Value *IsMinusOne = B.CreateICmpEQ(R, intConst(R, -1));
    llvm::Value *Overflow = B.CreateAnd(IsMin, IsMinusOne);
    emitOverflowCheck(Overflow, "integer overflow in 'div'", Loc);
  }
  return B.CreateSDiv(L, R, "div");
}


llvm::Value *CodeGenModule::emitMod(llvm::Value *L, llvm::Value *R, bool Signed,
                     SourceLocation Loc){
  if (Signed) {
    ValueRange XL = rangeOfValue(L), XR = rangeOfValue(R);
    if (XL.Known && XL.Lo >= 0 && XR.Known && XR.Lo > 0)
      return B.CreateURem(L, R, "mod");
  }
  if (LangOpts.Mode == LangMode::ISO) {
    // ISO 7185 6.7.2.2: error if j <= 0; result is i - k*j with
    // 0 <= result < j.
    auto *CR = llvm::dyn_cast<llvm::ConstantInt>(R);
    if (!CR || !CR->getValue().isStrictlyPositive())
      emitRuntimeCheck(B.CreateICmpSLE(R, intConst(R, 0)),
                       "'mod' by zero or a negative number", Loc);
    llvm::Value *Rem = B.CreateSRem(L, R);
    llvm::Value *Fixed = B.CreateAdd(Rem, R);
    return B.CreateSelect(B.CreateICmpSLT(Rem, intConst(Rem, 0)), Fixed, Rem,
                          "mod");
  }
  // Turbo/FPC: sign follows the dividend (like C %).
  if (!isConstNonZero(R))
    emitDivZeroCheck(B.CreateICmpEQ(R, intConst(R, 0)), Loc);
  if (!Signed)
    return B.CreateURem(L, R, "mod");
  // x mod -1 == 0, but INT_MIN srem -1 traps on x86: divide by 1 instead.
  llvm::Value *SafeR = B.CreateSelect(B.CreateICmpEQ(R, intConst(R, -1)),
                                      intConst(R, 1), R);
  return B.CreateSRem(L, SafeR, "mod");
}


llvm::Value *CodeGenModule::compareInts(BinaryOp Op, llvm::Value *L, llvm::Value *R,
                         bool Signed){
  llvm::CmpInst::Predicate P;
  switch (Op) {
  case BinaryOp::Eq: P = llvm::CmpInst::ICMP_EQ; break;
  case BinaryOp::Ne: P = llvm::CmpInst::ICMP_NE; break;
  case BinaryOp::Lt: P = Signed ? llvm::CmpInst::ICMP_SLT : llvm::CmpInst::ICMP_ULT; break;
  case BinaryOp::Le: P = Signed ? llvm::CmpInst::ICMP_SLE : llvm::CmpInst::ICMP_ULE; break;
  case BinaryOp::Gt: P = Signed ? llvm::CmpInst::ICMP_SGT : llvm::CmpInst::ICMP_UGT; break;
  case BinaryOp::Ge: P = Signed ? llvm::CmpInst::ICMP_SGE : llvm::CmpInst::ICMP_UGE; break;
  default: llvm_unreachable("not a comparison");
  }
  return B.CreateICmp(P, L, R, "cmp");
}


static bool tryAnsiConstLength(Expr *E, uint32_t &Len);

llvm::Value *CodeGenModule::emitCompare(BinaryExpr *E){
  BinaryOp Op = E->getOp();
  Type *LT = E->getLHS()->getType(), *RTy = E->getRHS()->getType();
  if (Op == BinaryOp::In)
    return emitIn(E);
  if (LT->isSet()) {
    // Compared in the larger of the two representations.
    Type *Wide = setBits(RTy) > setBits(LT) ? RTy : LT;
    llvm::Value *L = visitExpr(E->getLHS());
    L = convertSet(L, LT, Wide);
    llvm::Value *R = visitExpr(E->getRHS());
    R = convertSet(R, RTy, Wide);
    llvm::Value *Zero = llvm::ConstantInt::get(setType(Wide), 0);
    switch (Op) {
    case BinaryOp::Eq: return B.CreateICmpEQ(L, R, "cmp");
    case BinaryOp::Ne: return B.CreateICmpNE(L, R, "cmp");
    case BinaryOp::Le: // L is a subset of R
      return B.CreateICmpEQ(B.CreateAnd(L, B.CreateNot(R)), Zero, "subset");
    default:           // L is a superset of R
      return B.CreateICmpEQ(B.CreateAnd(R, B.CreateNot(L)), Zero, "superset");
    }
  }
  if (needsStringCompare(LT, RTy) &&
      (LT->isAnsiString() || RTy->isAnsiString())) {
    if (isSliceExpr(E->getLHS()) || isSliceExpr(E->getRHS()))
      return emitSliceCompare(Op, E->getLHS(), E->getRHS());
    uint32_t CL = 0, CR = 0;
    if ((Op == BinaryOp::Eq || Op == BinaryOp::Ne) &&
        (tryAnsiConstLength(E->getLHS(), CL) ||
         tryAnsiConstLength(E->getRHS(), CR)))
      return emitSliceCompare(Op, E->getLHS(), E->getRHS());
    llvm::Value *L = emitAnsi(E->getLHS());
    llvm::Value *R = emitAnsi(E->getRHS());
    if (Op == BinaryOp::Eq || Op == BinaryOp::Ne) {
      llvm::Value *Eq = astrCall("__pas_astr_eq", B.getInt32Ty(), {L, R});
      return B.CreateICmp(Op == BinaryOp::Eq ? llvm::CmpInst::ICMP_NE
                                             : llvm::CmpInst::ICMP_EQ,
                          Eq, B.getInt32(0), "cmp");
    }
    return compareInts(Op, astrCall("__pas_astr_compare", B.getInt32Ty(), {L, R}),
                       B.getInt32(0), /*Signed=*/true);
  }
  if (needsStringCompare(LT, RTy)) { // Turbo/FPC string comparison
    llvm::Value *Cmp = B.CreateCall(
        RT.StrCompare, {emitPStr(E->getLHS()), emitPStr(E->getRHS())});
    return compareInts(Op, Cmp, B.getInt32(0), /*Signed=*/true);
  }
  if (isMethodPointerType(LT) || isMethodPointerType(RTy)) {
    auto Part = [&](Expr *X) -> llvm::Value * {
      return llvm::isa<NilExpr>(skipParens(X))
                 ? llvm::Constant::getNullValue(
                       llvm::StructType::get(B.getPtrTy(), B.getPtrTy()))
                 : visitExpr(X);
    };
    llvm::Value *L = Part(E->getLHS());
    llvm::Value *R = Part(E->getRHS());
    // The code only, as in Free Pascal.
    llvm::Value *LC = B.CreateExtractValue(L, 0);
    llvm::Value *RC = B.CreateExtractValue(R, 0);
    return Op == BinaryOp::Eq ? B.CreateICmpEQ(LC, RC, "cmp")
                              : B.CreateICmpNE(LC, RC, "cmp");
  }
  if (LT->isPointer() || LT->isNil() || LT->isClass() || LT->isClassRef() ||
      LT->isInterface() || LT->isDynArray()) { // interfaces: their objects
    llvm::Value *L = interfaceObject(visitExpr(E->getLHS()));
    llvm::Value *R = interfaceObject(visitExpr(E->getRHS()));
    switch (Op) {
    case BinaryOp::Eq: return B.CreateICmpEQ(L, R, "cmp");
    case BinaryOp::Ne: return B.CreateICmpNE(L, R, "cmp");
    // Pointers, by address (Turbo/FPC).
    case BinaryOp::Lt: return B.CreateICmpULT(L, R, "cmp");
    case BinaryOp::Le: return B.CreateICmpULE(L, R, "cmp");
    case BinaryOp::Gt: return B.CreateICmpUGT(L, R, "cmp");
    default:           return B.CreateICmpUGE(L, R, "cmp");
    }
  }

  if (LT->isStringType()) {
    // Equal-length strings compare lexicographically (unsigned chars).
    llvm::Value *Cmp = B.CreateCall(
        RT.Memcmp, {emitAddress(E->getLHS()), emitAddress(E->getRHS()),
                    B.getInt64(LT->getStringLength())});
    return compareInts(Op, Cmp, B.getInt32(0), /*Signed=*/true);
  }
  if (LT->isReal() || RTy->isReal()) {
    // (the type Sema chose: the wider real, or a single with a constant)
    Type *OpTy = E->getOperandType();
    llvm::Type *RealTy = OpTy && OpTy->isReal() ? realTy(OpTy) : B.getDoubleTy();
    llvm::Value *L = toRealTy(visitExpr(E->getLHS()), LT, RealTy);
    llvm::Value *R = toRealTy(visitExpr(E->getRHS()), RTy, RealTy);
    llvm::CmpInst::Predicate P;
    switch (Op) {
    case BinaryOp::Eq: P = llvm::CmpInst::FCMP_OEQ; break;
    case BinaryOp::Ne: P = llvm::CmpInst::FCMP_UNE; break;
    case BinaryOp::Lt: P = llvm::CmpInst::FCMP_OLT; break;
    case BinaryOp::Le: P = llvm::CmpInst::FCMP_OLE; break;
    case BinaryOp::Gt: P = llvm::CmpInst::FCMP_OGT; break;
    default:           P = llvm::CmpInst::FCMP_OGE; break;
    }
    return B.CreateFCmp(P, L, R, "cmp");
  }
  llvm::Value *L = visitExpr(E->getLHS());
  llvm::Value *R = visitExpr(E->getRHS());
  if (Type *OpTy = E->getOperandType()) { // integers of possibly different types
    L = convertOrdinal(L, LT, OpTy);
    R = convertOrdinal(R, RTy, OpTy);
    return compareInts(Op, L, R, isSignedOrdinal(OpTy));
  }
  return compareInts(Op, L, R, isSignedOrdinal(LT));
}


/// Statements carry their source position into the debug info.
void CodeGenModule::visitStmt(Stmt *S){
  setDebugLoc(S->getBeginLoc());
  size_t Mark = LiveTemps.size(), StringMark = StringTemps.size();
  // The ranges of RangeLocals (optimization3 item 4) hold from store to
  // store in straight-line code. A statement with other control flow
  // forgets those of the variables it writes when it ends, since they
  // depend on the path taken; and when it starts, if code in it may run
  // again or be reached from the middle of it (a loop, a try statement).
  // A for loop does its own (visitForStmt).
  VarSet Written, WrittenReal;
  bool Track = !RangeLocals.empty() && !llvm::isa<AssignStmt>(S) &&
               !llvm::isa<CompoundStmt>(S) && !llvm::isa<ProcCallStmt>(S) &&
               !llvm::isa<EmptyStmt>(S) && !llvm::isa<ForStmt>(S) &&
               !llvm::isa<WhileStmt>(S);
  bool TrackReal = !RealRangeLocals.empty() && !llvm::isa<AssignStmt>(S) &&
                   !llvm::isa<CompoundStmt>(S) &&
                   !llvm::isa<ProcCallStmt>(S) && !llvm::isa<EmptyStmt>(S) &&
                   !llvm::isa<ForStmt>(S) && !llvm::isa<WhileStmt>(S);
  if (Track) {
    Written = rangeLocalsWrittenBy(S);
    if (!llvm::isa<IfStmt>(S) && !llvm::isa<CaseStmt>(S) &&
        !llvm::isa<WithStmt>(S))
      forgetRanges(Written);
  }
  if (TrackReal) {
    WrittenReal = realRangeLocalsWrittenBy(S);
    if (!llvm::isa<IfStmt>(S) && !llvm::isa<CaseStmt>(S) &&
        !llvm::isa<WithStmt>(S))
      forgetRealBounds(WrittenReal);
  }
  if (!llvm::isa<CompoundStmt>(S) && !llvm::isa<IfStmt>(S) &&
      !llvm::isa<AssignStmt>(S))
    AtRoutineTail = false;
  StmtVisitor<CodeGenModule>::visitStmt(S);
  AtRoutineTail = false;
  if (Track)
    forgetRanges(Written);
  if (TrackReal)
    forgetRealBounds(WrittenReal);
  releaseTemps(Mark); // the results held by its expressions
  releaseStringTemps(StringMark);
}


//===--------------------------------------------------------------------===//
// Statements
//===--------------------------------------------------------------------===//

void CodeGenModule::visitEmptyStmt(EmptyStmt *){}


/// The statements of a sequence. After one that declares owned
/// variables, the rest is the protected part of a try-finally that frees
/// them: their scope ends with the sequence, however it is left.
void CodeGenModule::emitSequence(llvm::ArrayRef<Stmt *> Body){
  bool Tail = AtRoutineTail;
  AtRoutineTail = false;
  for (size_t I = 0; I < Body.size(); ++I) {
    AtRoutineTail = Tail && (I + 1 == Body.size());
    visitStmt(Body[I]);
    AtRoutineTail = false;
    llvm::ArrayRef<VarDecl *> Declared;
    auto *D = llvm::dyn_cast<VarDeclStmt>(Body[I]);
    if (D)
      Declared = D->getVars();
    else if (auto *DS = llvm::dyn_cast<DestructureStmt>(Body[I]))
      Declared = DS->getVars();
    llvm::SmallVector<VarDecl *, 2> Scoped;
    for (VarDecl *V : Declared)
      if (V->hasBlockLifetime())
        Scoped.push_back(V);
    if (!Scoped.empty()) {
      emitScoped(Scoped, [&] { emitSequence(Body.drop_front(I + 1)); });
      return;
    }
    if (!D)
      continue;
    llvm::SmallVector<VarDecl *, 2> Owned;
    for (VarDecl *V : D->getVars())
      if (V->isOwned())
        Owned.push_back(V);
    if (Owned.empty())
      continue;
    emitTryFinally([&] { emitSequence(Body.drop_front(I + 1)); },
                   [&](llvm::Value *State) { emitFreeOwned(Owned, State); });
    return;
  }
}


void CodeGenModule::emitScoped(llvm::ArrayRef<VarDecl *> Vars,
                               llvm::function_ref<void()> Body){
  emitTryFinally(Body, [&](llvm::Value *) {
    for (VarDecl *V : llvm::reverse(Vars)) {
      llvm::Value *Addr = varAddress(V);
      finalizeValue(Addr, V->getType());
      emitZeroInit(Addr, V->getType());
    }
  });
}


/// var x: T [:= e]: x is set each time the statement runs, to e or to
/// zero (what it held, in an earlier iteration, is released).
void CodeGenModule::visitVarDeclStmt(VarDeclStmt *S){
  if (AssignStmt *A = S->getInitAssign()) {
    // A variable with block lifetime is empty here.
    if (S->getVars()[0]->hasBlockLifetime()) {
      AssignStmt *Saved = InitializingAssign;
      InitializingAssign = A;
      visitStmt(A);
      InitializingAssign = Saved;
      return;
    }
    // In a loop, each iteration has a new variable: the previous one's
    // lifetime ends (an assignment alone would not finalize it).
    // (a record with AddRef or Copy: its assignment sees to the value
    // overwritten)
    if (!Loops.empty())
      for (VarDecl *V : S->getVars()) {
        auto *RT = llvm::dyn_cast<RecordType>(V->getType());
        if (containsManagementOp(V->getType()) &&
            !(RT && (RT->getAddRefOp() || RT->getCopyOp()))) {
          finalizeValue(varAddress(V), V->getType());
          emitZeroInit(varAddress(V), V->getType());
        }
      }
    visitStmt(A);
    return;
  }
  for (VarDecl *V : S->getVars()) {
    Type *T = V->getType();
    llvm::Value *Addr = varAddress(V);
    if (V->isOwned()) {
      B.CreateCall(classRuntime("__pas_owned_set", B.getVoidTy(),
                                {B.getPtrTy(), B.getPtrTy()}),
                   {Addr, llvm::ConstantPointerNull::get(B.getPtrTy())});
      continue;
    }
    if (containsFile(T))
      continue; // (opened when its routine starts)
    if (isManaged(T) && !V->hasBlockLifetime())
      finalizeValue(Addr, T);
    emitZeroInit(Addr, T);
  }
}


/// If Value is Target + x, for a short string variable Target named in
/// both places: x.
Expr *CodeGenModule::appendedTo(Expr *Target, Expr *Value){
  auto *T = llvm::dyn_cast<NameRefExpr>(Target);
  auto *Sum = llvm::dyn_cast<BinaryExpr>(Value);
  if (!T || !Sum || Sum->getOp() != BinaryOp::Add || Sum->getOperator() ||
      !Sum->getType()->isShortString())
    return nullptr;
  auto *L = llvm::dyn_cast<NameRefExpr>(Sum->getLHS());
  if (!L || !llvm::isa_and_nonnull<VarDecl>(T->getDecl()) ||
      L->getDecl() != T->getDecl() || T->getWith() || L->getWith())
    return nullptr;
  return Sum->getRHS();
}


Expr *CodeGenModule::skipParens(Expr *E){
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  return E;
}


bool CodeGenModule::isTargetName(Expr *E, VarDecl *V){
  auto *N = llvm::dyn_cast<NameRefExpr>(skipParens(E));
  return N && N->getDecl() == V && !N->getWith();
}


/// Is E, after parentheses and ansistring casts, Target itself?
bool CodeGenModule::isDirectTargetRef(Expr *E, VarDecl *V){
  E = skipParens(E);
  if (auto *C = llvm::dyn_cast<CallExpr>(E);
      C && E->getType()->isAnsiString() && C->getArgs().size() == 1 &&
      (C->isVarCast() || llvm::isa_and_nonnull<TypeDecl>(C->getDecl())))
    return isDirectTargetRef(C->getArgs()[0], V);
  return isTargetName(E, V);
}


/// The right operands of a left-nested ansistring addition whose leftmost
/// operand is V: s + a + b gives {a, b}.
bool CodeGenModule::ansiAppends(Expr *Value, VarDecl *V,
                        llvm::SmallVectorImpl<Expr *> &Parts){
  auto *Sum = llvm::dyn_cast<BinaryExpr>(Value);
  if (!Sum || Sum->getOp() != BinaryOp::Add || Sum->getOperator() ||
      !Value->getType()->isAnsiString())
    return false;
  if (!isTargetName(Sum->getLHS(), V) &&
      !ansiAppends(Sum->getLHS(), V, Parts))
    return false;
  Parts.push_back(Sum->getRHS());
  return true;
}


/// A fresh ansistring result (call, +, Copy/Concat, or char/pchar/shortstring
/// conversion): its reference can move directly into an assignment target via
/// __pas_astr_take instead of holding a temporary and recounting 1 -> 2 -> 1.
bool CodeGenModule::isFreshAnsiCall(Expr *Value){
  Value = skipParens(Value);
  if (!Value->getType()->isAnsiString()) {
    if (llvm::isa<StringLiteralExpr>(Value))
      return false;
    if (auto *N = llvm::dyn_cast<NameRefExpr>(unwrapConst(Value)))
      if (auto *C = llvm::dyn_cast<ConstDecl>(N->getDecl());
          C && C->getValue().K == ConstValue::String)
        return false;
    return true;
  }
  if (auto *Sum = llvm::dyn_cast<BinaryExpr>(Value))
    return Sum->getOp() == BinaryOp::Add && !Sum->getOperator();
  if (llvm::isa<InheritedExpr>(Value) ||
      llvm::isa<IndirectCallExpr>(Value))
    return true;
  auto *C = llvm::dyn_cast<CallExpr>(Value);
  if (!C || C->isVarCast() || C->isMethodCast())
    return false;
  if (C->getCalleeValue())
    return true;
  if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl()))
    return BD->getBuiltinKind() == BuiltinKind::Copy ||
           (BD->getBuiltinKind() == BuiltinKind::Concat &&
            C->getArgs().size() >= 2);
  return llvm::isa_and_nonnull<RoutineDecl>(C->getDecl()) ||
         llvm::isa_and_nonnull<VarDecl>(C->getDecl());
}


bool CodeGenModule::canMoveAnsiLocalToResult(VarDecl *TV, Expr *Value,
                                             bool TailMove){
  if (!TailMove || !TV || !CurRoutine || !CurRoutine->isFunction() ||
      CurRoutine->isAsync() || CurRoutine->isIterator() || !Cleanups.empty() ||
      TV != CurRoutine->getResultVar())
    return false;
  auto *N = llvm::dyn_cast<NameRefExpr>(skipParens(Value));
  if (!N || N->getWith())
    return false;
  auto *LV = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
  if (!LV || LV == TV || !LV->getType()->isAnsiString() ||
      LV->isCaptured() || BorrowedAnsiParams.count(LV) ||
      LV->isTypedConst() || LV->getAbsolute() || LV->isConstParam() ||
      LV->isVarParam() || LV->isOutParam() || isByRef(LV))
    return false;
  for (VarDecl *P : CurRoutine->getParams())
    if (P == LV)
      return true;
  for (Decl *D : CurRoutine->getBody()->getDecls())
    if (D == LV)
      return true;
  return false;
}


void CodeGenModule::emitAnsiAssign(llvm::Value *Dst, Expr *Target, VarDecl *TV,
                                   Expr *Value, bool TailMove){
  if (canMoveAnsiLocalToResult(TV, Value, TailMove)) {
    auto *LV = llvm::cast<VarDecl>(
        llvm::cast<NameRefExpr>(skipParens(Value))->getDecl());
    llvm::Value *SrcAddr = varAddress(LV);
    llvm::Value *V = B.CreateLoad(B.getPtrTy(), SrcAddr, "ansi.move");
    B.CreateStore(llvm::ConstantPointerNull::get(B.getPtrTy()), SrcAddr);
    astrCall("__pas_astr_take", B.getVoidTy(), {Dst, V});
    return;
  }
  bool Take = isFreshAnsiCall(Value) &&
              (!Target || llvm::isa<NameRefExpr>(Target));
  if (Take) {
    NoHoldAnsiResult = true;
    TookAnsiResult = false;
  }
  llvm::Value *V = emitAnsi(Value);
  if (Take) {
    NoHoldAnsiResult = false;
    Take = TookAnsiResult;
  }
  if (!Dst)
    Dst = emitAddress(Target);
  if (Take) {
    astrCall("__pas_astr_take", B.getVoidTy(), {Dst, V});
    return;
  }
  storeValue(Dst, V, TV ? TV->getType() : Target->getType());
}


bool CodeGenModule::isFreshDynCall(Expr *Value){
  Value = skipParens(Value);
  if (!Value->getType()->isDynArray())
    return false;
  if (llvm::isa<InheritedExpr>(Value) ||
      llvm::isa<IndirectCallExpr>(Value) ||
      llvm::isa<MoveExpr>(Value))
    return true;
  auto *C = llvm::dyn_cast<CallExpr>(Value);
  if (!C || C->isVarCast() || C->isMethodCast())
    return false;
  if (C->getCalleeValue())
    return true;
  if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl()))
    return BD->getBuiltinKind() == BuiltinKind::Copy;
  return llvm::isa_and_nonnull<RoutineDecl>(C->getDecl()) ||
         llvm::isa_and_nonnull<VarDecl>(C->getDecl());
}


bool CodeGenModule::canMoveDynLocalToResult(VarDecl *TV, Expr *Value,
                                            bool TailMove){
  if (!TailMove || !TV || !CurRoutine || !CurRoutine->isFunction() ||
      CurRoutine->isAsync() || CurRoutine->isIterator() || !Cleanups.empty() ||
      TV != CurRoutine->getResultVar())
    return false;
  auto *N = llvm::dyn_cast<NameRefExpr>(skipParens(Value));
  if (!N || N->getWith())
    return false;
  auto *LV = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
  if (!LV || LV == TV || !LV->getType()->isDynArray() ||
      LV->isCaptured() || BorrowedAnsiParams.count(LV) ||
      LV->isTypedConst() || LV->getAbsolute() || LV->isConstParam() ||
      LV->isVarParam() || LV->isOutParam() || isByRef(LV))
    return false;
  for (VarDecl *P : CurRoutine->getParams())
    if (P == LV)
      return true;
  for (Decl *D : CurRoutine->getBody()->getDecls())
    if (D == LV)
      return true;
  return false;
}


void CodeGenModule::emitDynAssign(llvm::Value *Dst, Expr *Target, VarDecl *TV,
                                  Expr *Value, bool TailMove){
  Type *TT = TV ? TV->getType() : Target->getType();
  Type *Elem = llvm::cast<DynArrayType>(TT)->getElementType();
  auto emitTake = [&](llvm::Value *D, llvm::Value *V) {
    bool UsePod = !isManaged(Elem) && !llvm::isa<llvm::ConstantPointerNull>(V);
    llvm::Value *Call = astrCall(
        UsePod ? "__pas_dyn_take_pod" : "__pas_dyn_take",
        B.getVoidTy(), {D, V});
    if (!dynMayRaise(Elem))
      if (auto *CB = llvm::dyn_cast<llvm::CallBase>(Call))
        NoRaiseCalls.insert(CB);
  };
  if (canMoveDynLocalToResult(TV, Value, TailMove)) {
    auto *LV = llvm::cast<VarDecl>(
        llvm::cast<NameRefExpr>(skipParens(Value))->getDecl());
    llvm::Value *SrcAddr = varAddress(LV);
    llvm::Value *V = B.CreateLoad(B.getPtrTy(), SrcAddr, "dyn.move");
    B.CreateStore(llvm::ConstantPointerNull::get(B.getPtrTy()), SrcAddr);
    if (!Dst)
      Dst = emitAddress(Target);
    emitTake(Dst, V);
    refreshDynCopy(LV);
    refreshDynCopy(TV);
    return;
  }
  bool Take = isFreshDynCall(Value) &&
              (!Target || llvm::isa<NameRefExpr>(Target));
  if (Take) {
    NoHoldDynResult = true;
    TookDynResult = false;
  }
  llvm::Value *V = convertForAssign(visitExpr(Value), Value->getType(), TT,
                                    Value->getBeginLoc());
  if (Take) {
    NoHoldDynResult = false;
    Take = TookDynResult;
  }
  if (!Dst)
    Dst = emitAddress(Target);
  if (Take)
    emitTake(Dst, V);
  else
    storeValue(Dst, V, TT);
  refreshDynCopy(TV);
}


/// optimization3 item 1: `Result := F(...)` where F returns a record by
/// pointer: this function's own result pointer is passed on to F, instead
/// of a temporary that is then copied. The pointer is `noalias` (the
/// caller's fresh temporary), so nothing else can see the record while F
/// writes it. Not done when
///  - the routine has a try or a non-local label (an exception caught
///    here could see a half-written result),
///  - the result variable is captured (a nested routine could read it),
///  - an argument mentions the result (F zeroes and fills it before it
///    copies its value parameters).
/// Returns whether the assignment was emitted.
bool CodeGenModule::emitResultInPlace(Expr *Target, Expr *Value, Type *TT){
  if (!returnsByPointer(TT) || !CurRoutine || !CurRoutine->isFunction() ||
      PinTemps)
    return false;
  VarDecl *RV = CurRoutine->getResultVar();
  auto *N = llvm::dyn_cast<NameRefExpr>(Target);
  if (!N || N->getWith() || N->getDecl() != RV || !isByRef(RV) ||
      FrameSlots.count(RV) || RV->isCaptured())
    return false;
  while (auto *P = llvm::dyn_cast<ParenExpr>(Value))
    Value = P->getInner();
  auto *C = llvm::dyn_cast<CallExpr>(Value);
  if (!C || C->isMethodCast() || C->isVarCast() || C->getCalleeValue() ||
      C->getWith())
    return false;
  auto *R = llvm::dyn_cast_or_null<RoutineDecl>(C->getDecl());
  if (!R || !R->isFunction() || R->isMethod() || R->isStatic() ||
      R->isExternal() || R->isAsync() || R->isIterator() ||
      R->getResultType() != TT)
    return false;
  VarSet Used;
  for (Expr *A : C->getArgs())
    PinAnalysis::usedBy(A, Used);
  for (VarDecl *P : R->getParams())
    PinAnalysis::usedBy(P->getDefault(), Used);
  if (Used.count(RV))
    return false;
  emitCall(R, C->getArgs(), emitAddress(Target));
  return true;
}


void CodeGenModule::visitAssignStmt(AssignStmt *S){
  bool TailMove = AtRoutineTail;
  AtRoutineTail = false;
  Expr *Target = S->getTarget(), *Value = S->getValue();
  Type *TT = Target->getType();
  // A variable of RangeLocals: the stored value's range from now on
  // (noted below), else none.
  VarDecl *RawTarget = PinAnalysis::plainAssignTarget(Target);
  VarDecl *RangeVar =
      RawTarget && RangeLocals.count(RawTarget) ? RawTarget : nullptr;
  VarDecl *RealVar =
      RawTarget && RealRangeLocals.count(RawTarget) ? RawTarget : nullptr;
  VarDecl *DynTarget =
      RawTarget && TrackableDynVars.count(RawTarget) ? RawTarget : nullptr;
  llvm::scope_exit ForgetRange([&] {
    if (RangeVar)
      setVarRange(RangeVar, {});
    if (RealVar)
      setRealFloatBound(RealVar, {});
    if (DynTarget)
      invalidateDynBase(DynTarget);
  });
  if (PropertyDecl *P = assignedProperty(Target)) {
    emitPropertyWrite(P, Target, Value);
    return;
  }
  if (auto *SS = llvm::dyn_cast<ShortStringType>(TT)) {
    llvm::Value *Dst = emitAddress(Target);
    if (Expr *More = appendedTo(Target, Value)) {
      // s := s + x: x goes to the end of s, without a temporary.
      llvm::Value *Src = emitPStr(More);
      B.CreateCall(classRuntime("__pas_str_append", B.getVoidTy(),
                                {B.getPtrTy(), B.getInt32Ty(), B.getPtrTy()}),
                   {Dst, B.getInt32(SS->getMaxLength()), Src});
      return;
    }
    emitStringAssign(Dst, SS, Value);
    return;
  }
  if (TT->isAnsiString()) {
    VarDecl *TV = nullptr;
    if (auto *N = llvm::dyn_cast<NameRefExpr>(Target); N && !N->getWith())
      TV = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
    if (TV && SliceLocals.count(TV)) {
      AnsiSliceVal Sl = emitSliceExpr(Value);
      SliceLocalSlots &Slots = SliceLocals[TV];
      B.CreateStore(Sl.Ptr, Slots.Ptr);
      B.CreateStore(Sl.Len, Slots.Len);
      return;
    }
    llvm::SmallVector<Expr *, 4> Parts;
    if (TV && ansiAppends(Value, TV, Parts)) {
      if (Parts.size() == 1) {
        // s := s + x: x goes to the end of s, in place when s is unique.
        llvm::Value *Dst = emitAddress(Target);
        if (Parts[0]->getType()->isCharLike())
          astrCall("__pas_astr_append_char", B.getVoidTy(),
                   {Dst, emitCharValue(Parts[0])});
        else
          astrCall("__pas_astr_append", B.getVoidTy(),
                   {Dst, emitAnsi(Parts[0])});
        return;
      }
      // s + a + b ...: evaluate every part before changing s, then append
      // them in order. (A bare s among the parts would read it after the
      // first append; keep the general concatenation for that.)
      bool Safe = true;
      for (Expr *P : Parts)
        if (isDirectTargetRef(P, TV)) {
          Safe = false;
          break;
        }
      if (Safe) {
        llvm::Value *Dst = emitAddress(Target);
        if (Parts.size() == 2 && (!Parts[0]->getType()->isCharLike() ||
                                  !Parts[1]->getType()->isCharLike())) {
          bool C0 = Parts[0]->getType()->isCharLike();
          bool C1 = Parts[1]->getType()->isCharLike();
          llvm::Value *V0 = C0 ? emitCharValue(Parts[0]) : emitAnsi(Parts[0]);
          llvm::Value *V1 = C1 ? emitCharValue(Parts[1]) : emitAnsi(Parts[1]);
          if (!C0 && C1)
            astrCall("__pas_astr_append_sc", B.getVoidTy(), {Dst, V0, V1});
          else if (C0 && !C1)
            astrCall("__pas_astr_append_cs", B.getVoidTy(), {Dst, V0, V1});
          else
            astrCall("__pas_astr_append2", B.getVoidTy(), {Dst, V0, V1});
          return;
        }
        llvm::SmallVector<llvm::Value *, 4> Values;
        for (Expr *P : Parts)
          Values.push_back(P->getType()->isCharLike() ? emitCharPiece(P)
                                                      : emitAnsi(P));
        llvm::Type *PtrArrTy = llvm::ArrayType::get(B.getPtrTy(), Parts.size());
        llvm::Type *LenArrTy =
            llvm::ArrayType::get(B.getInt64Ty(), Parts.size());
        llvm::Value *Ptrs = createTemp(PtrArrTy, "append.ptrs");
        llvm::Value *Lens = createTemp(LenArrTy, "append.lens");
        for (size_t I = 0; I < Parts.size(); ++I) {
          B.CreateStore(
              Values[I],
              B.CreateInBoundsGEP(PtrArrTy, Ptrs,
                                  {B.getInt64(0), B.getInt64(I)}));
          B.CreateStore(
              B.getInt64(Parts[I]->getType()->isCharLike() ? 1 : -1),
              B.CreateInBoundsGEP(LenArrTy, Lens,
                                  {B.getInt64(0), B.getInt64(I)}));
        }
        astrCall("__pas_astr_append_n", B.getVoidTy(),
                 {Dst, Ptrs, Lens, B.getInt64(Parts.size())});
        return;
      }
    }
    if (auto *Sum = llvm::dyn_cast<BinaryExpr>(Value);
        TV && Sum && Sum->getOp() == BinaryOp::Add && !Sum->getOperator() &&
        isTargetName(Sum->getRHS(), TV)) {
      // s := x + s: x goes to the front of s, in place when s is unique and
      // has spare capacity.
      llvm::Value *Dst = emitAddress(Target);
      Expr *Prefix = Sum->getLHS();
      if (Prefix->getType()->isCharLike())
        astrCall("__pas_astr_prepend_char", B.getVoidTy(),
                 {Dst, emitCharValue(Prefix)});
      else
        astrCall("__pas_astr_prepend", B.getVoidTy(), {Dst, emitAnsi(Prefix)});
      return;
    }
    emitAnsiAssign(nullptr, Target, TV, Value, TailMove);
    return;
  }
  if (TT->isDynArray()) {
    VarDecl *TV = nullptr;
    if (auto *N = llvm::dyn_cast<NameRefExpr>(Target); N && !N->getWith())
      TV = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
    emitDynAssign(nullptr, Target, TV, Value, TailMove);
    if (DynTarget) {
      Expr *VE = skipParens(Value);
      invalidateDynBase(DynTarget);
      if (llvm::isa<NilExpr>(VE)) {
        DynConstLen[DynTarget] = 0;
      } else if (auto *SC = llvm::dyn_cast<SetCtorExpr>(VE)) {
        DynConstLen[DynTarget] = static_cast<int64_t>(SC->getElements().size());
      } else if (VarDecl *SrcD = PinAnalysis::plainAssignTarget(VE)) {
        auto It = DynConstLen.find(SrcD);
        if (It != DynConstLen.end())
          DynConstLen[DynTarget] = It->second;
      }
      DynTarget = nullptr;
    }
    return;
  }
  if (TT->isStructured()) {
    if (emitResultInPlace(Target, Value, TT))
      return;
    bool Fresh = S == InitializingAssign;
    llvm::Value *Dst = emitAddress(Target);
    copyValue(Dst, emitAddress(Value), TT, Fresh);
    return;
  }
  if (llvm::isa<RoutineType>(TT)) { // procedural variable (Turbo/FPC)
    llvm::Value *Pair = emitRoutinePair(Value, TT);
    storeValue(emitAddress(Target), Pair, TT); // (a closure: counted)
    return;
  }
  if (TT->isSpan()) {
    llvm::Value *Dst = emitAddress(Target);
    SpanKeptInVar = true;
    llvm::Value *Sp = emitSpanValue(Value, TT);
    SpanKeptInVar = false;
    storeValue(Dst, Sp, TT);
    return;
  }
  llvm::Value *V = convertForAssign(visitExpr(Value), Value->getType(), TT,
                                    Value->getBeginLoc());
  if (isOwnedVar(Target)) { // frees the object it had
    llvm::Value *Slot = emitAddress(Target);
    B.CreateCall(classRuntime("__pas_owned_set", B.getVoidTy(),
                              {B.getPtrTy(), B.getPtrTy()}),
                 {Slot, V});
    return;
  }
  if (isBitPackedComponent(Target)) {
    bitStore(Target, V);
    return;
  }
  VarDecl *NewLenBase = RangeVar ? matchLengthExpr(Value) : nullptr;
  llvm::SmallVector<LengthBound, 4> InheritedBounds;
  if (RangeVar && !NewLenBase) {
    VarDecl *SrcV = nullptr;
    int64_t Off = 0;
    ValueRange StoredR = rangeOfValue(V);
    ValueRange TyR;
    if (StoredR.Known && RangeVar->getType() &&
        RangeVar->getType()->isIntegerLike() &&
        isSignedOrdinal(RangeVar->getType()) &&
        signedRange(intBits(RangeVar->getType()), TyR) &&
        StoredR.Lo >= TyR.Lo && StoredR.Hi <= TyR.Hi &&
        matchVarPlusConst(Value, SrcV, Off) && SrcV != RangeVar) {
      for (const LengthBound &B : ActiveLengthBounds) {
        int64_t NewSlack = 0;
        if (B.Idx == SrcV &&
            !__builtin_sub_overflow(B.Slack, Off, &NewSlack) &&
            NewSlack >= 0)
          InheritedBounds.push_back({RangeVar, B.Base, B.BaseIdx, NewSlack});
      }
    }
  }
  storeValue(emitAddress(Target), V, TT, !isAliasedExpr(Target));
  if (RangeVar) {
    setVarRange(RangeVar, rangeOfValue(V));
    if (NewLenBase)
      VarLengthOf[RangeVar] = NewLenBase;
    for (const LengthBound &B : InheritedBounds)
      ActiveLengthBounds.push_back(B);
    RangeVar = nullptr;
  }
  if (RealVar) {
    setRealFloatBound(RealVar, floatBoundOfValue(V));
    RealVar = nullptr;
  }
}


/// Is E an owned variable (`x: TFoo owned`) or an owned field of a class
/// (F in a method, or obj.F)?
bool CodeGenModule::isOwnedVar(Expr *E){
  // an element of an owned array field: F[i], obj.F[i, j]
  unsigned Depth = 0;
  Expr *Base = E;
  while (auto *I = llvm::dyn_cast<IndexExpr>(Base)) {
    if (I->getProperty())
      return false;
    Base = I->getBase();
    ++Depth;
  }
  FieldDecl *F = nullptr;
  if (auto *FE = llvm::dyn_cast<FieldExpr>(Base))
    F = llvm::dyn_cast_or_null<FieldDecl>(FE->getMember());
  else if (auto *N = llvm::dyn_cast<NameRefExpr>(Base)) {
    F = llvm::dyn_cast_or_null<FieldDecl>(N->getDecl());
    if (!F && Depth == 0) {
      auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
      return V && V->isOwned();
    }
  }
  if (!F || !F->isOwned())
    return false;
  Type *T = F->getType();
  for (unsigned I = 0; I < Depth && T; ++I) {
    if (auto *A = llvm::dyn_cast<ArrayType>(T))
      T = A->getElementType();
    else if (auto *D = llvm::dyn_cast<DynArrayType>(T))
      T = D->getElementType();
    else
      T = nullptr;
  }
  return T && T->isClass();
}


/// Is E an owned dynamic array field of a class (F in a method, or obj.F)?
bool CodeGenModule::isOwnedDynField(Expr *E){
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  FieldDecl *F = nullptr;
  if (auto *FE = llvm::dyn_cast<FieldExpr>(E))
    F = llvm::dyn_cast_or_null<FieldDecl>(FE->getMember());
  else if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    F = llvm::dyn_cast_or_null<FieldDecl>(N->getDecl());
  return F && F->isOwned() && llvm::isa<DynArrayType>(F->getType());
}


PropertyDecl *CodeGenModule::assignedProperty(Expr *Target){
  if (auto *N = llvm::dyn_cast<NameRefExpr>(Target))
    return llvm::dyn_cast_or_null<PropertyDecl>(N->getDecl());
  if (auto *F = llvm::dyn_cast<FieldExpr>(Target))
    return llvm::dyn_cast_or_null<PropertyDecl>(F->getMember());
  if (auto *I = llvm::dyn_cast<IndexExpr>(Target))
    return I->getProperty();
  return nullptr;
}


/// Target := Value for a property Target: stores into its field or
/// calls its write procedure.
void CodeGenModule::emitPropertyWrite(PropertyDecl *P, Expr *Target, Expr *Value){
  llvm::Value *Obj = nullptr;
  Type *C = nullptr;
  if (P->isClassProperty()) { // a class variable or a static method
    if (auto *R = llvm::dyn_cast<RoutineDecl>(P->getWrite())) {
      auto *I = llvm::dyn_cast<IndexExpr>(Target);
      emitCall(R, accessorArgs(P, I ? I->getPropertyArgs()
                                    : llvm::ArrayRef<Expr *>(),
                               Value));
      return;
    }
    storeProperty(P, Globals[llvm::cast<VarDecl>(P->getWrite())], Value);
    return;
  }
  if (auto *I = llvm::dyn_cast<IndexExpr>(Target)) {
    Obj = propertyObject(I, C);
  } else if (auto *N = llvm::dyn_cast<NameRefExpr>(Target)) {
    Obj = withBase(N->getWith());
    C = N->getWith()->Record->getType();
  } else {
    auto *F = llvm::cast<FieldExpr>(Target);
    if (F->getBase()->getType()->isInterface()) { // its setter
      auto *R = llvm::cast<RoutineDecl>(P->getWrite());
      emitInterfaceCall(R, F->getBase(), F->getField().Loc,
                        accessorArgs(P, {}, Value));
      return;
    }
    Obj = memberObject(F->getBase());
    C = F->getBase()->getType();
  }
  if (auto *R = llvm::dyn_cast<RoutineDecl>(P->getWrite())) {
    auto *I = llvm::dyn_cast<IndexExpr>(Target);
    emitMethodCall(R, Obj,
                   accessorArgs(P, I ? I->getPropertyArgs()
                                     : llvm::ArrayRef<Expr *>(),
                                Value),
                   /*Inherited=*/false, Target->getBeginLoc());
    return;
  }
  storeProperty(P, fieldAddress(Obj, C, llvm::cast<FieldDecl>(P->getWrite())),
                Value);
}


/// Value stored at Addr, property P's field or class variable.
void CodeGenModule::storeProperty(PropertyDecl *P, llvm::Value *Addr, Expr *Value){
  storeExpr(Addr, P->getType(), Value);
}


/// (a, b): its hidden variable, each element assigned its value.
llvm::Value *CodeGenModule::emitTuple(TupleExpr *E){
  auto *R = llvm::cast<RecordType>(E->getType());
  llvm::Value *Addr = varAddress(E->getTemp());
  for (size_t I = 0; I < E->getElements().size(); ++I) {
    FieldDecl *F = R->getAllFields()[I];
    storeExpr(fieldAddress(Addr, R, F), F->getType(), E->getElements()[I]);
  }
  return Addr;
}


/// e with (f: v; ...): the record e is copied into the hidden variable first,
/// then the fields are set from the values in order. (The values see e's
/// variable as it was, and nothing aliases the copy.)
llvm::Value *CodeGenModule::visitWithCopyExpr(WithCopyExpr *E){
  auto *R = llvm::cast<RecordType>(E->getType());
  llvm::Value *Addr = varAddress(E->getTemp());
  copyValue(Addr, emitAddress(E->getBase()), R);
  for (size_t I = 0; I < E->getElements().size(); ++I) {
    FieldDecl *F = E->getFields()[I];
    storeExpr(fieldAddress(Addr, R, F), F->getType(),
              E->getElements()[I]->Value);
  }
  return Addr;
}


void CodeGenModule::visitDestructureStmt(DestructureStmt *S){
  if (S->getInit())
    visitStmt(S->getInit());
  else if (!S->getAssigns().empty())
    emitAddress(S->getValue());
  llvm::ArrayRef<VarDecl *> Vars = S->getVars();
  for (size_t I = 0; I < S->getAssigns().size(); ++I) {
    AssignStmt *Saved = InitializingAssign;
    if (I < Vars.size() && Vars[I]->hasBlockLifetime())
      InitializingAssign = S->getAssigns()[I];
    visitStmt(S->getAssigns()[I]);
    InitializingAssign = Saved;
  }
}


/// Value, assignable to type T, stored at Addr (a variable of type T).
void CodeGenModule::storeExpr(llvm::Value *Addr, Type *T, Expr *Value){
  if (auto *SS = llvm::dyn_cast<ShortStringType>(T)) {
    emitStringAssign(Addr, SS, Value);
    return;
  }
  if (T->isAnsiString()) {
    storeValue(Addr, emitAnsi(Value), T);
    return;
  }
  if (T->isStructured()) {
    copyValue(Addr, emitAddress(Value), T);
    return;
  }
  if (llvm::isa<RoutineType>(T)) {
    storeValue(Addr, emitRoutinePair(Value, T), T); // (a closure: counted)
    return;
  }
  if (T->isSpan()) {
    SpanKeptInVar = true;
    llvm::Value *Sp = emitSpanValue(Value, T);
    SpanKeptInVar = false;
    storeValue(Addr, Sp, T);
    return;
  }
  storeValue(Addr,
             convertForAssign(visitExpr(Value), Value->getType(), T,
                              Value->getBeginLoc()),
             T);
}


/// The x86-64 calling convention of a routine marked ms_abi_default or
/// sysv_abi_default.
static llvm::CallingConv::ID asmConvention(AsmBlock::ABIKind K) {
  return K == AsmBlock::MicrosoftABI ? llvm::CallingConv::Win64
                                     : llvm::CallingConv::X86_64_SysV;
}


/// 32-bit x86: does R have Delphi's and Free Pascal's calling convention
/// `register`, which is the one of a routine that says nothing?
static bool usesRegisters(const RoutineDecl *R) {
  return !R->isCDecl() && R->getCallConv() == CallConv::Default;
}


/// 32-bit x86: the order in which LLVM gets the parameters of a function with
/// the convention `register`: first the InRegs ones that are in eax, edx and ecx, then those that the caller pushes from left
/// to right, which is C's order the other way round.
static llvm::SmallVector<unsigned, 8>
registerOrder(llvm::ArrayRef<llvm::Type *> Params, unsigned &InRegs) {
  llvm::SmallVector<unsigned, 8> Order, Stack;
  for (unsigned I = 0; I < Params.size(); ++I) {
    llvm::Type *T = Params[I];
    if (Order.size() < 3 && (T->isPointerTy() || (T->isIntegerTy() &&
                                                  T->getIntegerBitWidth() <= 32)))
      Order.push_back(I);
    else
      Stack.push_back(I);
  }
  InRegs = Order.size();
  Order.append(Stack.rbegin(), Stack.rend());
  return Order;
}


/// What an asm block calls for a routine whose calling convention is not the
/// one p3 calls it by: a function that has it, and calls the routine as p3
/// does.
llvm::Function *CodeGenModule::asmEntry(RoutineDecl *R){
  llvm::Function *&F = AsmEntries[R];
  if (F)
    return F;
  llvm::Function *Of = Functions[R];
  llvm::FunctionType *Ty = Of->getFunctionType();
  bool X32 = llvm::Triple(M.getTargetTriple()).getArch() == llvm::Triple::x86;
  llvm::SmallVector<unsigned, 8> Order;
  unsigned InRegs = 0;
  if (X32 && usesRegisters(R)) {
    Order = registerOrder(Ty->params(), InRegs);
    llvm::SmallVector<llvm::Type *, 8> Params;
    for (unsigned I : Order)
      Params.push_back(Ty->getParamType(I));
    Ty = llvm::FunctionType::get(Ty->getReturnType(), Params, false);
  } else {
    for (unsigned I = 0; I < Ty->getNumParams(); ++I)
      Order.push_back(I);
  }
  F = llvm::Function::Create(Ty, llvm::Function::InternalLinkage,
                             "abi." + Of->getName(), M);
  F->setCallingConv(X32 ? llvm::CallingConv::X86_StdCall
                        : asmConvention(R->getAsmABI()));
  llvm::IRBuilder<> FB(llvm::BasicBlock::Create(M.getContext(), "entry", F));
  llvm::SmallVector<llvm::Value *, 8> Args(Order.size());
  for (llvm::Argument &A : F->args()) {
    A.setName("a");
    Args[Order[A.getArgNo()]] = &A;
    if (A.getArgNo() < InRegs)
      A.addAttr(llvm::Attribute::InReg);
  }
  llvm::CallInst *Call = FB.CreateCall(Of, Args);
  if (F->getReturnType()->isVoidTy())
    FB.CreateRetVoid();
  else
    FB.CreateRet(Call);
  return F;
}


/// A global variable of 16 bytes or more that asm names is aligned for the
/// instructions that need it (movaps); p3's own do not.
void CodeGenModule::alignForAsm(llvm::Value *P){
  auto *G = llvm::dyn_cast<llvm::GlobalVariable>(P);
  if (G && G->hasInitializer() && !G->getAlign() &&
      M.getDataLayout().getTypeAllocSize(G->getValueType()) >= 16)
    G->setAlignment(llvm::Align(16));
}


/// A routine or a global variable that an asm block names by its symbol.
llvm::Constant *CodeGenModule::asmSymbol(Expr *Arg){
  llvm::GlobalValue *G;
  if (auto *At = llvm::dyn_cast<AddrOfExpr>(Arg)) {
    auto *N = llvm::cast<NameRefExpr>(At->getOperand());
    auto *R = llvm::cast<RoutineDecl>(N->getDecl());
    G = Functions[R];
    llvm::Triple T(M.getTargetTriple());
    bool Win = T.isOSWindows();
    if (T.isX86_64() && R->getAsmABI() != AsmBlock::PlatformABI &&
        (R->getAsmABI() == AsmBlock::MicrosoftABI) != Win)
      return asmEntry(R);
    if (T.getArch() == llvm::Triple::x86 && !R->isCDecl())
      return asmEntry(R);
  } else {
    G = llvm::cast<llvm::GlobalValue>(emitAddress(Arg));
    alignForAsm(G);
  }
  // (one of another unit: it is linked into the same file)
  G->setDSOLocal(true);
  return G;
}


/// function F(...): T; assembler; asm ... end: F calls a function of LLVM
/// that has the text and nothing else (`naked`), by the platform's calling
/// convention, which is what the text is written for: Self, the parameters
/// and the result go as C has them, with nothing of p3's own.
void CodeGenModule::emitAsmRoutine(ProcCallStmt *S){
  const AsmBlock &A = *S->getAsm();
  llvm::LLVMContext &C = M.getContext();
  AsmUse Use{};
  llvm::SmallVector<llvm::Value *, 8> Args, Symbols;
  llvm::SmallVector<llvm::Type *, 8> Params;
  llvm::SmallVector<llvm::Attribute::AttrKind, 8> Extend;
  llvm::Value *Result = nullptr;
  llvm::Type *RetTy = B.getVoidTy();
  llvm::Triple Triple(M.getTargetTriple());
  bool X32 = Triple.getArch() == llvm::Triple::x86;
  // A part of a register: the text may use 32 bits of it. (LLVM does not
  // extend one that is marked signext or zeroext for Win64. It does for
  // ARM64, where it must not be made larger: macOS packs those on the stack.)
  auto Widen = [&](Type *T, llvm::Value *V) -> llvm::Value * {
    Extend.push_back(llvm::Attribute::None);
    llvm::Type *Ty = V->getType();
    if (!Ty->isIntegerTy() || Ty->getIntegerBitWidth() >= 32)
      return V;
    auto *I = llvm::dyn_cast<IntegerType>(T->getBase());
    bool Signed = I && I->isSigned();
    if (!Triple.isX86()) {
      Extend.back() = Signed ? llvm::Attribute::SExt : llvm::Attribute::ZExt;
      return V;
    }
    return B.CreateIntCast(V, B.getInt32Ty(), Signed);
  };
  std::string Constraints;
  for (auto [Arg, Kind] : llvm::zip_equal(S->getArgs(), A.Operands)) {
    Type *T = Arg->getType();
    switch (Kind) {
    case AsmBlock::Address:
      Args.push_back(emitAddress(Arg));
      Extend.push_back(llvm::Attribute::None);
      break;
    case AsmBlock::Result:
      RetTy = memType(T);
      Result = emitAddress(Arg);
      continue;
    case AsmBlock::Symbol:
    case AsmBlock::Routine:
      Symbols.push_back(asmSymbol(Arg));
      Use.Operands.push_back(nullptr);
      Constraints += "i,";
      continue;
    default:
      Args.push_back(Widen(T, B.CreateLoad(memType(T), emitAddress(Arg))));
    }
    Params.push_back(Args.back()->getType());
  }
  Constraints += A.Clobbers.drop_front();
  unsigned InRegs = 0;
  if (X32 && usesRegisters(CurRoutine)) {
    llvm::SmallVector<llvm::Value *, 8> Ordered;
    for (unsigned I : registerOrder(Params, InRegs))
      Ordered.push_back(Args[I]);
    for (unsigned I = 0; I < Args.size(); ++I)
      Params[I] = (Args[I] = Ordered[I])->getType();
  }

  auto *F = llvm::Function::Create(
      llvm::FunctionType::get(RetTy, Params, false),
      llvm::Function::InternalLinkage, "asm." + CurFn->getName(), M);
  AsmRoutines.push_back({CurRoutine, F});
  for (llvm::Argument &X : F->args())
    X.setName("a");
  F->addFnAttr(llvm::Attribute::Naked);
  F->addFnAttr(llvm::Attribute::NoInline);
  llvm::CallInst *Call = B.CreateCall(F, Args);
  for (unsigned I = 0; I < Args.size(); ++I)
    if (llvm::Attribute::AttrKind K =
            I < InRegs ? llvm::Attribute::InReg : Extend[I];
        K != llvm::Attribute::None) {
      F->addParamAttr(I, K);
      Call->addParamAttr(I, K);
    }
  if (X32 ? !CurRoutine->isCDecl()
          : Triple.isX86_64() && A.ABI != AsmBlock::PlatformABI) {
    F->setCallingConv(X32 ? llvm::CallingConv::X86_StdCall
                          : asmConvention(A.ABI));
    Call->setCallingConv(F->getCallingConv());
  }
  if (Result)
    B.CreateStore(Call, Result);

  llvm::IRBuilder<> FB(llvm::BasicBlock::Create(C, "entry", F));
  llvm::SmallVector<llvm::Type *, 8> Types(Symbols.size(), B.getPtrTy());
  Use.Text = llvm::InlineAsm::get(
      llvm::FunctionType::get(B.getVoidTy(), Types, false), A.Template,
      Constraints, /*hasSideEffects=*/true, /*isAlignStack=*/false,
      A.Intel ? llvm::InlineAsm::AD_Intel : llvm::InlineAsm::AD_ATT);
  FB.CreateCall(Use.Text, Symbols);
  FB.CreateUnreachable();
  if (CGOpts.AsmUses) {
    Use.Fn = F;
    Use.Loc = S->getBeginLoc();
    Use.Lines = A.Lines;
    CGOpts.AsmUses->push_back(std::move(Use));
  }
}


/// asm ... end: LLVM inline assembly, whose operands are places in memory.
void CodeGenModule::emitAsm(ProcCallStmt *S){
  const AsmBlock &A = *S->getAsm();
  if (A.Whole)
    return emitAsmRoutine(S);
  AsmUse Use{};
  llvm::SmallVector<llvm::Value *, 8> Ptrs;
  std::string Constraints;
  llvm::SmallVector<llvm::Type *, 8> Types;
  for (auto [Arg, Kind] : llvm::zip_equal(S->getArgs(), A.Operands)) {
    if (Kind == AsmBlock::Routine || Kind == AsmBlock::Symbol) {
      Ptrs.push_back(asmSymbol(Arg));
      Use.Operands.push_back(nullptr);
      Constraints += "i,";
      continue;
    }
    llvm::Value *P = emitAddress(Arg);
    alignForAsm(P);
    llvm::Type *T = Kind == AsmBlock::Address ? B.getPtrTy()
                                              : memType(Arg->getType());
    if (Kind == AsmBlock::Address || Kind == AsmBlock::Copy) {
      // its address, or a copy of its value
      llvm::Value *Temp = createTemp(T, "asm");
      B.CreateStore(Kind == AsmBlock::Address ? P : B.CreateLoad(T, P), Temp);
      P = Temp;
    }
    Ptrs.push_back(P);
    Use.Operands.push_back(T);
    Constraints += "*m,";
  }
  Constraints += A.Clobbers.drop_front(); // (they start with a comma)
  Types.assign(Ptrs.size(), B.getPtrTy());
  Use.Text = llvm::InlineAsm::get(
      llvm::FunctionType::get(B.getVoidTy(), Types, false), A.Template,
      Constraints, /*hasSideEffects=*/true,
      /*isAlignStack=*/llvm::is_contained(A.Operands, AsmBlock::Routine),
      A.Intel ? llvm::InlineAsm::AD_Intel : llvm::InlineAsm::AD_ATT);
  llvm::CallInst *Call = B.CreateCall(Use.Text, Ptrs);
  for (size_t I = 0; I < Ptrs.size(); ++I)
    if (Use.Operands[I])
      Call->addParamAttr(I, llvm::Attribute::get(M.getContext(),
                                                 llvm::Attribute::ElementType,
                                                 Use.Operands[I]));
  // The operands are found from the frame pointer, not the stack pointer,
  // which a push in the block moves; and a push must not write over the
  // variables of a routine that has them below the stack pointer. LLVM
  // would not carry this over to a caller it expands the routine in.
  CurFn->addFnAttr("frame-pointer", "all");
  CurFn->addFnAttr(llvm::Attribute::NoRedZone);
  CurFn->addFnAttr(llvm::Attribute::NoInline);
  if (CGOpts.AsmUses) {
    Use.Fn = CurFn;
    Use.Loc = S->getBeginLoc();
    Use.Lines = A.Lines;
    CGOpts.AsmUses->push_back(std::move(Use));
  }
}


void CodeGenModule::visitProcCallStmt(ProcCallStmt *S){
  if (S->getAsm())
    return emitAsm(S);
  if (Expr *V = S->getCalleeValue()) { // a procedural field or property
    emitCallThrough(visitExpr(V), llvm::cast<RoutineType>(V->getType()),
                    S->getArgs(), S->getBeginLoc());
    return;
  }
  if (auto *R = llvm::dyn_cast<RoutineDecl>(S->getDecl())) {
    if (R->isStatic()) // a record's static method
      emitCall(R, S->getArgs());
    else if (R->isMethod()) // through Self or a with statement's object
      emitMethodCall(R, withBase(S->getWith()), S->getArgs(),
                     /*Inherited=*/false, S->getBeginLoc(),
                     withIsClass(S->getWith()));
    else
      emitCall(R, S->getArgs());
    return;
  }
  if (auto *V = llvm::dyn_cast<VarDecl>(S->getDecl())) {
    emitIndirectCall(V, S->getArgs());
    return;
  }
  auto *BD = llvm::cast<BuiltinDecl>(S->getDecl());
  if (BD->getBuiltinKind() == BuiltinKind::Wait) { // Wait(t);
    emitAwait(visitExpr(S->getArgs()[0]),
              llvm::cast<TaskType>(S->getArgs()[0]->getType()));
    return;
  }
  switch (BD->getBuiltinKind()) {
  case BuiltinKind::Write:
  case BuiltinKind::Writeln:
    emitWrite(S, BD->getBuiltinKind() == BuiltinKind::Writeln);
    return;
  case BuiltinKind::Read:
  case BuiltinKind::Readln:
    emitRead(S, BD->getBuiltinKind() == BuiltinKind::Readln);
    return;
  case BuiltinKind::Reset: case BuiltinKind::Rewrite: {
    // An untyped file's: with its record size (128 if not given).
    auto *FT = llvm::cast<FileType>(S->getArgs()[0]->getType());
    if (!FT->isUntyped())
      goto plain_file_proc;
    llvm::Value *File = loadFile(emitAddress(S->getArgs()[0]));
    llvm::Value *Size = S->getArgs().size() == 2
                            ? toI64(visitExpr(S->getArgs()[1]),
                                    S->getArgs()[1]->getType())
                            : B.getInt64(128);
    B.CreateCall(fileRuntime(BD->getBuiltinKind() == BuiltinKind::Reset
                                 ? "__pas_reset_size"
                                 : "__pas_rewrite_size",
                             B.getVoidTy(), {B.getPtrTy(), B.getInt64Ty()}),
                 {File, Size});
    return;
  }
  case BuiltinKind::Close: case BuiltinKind::CloseFile:
    B.CreateCall(fileRuntime("__pas_close", B.getVoidTy(), {B.getPtrTy()}),
                 {loadFile(emitAddress(S->getArgs()[0]))});
    return;
  case BuiltinKind::Flush:
    B.CreateCall(fileRuntime("__pas_flush", B.getVoidTy(), {B.getPtrTy()}),
                 {loadFile(emitAddress(S->getArgs()[0]))});
    return;
  case BuiltinKind::Assign: case BuiltinKind::AssignFile: {
    llvm::Value *File = loadFile(emitAddress(S->getArgs()[0]));
    llvm::Value *Name = emitAnsi(S->getArgs()[1]);
    B.CreateCall(fileRuntime("__pas_assign", B.getVoidTy(),
                             {B.getPtrTy(), B.getPtrTy()}),
                 {File, Name});
    return;
  }
  case BuiltinKind::BlockRead: case BuiltinKind::BlockWrite: {
    auto Args = S->getArgs();
    bool Read = BD->getBuiltinKind() == BuiltinKind::BlockRead;
    llvm::Value *File = loadFile(emitAddress(Args[0]));
    llvm::Value *Buf = emitAddress(Args[1]);
    llvm::Value *Count = toI64(visitExpr(Args[2]), Args[2]->getType());
    llvm::Value *Done = B.CreateCall(
        fileRuntime(Read ? "__pas_blockread" : "__pas_blockwrite",
                    B.getInt64Ty(),
                    {B.getPtrTy(), B.getPtrTy(), B.getInt64Ty(),
                     B.getInt32Ty()}),
        {File, Buf, Count, B.getInt32(Args.size() == 3)});
    if (Args.size() == 4) // the records done
      storeScalar(emitAddress(Args[3]),
                  B.CreateSExtOrTrunc(Done, regType(Args[3]->getType())),
                  Args[3]->getType(), !isAliasedExpr(Args[3]));
    return;
  }
  case BuiltinKind::Seek: {
    llvm::Value *File = loadFile(emitAddress(S->getArgs()[0]));
    llvm::Value *N = toI64(visitExpr(S->getArgs()[1]), S->getArgs()[1]->getType());
    B.CreateCall(fileRuntime("__pas_seek", B.getVoidTy(),
                             {B.getPtrTy(), B.getInt64Ty()}),
                 {File, N});
    return;
  }
  case BuiltinKind::Get: case BuiltinKind::Put: case BuiltinKind::Page:
  plain_file_proc: {
    llvm::FunctionCallee Fn;
    switch (BD->getBuiltinKind()) {
    case BuiltinKind::Reset:   Fn = RT.Reset; break;
    case BuiltinKind::Rewrite: Fn = RT.Rewrite; break;
    case BuiltinKind::Get:     Fn = RT.Get; break;
    case BuiltinKind::Put:     Fn = RT.Put; break;
    default:                   Fn = RT.Page; break;
    }
    llvm::Value *File = S->getArgs().empty()
                            ? outputFile()
                            : loadFile(emitAddress(S->getArgs()[0]));
    B.CreateCall(Fn, {File});
    return;
  }
  case BuiltinKind::Pack:
  case BuiltinKind::Unpack:
    emitPackUnpack(S, BD->getBuiltinKind() == BuiltinKind::Pack);
    return;
  case BuiltinKind::Break:
  case BuiltinKind::Continue:
  case BuiltinKind::Exit: {
    if (!S->getArgs().empty()) { // exit(value): set the result first
      VarDecl *Result = CurRoutine->getResultVar();
      Expr *Value = S->getArgs()[0];
      Type *RT = Result->getType();
      llvm::Value *Addr = varAddress(Result);
      if (auto *SS = llvm::dyn_cast<ShortStringType>(RT))
        emitStringAssign(Addr, SS, Value);
      else if (RT->isAnsiString()) {
        bool TailMove = CurRoutine && CurRoutine->isFunction() &&
                        !CurRoutine->isAsync() && !CurRoutine->isIterator() &&
                        Cleanups.empty() &&
                        !hasNonLocalLabels(*CurRoutine->getBody());
        emitAnsiAssign(Addr, nullptr, Result, Value, TailMove);
      } else if (RT->isDynArray()) {
        bool TailMove = CurRoutine && CurRoutine->isFunction() &&
                        !CurRoutine->isAsync() && !CurRoutine->isIterator() &&
                        Cleanups.empty() &&
                        !hasNonLocalLabels(*CurRoutine->getBody());
        emitDynAssign(Addr, nullptr, Result, Value, TailMove);
      } else if (isMethodPointerType(RT) || RT->isClosureType())
        storeValue(Addr, emitRoutinePair(Value, RT), RT);
      else if (RT->isStructured())
        copyValue(Addr, emitAddress(Value), RT);
      else
        storeValue(Addr,
                   convertForAssign(visitExpr(Value), Value->getType(), RT,
                                    Value->getBeginLoc()),
                   RT);
    }
    if (BD->getBuiltinKind() == BuiltinKind::Exit)
      emitJump(ExitBlock, 0);
    else if (BD->getBuiltinKind() == BuiltinKind::Continue)
      emitJump(Loops.back().Continue, Loops.back().Cleanups);
    else
      emitJump(Loops.back().Break, Loops.back().Cleanups);
    B.SetInsertPoint(newBlock("after.jump")); // unreachable code follows
    return;
  }
  case BuiltinKind::SetLength: {
    auto A = S->getArgs();
    llvm::Value *Addr = emitAddress(A[0]);
    if (auto *DA = llvm::dyn_cast<DynArrayType>(A[0]->getType())) {
      llvm::SmallVector<llvm::Value *, 2> Ns;
      for (Expr *N : A.drop_front())
        Ns.push_back(toI64(visitExpr(N), N->getType()));
      if (isOwnedDynField(A[0]) && Ns.size() == 1) // frees the elements that go
        B.CreateCall(classRuntime("__pas_owned_trim", B.getVoidTy(),
                                  {B.getPtrTy(), B.getInt64Ty()}),
                     {Addr, Ns[0]});
      emitDynSetLength(Addr, DA, Ns);
      refreshDynCopy(PinAnalysis::plainAssignTarget(A[0]));
      if (VarDecl *DynV = PinAnalysis::plainAssignTarget(A[0]);
          DynV && TrackableDynVars.count(DynV)) {
        invalidateDynBase(DynV);
        int64_t C = 0;
        if (A.size() == 2 && constInt(A[1], C) && C >= 0)
          DynConstLen[DynV] = C;
        for (const DynGrowRule &G : ActiveDynGrows)
          if (G.ResizeStmt == S && G.DynVar == DynV) {
            ActiveLengthBounds.push_back({G.ForVar, DynV, nullptr, 1});
            break;
          }
      }
      return;
    }
    auto *Short = llvm::dyn_cast<ShortStringType>(A[0]->getType());
    llvm::Value *N = emitStringCount(A[1], Short ? Short->getMaxLength() : INT32_MAX);
    if (!Short)
      astrCall("__pas_astr_setlength", B.getVoidTy(), {Addr, N});
    else
      astrCall("__pas_str_setlength", B.getVoidTy(),
               {Addr, B.getInt32(Short->getMaxLength()), N});
    return;
  }
  case BuiltinKind::Delete: {
    auto A = S->getArgs();
    if (A[0]->getType()->isAnsiString()) {
      llvm::Value *Addr = emitAddress(A[0]);
      llvm::Value *Index = emitI32(A[1]);
      llvm::Value *Count = emitI32(A[2]);
      astrCall("__pas_astr_delete", B.getVoidTy(), {Addr, Index, Count});
      return;
    }
    B.CreateCall(RT.StrDelete, {emitAddress(A[0]), emitI32(A[1]), emitI32(A[2])});
    return;
  }
  case BuiltinKind::Insert: {
    auto A = S->getArgs();
    if (A[1]->getType()->isAnsiString()) {
      llvm::Value *Src = emitAnsi(A[0]);
      llvm::Value *Addr = emitAddress(A[1]);
      llvm::Value *Index = emitI32(A[2]);
      astrCall("__pas_astr_insert", B.getVoidTy(), {Src, Addr, Index});
      return;
    }
    auto *SS = llvm::cast<ShortStringType>(A[1]->getType());
    B.CreateCall(RT.StrInsert, {emitPStr(A[0]), emitAddress(A[1]),
                                B.getInt32(SS->getMaxLength()), emitI32(A[2])});
    return;
  }
  case BuiltinKind::Inc:
  case BuiltinKind::Dec: {
    Expr *Var = S->getArgs()[0];
    Type *T = Var->getType();
    bool AllowTBAA = !isAliasedExpr(Var);
    llvm::Value *Addr = emitAddress(Var);
    llvm::Value *Old = loadScalar(Addr, T, "", AllowTBAA);
    llvm::Value *Step =
        S->getArgs().size() == 2
            ? toI64(visitExpr(S->getArgs()[1]), S->getArgs()[1]->getType())
            : B.getInt64(1);
    bool IsInc = BD->getBuiltinKind() == BuiltinKind::Inc;
    SourceLocation L = S->getBeginLoc();
    if (auto *PT = llvm::dyn_cast<PointerType>(T)) { // by n of its pointee
      llvm::Value *Delta = IsInc ? Step : B.CreateNeg(Step);
      if (pointerMathChecked(L))
        emitPointerAddCheck(PT, Old, Delta, L);
      llvm::StoreInst *PS =
          B.CreateStore(B.CreateGEP(pointeeMemType(PT), Old, Delta), Addr);
      if (AllowTBAA)
        if (llvm::MDNode *Tag = tbaaTagFor(T))
          PS->setMetadata(llvm::LLVMContext::MD_tbaa, Tag);
      return;
    }
    if (T->isIntegerLike() && intBits(T) == 64) { // no wider type to check in
      // (qword: unsigned)
      llvm::Value *New = emitCheckedArith(IsInc ? BinaryOp::Add : BinaryOp::Sub,
                                          isSignedOrdinal(T), Old, Step, L,
                                          S->getCallee().Name);
      emitRangeCheck(New, T->getBase(), T, L);
      storeScalar(Addr, New, T, AllowTBAA);
      return;
    }
    // Compute in i64 so the range check sees the true result.
    llvm::Value *Old64 = toI64(Old, T);
    llvm::Value *Delta = IsInc ? Step : B.CreateNeg(Step);
    llvm::Value *Wide = B.CreateAdd(Old64, Delta);
    if (T->isIntegerLike()
            ? overflowChecks(L) ||
                  (rangeChecks(L) && !(wraps(L) && llvm::isa<IntegerType>(T)))
            : rangeChecks(L)) {
      OrdinalBounds Bd = getOrdinalBounds(T);
      if (T->isIntegerLike())
        emitOverflowCheck(outsideRange(Wide, Bd.Lo, Bd.Hi),
                          "integer overflow in '" + S->getCallee().Name.str() + "'",
                          L);
      else
        emitRuntimeCheck(outsideRange(Wide, Bd.Lo, Bd.Hi), "value out of range", L);
    }
    storeScalar(Addr, B.CreateTrunc(Wide, regType(T)), T, AllowTBAA);
    return;
  }
  case BuiltinKind::GetMem: {
    auto A = S->getArgs();
    llvm::Value *Mem =
        B.CreateCall(allocFn(S->getBeginLoc()),
                     {toI64(visitExpr(A[1]), A[1]->getType())});
    B.CreateStore(Mem, emitAddress(A[0]));
    return;
  }
  case BuiltinKind::FreeMem:
    B.CreateCall(RT.FreeMem, {visitExpr(S->getArgs()[0])});
    return;
  case BuiltinKind::ReallocMem: {
    auto A = S->getArgs();
    llvm::Value *Addr = emitAddress(A[0]);
    llvm::Value *Size = toI64(visitExpr(A[1]), A[1]->getType());
    llvm::Value *Old = B.CreateLoad(B.getPtrTy(), Addr);
    B.CreateStore(
        B.CreateCall(allocFn(S->getBeginLoc(), /*Realloc=*/true), {Old, Size}),
        Addr);
    return;
  }
  case BuiltinKind::FillChar:
  case BuiltinKind::Move: {
    // A negative count does nothing.
    auto A = S->getArgs();
    bool IsFill = BD->getBuiltinKind() == BuiltinKind::FillChar;
    llvm::Value *Dst = emitAddress(A[IsFill ? 0 : 1]);
    Expr *CountE = A[IsFill ? 1 : 2];
    llvm::Value *Count = toI64(visitExpr(CountE), CountE->getType());
    Count = B.CreateSelect(B.CreateICmpSLT(Count, B.getInt64(0)),
                           B.getInt64(0), Count);
    if (IsFill) {
      llvm::Value *V = B.CreateTrunc(toI64(visitExpr(A[2]), A[2]->getType()),
                                     B.getInt8Ty());
      B.CreateMemSet(Dst, V, Count, llvm::MaybeAlign(1));
    } else {
      B.CreateMemMove(Dst, llvm::MaybeAlign(1), emitAddress(A[0]),
                      llvm::MaybeAlign(1), Count);
    }
    return;
  }
  case BuiltinKind::TileZero: // all of ZA
    B.CreateIntrinsic(llvm::Intrinsic::aarch64_sme_zero, {}, {B.getInt32(255)});
    return;
  case BuiltinKind::TileMopa: // tile += the outer product of two vectors
  case BuiltinKind::TileMops: {
    auto A = S->getArgs();
    auto *VT = llvm::cast<VectorType>(A[3]->getType());
    llvm::Type *Pred = llvm::VectorType::get(B.getInt1Ty(), lanesOf(VT));
    llvm::Value *Tile = B.getInt32(static_cast<uint32_t>(
        llvm::cast<llvm::ConstantInt>(visitExpr(A[0]))->getSExtValue()));
    llvm::Value *PA = B.CreateTrunc(visitExpr(A[1]), Pred, "lanes");
    llvm::Value *PB = B.CreateTrunc(visitExpr(A[2]), Pred, "lanes");
    llvm::Value *X = visitExpr(A[3]), *Y = visitExpr(A[4]);
    B.CreateIntrinsic(BD->getBuiltinKind() == BuiltinKind::TileMopa
                          ? llvm::Intrinsic::aarch64_sme_mopa
                          : llvm::Intrinsic::aarch64_sme_mops,
                      {X->getType()}, {Tile, PA, PB, X, Y});
    return;
  }
  case BuiltinKind::TileLoadRow: // row k of tile t, from and to memory
  case BuiltinKind::TileStoreRow: {
    auto A = S->getArgs();
    auto *MT = llvm::cast<VectorType>(A[2]->getType());
    bool Load = BD->getBuiltinKind() == BuiltinKind::TileLoadRow;
    llvm::Intrinsic::ID Id;
    switch (16 / MT->getCount()) { // the bytes of a lane
    case 1: Id = Load ? llvm::Intrinsic::aarch64_sme_ld1b_horiz
                      : llvm::Intrinsic::aarch64_sme_st1b_horiz; break;
    case 2: Id = Load ? llvm::Intrinsic::aarch64_sme_ld1h_horiz
                      : llvm::Intrinsic::aarch64_sme_st1h_horiz; break;
    case 4: Id = Load ? llvm::Intrinsic::aarch64_sme_ld1w_horiz
                      : llvm::Intrinsic::aarch64_sme_st1w_horiz; break;
    default: Id = Load ? llvm::Intrinsic::aarch64_sme_ld1d_horiz
                       : llvm::Intrinsic::aarch64_sme_st1d_horiz; break;
    }
    llvm::Value *Tile = B.getInt32(static_cast<uint32_t>(
        llvm::cast<llvm::ConstantInt>(visitExpr(A[0]))->getSExtValue()));
    llvm::Value *Row = B.CreateTrunc(toI64(visitExpr(A[1]), A[1]->getType()),
                                     B.getInt32Ty(), "row");
    llvm::Value *M = B.CreateTrunc(
        visitExpr(A[2]), llvm::VectorType::get(B.getInt1Ty(), lanesOf(MT)),
        "lanes");
    llvm::Value *P = visitExpr(A[3]);
    B.CreateIntrinsic(Id, {B.getPtrTy()}, {M, P, Tile, Row});
    return;
  }
  case BuiltinKind::VectorStore: { // at any address (alignment 1)
    auto A = S->getArgs();
    if (A.size() == 2) {
      llvm::Value *P = visitExpr(A[0]);
      B.CreateAlignedStore(visitExpr(A[1]), P, llvm::MaybeAlign(1));
      return;
    }
    if (A.size() == 3 && A[1]->getType()->isVector()) { // (address, vector, mask)
      auto *VT = llvm::cast<VectorType>(A[1]->getType());
      llvm::Value *P = visitExpr(A[0]);
      llvm::Value *V = visitExpr(A[1]);
      llvm::Value *M = B.CreateTrunc(
          visitExpr(A[2]), llvm::VectorType::get(B.getInt1Ty(), lanesOf(VT)),
          "lanes");
      B.CreateMaskedStore(V, P, llvm::Align(1), M);
      return;
    }
    llvm::Value *BasePtr = nullptr, *BaseLen = nullptr;
    int64_t BaseLow = 0;
    Type *ElemTy = nullptr;
    spanContainerParts(A[0], BasePtr, BaseLen, BaseLow, ElemTy,
                       /*NeedUniqueAnsi=*/true);
    llvm::Value *Off = toI64(visitExpr(A[1]), A[1]->getType());
    llvm::Value *Rel = BaseLow == 0 ? Off : B.CreateSub(Off, B.getInt64(BaseLow));
    llvm::Value *Vec = visitExpr(A[2]);
    auto *VT = llvm::cast<VectorType>(A[2]->getType());
    uint64_t VecBytes = static_cast<uint64_t>(VT->getCount()) *
                        sizeOf(VT->getElementType());
    llvm::Type *ElMemTy = ElemTy ? memType(ElemTy) : B.getInt8Ty();
    uint64_t ElemBytes = ElemTy ? sizeOf(ElemTy) : 1;
    uint64_t NeedElems = ElemBytes > 0 ? VecBytes / ElemBytes : 0;
    if (rangeChecks(A[1]->getBeginLoc())) {
      llvm::Value *Neg = B.CreateICmpSLT(Rel, B.getInt64(0));
      llvm::Value *End = B.CreateAdd(Rel, B.getInt64(NeedElems));
      llvm::Value *TooFar = B.CreateICmpSGT(End, BaseLen);
      emitRuntimeCheck(B.CreateOr(Neg, TooFar), "vector store out of bounds",
                       A[1]->getBeginLoc());
    }
    llvm::Value *Addr = B.CreateGEP(ElMemTy, BasePtr, Rel, "vsptr");
    B.CreateAlignedStore(Vec, Addr, llvm::MaybeAlign(1));
    return;
  }
  case BuiltinKind::SpanFill: {
    auto A = S->getArgs();
    llvm::Value *DstPtr = nullptr, *DstLen = nullptr;
    int64_t DstLow = 0;
    Type *ElemTy = nullptr;
    spanContainerParts(A[0], DstPtr, DstLen, DstLow, ElemTy);
    Type *From = A[1]->getType();
    llvm::Value *Fill = visitExpr(A[1]);
    // As assigned to an element: range-checked, and converted. (A constant
    // char for bytes, or integer for chars, Sema has checked to fit.)
    bool OtherByte = (ElemTy->isChar() && From->isIntegerLike()) ||
                     (ElemTy->getBase()->isInteger() && From->isChar());
    if (!OtherByte) {
      Fill = convertForAssign(Fill, From, ElemTy, A[1]->getBeginLoc());
      From = ElemTy;
    }
    llvm::Value *Val = B.CreateTrunc(toI64(Fill, From), B.getInt8Ty());
    llvm::Value *Positive = B.CreateICmpSGT(DstLen, B.getInt64(0));
    auto *FillBB = newBlock("spanfill.go"), *DoneBB = newBlock("spanfill.done");
    B.CreateCondBr(Positive, FillBB, DoneBB);
    B.SetInsertPoint(FillBB);
    B.CreateMemSet(DstPtr, Val, DstLen, llvm::MaybeAlign(1));
    B.CreateBr(DoneBB);
    B.SetInsertPoint(DoneBB);
    return;
  }
  case BuiltinKind::SpanCopy: {
    auto A = S->getArgs();
    llvm::Value *SrcPtr = nullptr, *SrcLen = nullptr;
    int64_t SrcLow = 0;
    Type *SrcElem = nullptr;
    spanContainerParts(A[0], SrcPtr, SrcLen, SrcLow, SrcElem);
    llvm::Value *DstPtr = nullptr, *DstLen = nullptr;
    int64_t DstLow = 0;
    Type *DstElem = nullptr;
    spanContainerParts(A[1], DstPtr, DstLen, DstLow, DstElem);
    if (rangeChecks(S->getBeginLoc()))
      emitRuntimeCheck(B.CreateICmpSGT(SrcLen, DstLen),
                       "span copy destination too small", S->getBeginLoc());
    llvm::Value *CopyN =
        rangeChecks(S->getBeginLoc())
            ? SrcLen
            : B.CreateSelect(B.CreateICmpSLT(SrcLen, DstLen), SrcLen, DstLen);
    if (!DstElem || !isManaged(DstElem)) {
      uint64_t ElSize = DstElem ? sizeOf(DstElem) : 1;
      llvm::Value *Bytes = B.CreateMul(CopyN, B.getInt64(ElSize));
      llvm::Value *Positive = B.CreateICmpSGT(CopyN, B.getInt64(0));
      auto *GoBB = newBlock("spancopy.go"), *DoneBB = newBlock("spancopy.done");
      B.CreateCondBr(Positive, GoBB, DoneBB);
      B.SetInsertPoint(GoBB);
      B.CreateMemMove(DstPtr, llvm::MaybeAlign(1), SrcPtr, llvm::MaybeAlign(1),
                      Bytes);
      B.CreateBr(DoneBB);
      B.SetInsertPoint(DoneBB);
      return;
    }
    emitForInLoop(B.getInt64(0), B.CreateSub(CopyN, B.getInt64(1), "sc.hi"),
                  [&](llvm::Value *I, llvm::BasicBlock *) {
                    llvm::Value *SE = B.CreateInBoundsGEP(memType(DstElem), SrcPtr, I);
                    llvm::Value *DE = B.CreateInBoundsGEP(memType(DstElem), DstPtr, I);
                    if (DstElem->isStructured())
                      copyValue(DE, SE, DstElem);
                    else
                      storeValue(DE, loadScalar(SE, DstElem), DstElem);
                  });
    return;
  }
  case BuiltinKind::Assert:
    return emitAssert(S);
  case BuiltinKind::LoopInvariant:
  case BuiltinKind::LoopDecreases:
    return emitLoopClause(S, BD->getBuiltinKind() ==
                                 BuiltinKind::LoopDecreases);
  case BuiltinKind::Halt: {
    llvm::Value *Code =
        S->getArgs().empty() ? B.getInt32(0) : emitI32(S->getArgs()[0]);
    B.CreateCall(RT.Halt, {Code});
    B.CreateUnreachable();
    B.SetInsertPoint(newBlock("after.halt")); // unreachable code follows
    return;
  }
  case BuiltinKind::New: {
    Expr *Arg = S->getArgs()[0];
    Type *Pointee = llvm::cast<PointerType>(Arg->getType())->getPointee();
    llvm::Value *Mem = B.CreateCall(allocFn(S->getBeginLoc()),
                                    {B.getInt64(sizeOf(Pointee))});
    emitFileLifetime(Mem, Pointee, /*Init=*/true);
    B.CreateStore(Mem, emitAddress(Arg));
    return;
  }
  case BuiltinKind::Dispose: {
    Expr *Arg = S->getArgs()[0];
    llvm::Value *P = visitExpr(Arg);
    Type *Pointee = llvm::cast<PointerType>(Arg->getType())->getPointee();
    if (containsFile(Pointee)) {
      if (rangeChecks(Arg->getBeginLoc()))
        emitRuntimeCheck(B.CreateIsNull(P), "'dispose' of a nil pointer",
                         Arg->getBeginLoc());
      emitFileLifetime(P, Pointee, /*Init=*/false);
    }
    if (isManaged(Pointee)) {
      if (rangeChecks(Arg->getBeginLoc()))
        emitRuntimeCheck(B.CreateIsNull(P), "'dispose' of a nil pointer",
                         Arg->getBeginLoc());
      finalizeValue(P, Pointee);
    }
    B.CreateCall(RT.Dispose, {P});
    return;
  }
  default:
    llvm_unreachable("Sema only allows procedures here");
  }
}


void CodeGenModule::visitIndirectCallStmt(IndirectCallStmt *S){
  visitIndirectCallExpr(S->getCall());
}


void CodeGenModule::visitIfStmt(IfStmt *S){
  bool Tail = AtRoutineTail;
  AtRoutineTail = false;
  llvm::Value *Cond = visitExpr(S->getCond());
  auto *ThenBB = newBlock("if.then");
  auto *EndBB = newBlock("if.end");
  auto *ElseBB = S->getElse() ? newBlock("if.else") : EndBB;
  B.CreateCondBr(Cond, ThenBB, ElseBB);

  bool TrackRanges = !RangeLocals.empty() || !RealRangeLocals.empty();
  RangeState Saved;
  if (TrackRanges) {
    Saved = saveRangeState();
    llvm::SmallVector<LengthBound, 4> Bounds;
    llvm::SmallVector<ConstBound, 4> CBounds;
    collectLengthBounds(S->getCond(), Bounds);
    collectConstBounds(S->getCond(), CBounds);
    applyLengthBounds(Bounds);
    applyConstBounds(CBounds);
  }
  B.SetInsertPoint(ThenBB);
  AtRoutineTail = Tail;
  visitStmt(S->getThen());
  AtRoutineTail = false;
  B.CreateBr(EndBB);
  if (TrackRanges)
    restoreRangeState(Saved);

  if (S->getElse()) {
    B.SetInsertPoint(ElseBB);
    AtRoutineTail = Tail;
    visitStmt(S->getElse());
    AtRoutineTail = false;
    B.CreateBr(EndBB);
    if (TrackRanges)
      restoreRangeState(Saved);
  }
  if (!TrackableDynVars.empty()) {
    llvm::SmallVector<VarDecl *, 4> Mut;
    for (VarDecl *D : TrackableDynVars)
      if (dynKeyMutatedIn(S, D, nullptr))
        Mut.push_back(D);
    for (VarDecl *D : Mut)
      invalidateDynBase(D);
  }
  if (!ActiveLengthBounds.empty()) {
    llvm::erase_if(ActiveLengthBounds, [&](const LengthBound &B) {
      return B.BaseIdx && dynKeyMutatedIn(S, B.Base, B.BaseIdx);
    });
  }
  B.SetInsertPoint(EndBB);
}


void CodeGenModule::visitWhileStmt(WhileStmt *S){
  initLoopMeasures(S->getBody());
  struct MonotonicVar {
    VarDecl *V;
    ValueRange Range;
    bool HadOld = false;
    ValueRange OldLoop;
    bool PreserveBounds = false;
  };
  llvm::SmallVector<MonotonicVar, 2> Monotonic;
  llvm::SmallVector<LengthBound, 4> PreservedBounds;
  VarSet Written, WrittenReal;
  llvm::SmallVector<LengthBound, 4> AfterSetupBounds;
  RangeState PreCondSnap;
  bool HasPreCondSnap = false;
  if (!TrackableDynVars.empty()) {
    llvm::SmallVector<VarDecl *, 4> Mut;
    for (VarDecl *D : TrackableDynVars)
      if (dynKeyMutatedIn(S, D, nullptr))
        Mut.push_back(D);
    for (VarDecl *D : Mut)
      invalidateDynBase(D);
  }
  if (!ActiveLengthBounds.empty()) {
    llvm::erase_if(ActiveLengthBounds, [&](const LengthBound &B) {
      return B.BaseIdx && dynKeyMutatedIn(S, B.Base, B.BaseIdx);
    });
  }
  bool TrackRanges = !RangeLocals.empty() || !RealRangeLocals.empty();
  if (TrackRanges) {
    Written = rangeLocalsWrittenBy(S);
    llvm::SmallVector<ConstBound, 4> CondCBs;
    collectConstBounds(S->getCond(), CondCBs);
    for (VarDecl *A : Written) {
      auto It = VarRanges.find(A);
      ValueRange TR;
      if (It == VarRanges.end() || !It->second.Known || !A->getType() ||
          !signedRange(intBits(A->getType()), TR) ||
          exprWritesVar(S->getCond(), A))
        continue;
      int64_t ModM = 0;
      ValueRange LoopR;
      bool Preserve = false;
      if (monotonicNonNegSteps(S->getBody(), A))
        LoopR = {true, It->second.Lo, TR.Hi};
      else if (monotonicNonPosSteps(S->getBody(), A)) {
        int64_t Drop = 0;
        int64_t SafeLo = TR.Lo;
        bool HasCondLo = false;
        int64_t CondLo = INT64_MIN;
        for (const ConstBound &CB : CondCBs)
          if (CB.V == A && CB.HasLo && (!HasCondLo || CB.Lo > CondLo)) {
            HasCondLo = true;
            CondLo = CB.Lo;
          }
        int64_t Lower = 0;
        if (HasCondLo && maxVarDrop(S->getBody(), A, Drop) &&
            !__builtin_sub_overflow(CondLo, Drop, &Lower) &&
            It->second.Lo >= Lower && Lower >= TR.Lo)
          SafeLo = Lower;
        LoopR = {true, SafeLo, It->second.Hi};
        Preserve = true;
      } else if (It->second.Lo >= 0 &&
                 nonNegModLoop(S->getBody(), A, It->second.Hi, &Written, ModM))
        LoopR = {true, 0, ModM};
      else
        continue;
      MonotonicVar MV;
      MV.V = A;
      MV.Range = LoopR;
      MV.PreserveBounds = Preserve;
      if (Preserve) {
        for (const LengthBound &B : ActiveLengthBounds)
          if (B.Idx == A && !dynKeyMutatedIn(S, B.Base, B.BaseIdx))
            PreservedBounds.push_back(B);
      }
      auto LIt = LoopRanges.find(A);
      if (LIt != LoopRanges.end()) {
        MV.HadOld = true;
        MV.OldLoop = LIt->second;
      }
      Monotonic.push_back(MV);
    }
    forgetRanges(Written);
    for (const MonotonicVar &MV : Monotonic) {
      LoopRanges[MV.V] = MV.Range;
      setVarRange(MV.V, MV.Range);
    }
    for (const LengthBound &B : PreservedBounds)
      ActiveLengthBounds.push_back(B);
    AfterSetupBounds = ActiveLengthBounds;
    PreCondSnap = saveRangeState();
    HasPreCondSnap = true;
  }
  if (!RealRangeLocals.empty()) {
    WrittenReal = realRangeLocalsWrittenBy(S);
    forgetRealBounds(WrittenReal);
    if (!HasPreCondSnap) {
      PreCondSnap = saveRangeState();
      HasPreCondSnap = true;
    }
  }

  auto *CondBB = newBlock("while.cond");
  auto *BodyBB = newBlock("while.body");
  auto *EndBB = newBlock("while.end");
  B.CreateBr(CondBB);

  B.SetInsertPoint(CondBB);
  B.CreateCondBr(visitExpr(S->getCond()), BodyBB, EndBB);

  if (TrackRanges) {
    llvm::SmallVector<LengthBound, 4> Bounds;
    llvm::SmallVector<ConstBound, 4> CBounds;
    collectLengthBounds(S->getCond(), Bounds);
    collectConstBounds(S->getCond(), CBounds);
    applyLengthBounds(Bounds);
    applyConstBounds(CBounds);
  }
  B.SetInsertPoint(BodyBB);
  Loops.push_back({CondBB, EndBB, Cleanups.size()});
  visitStmt(S->getBody());
  Loops.pop_back();
  B.CreateBr(CondBB);

  if (TrackRanges || !RealRangeLocals.empty()) {
    if (HasPreCondSnap)
      restoreRangeState(PreCondSnap);
    if (TrackRanges) {
      for (const MonotonicVar &MV : Monotonic) {
        if (MV.HadOld)
          LoopRanges[MV.V] = MV.OldLoop;
        else
          LoopRanges.erase(MV.V);
      }
      ActiveLengthBounds = AfterSetupBounds;
      forgetRanges(Written);
      for (const MonotonicVar &MV : Monotonic)
        setVarRange(MV.V, MV.Range);
      for (const LengthBound &B : PreservedBounds)
        ActiveLengthBounds.push_back(B);
    }
    if (!WrittenReal.empty())
      forgetRealBounds(WrittenReal);
  }
  B.SetInsertPoint(EndBB);
}


void CodeGenModule::visitRepeatStmt(RepeatStmt *S){
  initLoopMeasures(S->getBody());
  if (!TrackableDynVars.empty()) {
    llvm::SmallVector<VarDecl *, 4> Mut;
    for (VarDecl *D : TrackableDynVars)
      if (dynKeyMutatedIn(S, D, nullptr))
        Mut.push_back(D);
    for (VarDecl *D : Mut)
      invalidateDynBase(D);
  }
  if (!ActiveLengthBounds.empty()) {
    llvm::erase_if(ActiveLengthBounds, [&](const LengthBound &B) {
      return B.BaseIdx && dynKeyMutatedIn(S, B.Base, B.BaseIdx);
    });
  }
  auto *BodyBB = newBlock("repeat.body");
  auto *CondBB = newBlock("repeat.cond");
  auto *EndBB = newBlock("repeat.end");
  B.CreateBr(BodyBB);

  B.SetInsertPoint(BodyBB);
  Loops.push_back({CondBB, EndBB, Cleanups.size()});
  emitSequence(S->getBody());
  Loops.pop_back();
  B.CreateBr(CondBB);
  B.SetInsertPoint(CondBB);
  B.CreateCondBr(visitExpr(S->getCond()), EndBB, BodyBB);

  B.SetInsertPoint(EndBB);
}


//   start = Init; final = Final            (each evaluated once)
//   if !(start <= final) goto end          (>= for downto)
//   [range-check start and final against the control variable's type]
// loop:
//   i = phi [start, pre], [next, inc]; Var := i
//   Body
//   if i == final goto end                 (test before stepping: no
// inc:                                      overflow at maxint)
//   next = i + 1 (- 1); goto loop
static Expr *unwrapParensExpr(Expr *E) {
  while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(E))
    E = P->getInner();
  return E;
}

static bool hasOuterLoopJump(Stmt *S, unsigned LoopDepth) {
  if (!S)
    return false;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *Sub : C->getBody())
      if (hasOuterLoopJump(Sub, LoopDepth))
        return true;
    return false;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S))
    return hasOuterLoopJump(I->getThen(), LoopDepth) ||
           hasOuterLoopJump(I->getElse(), LoopDepth);
  if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
    for (CaseArm *A : C->getArms())
      if (hasOuterLoopJump(A->getBody(), LoopDepth))
        return true;
    for (Stmt *E : C->getElseBody())
      if (hasOuterLoopJump(E, LoopDepth))
        return true;
    return false;
  }
  if (auto *W = llvm::dyn_cast<WithStmt>(S))
    return hasOuterLoopJump(W->getBody(), LoopDepth);
  if (auto *W = llvm::dyn_cast<WhileStmt>(S))
    return hasOuterLoopJump(W->getBody(), LoopDepth + 1);
  if (auto *R = llvm::dyn_cast<RepeatStmt>(S)) {
    for (Stmt *Sub : R->getBody())
      if (hasOuterLoopJump(Sub, LoopDepth + 1))
        return true;
    return false;
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S))
    return hasOuterLoopJump(F->getBody(), LoopDepth + 1);
  if (auto *F = llvm::dyn_cast<ForInStmt>(S))
    return hasOuterLoopJump(F->getStep(), LoopDepth + 1) ||
           hasOuterLoopJump(F->getBody(), LoopDepth + 1);
  if (auto *P = llvm::dyn_cast<ProcCallStmt>(S)) {
    if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(P->getDecl())) {
      BuiltinKind K = BD->getBuiltinKind();
      if (K == BuiltinKind::Break || K == BuiltinKind::Continue)
        return LoopDepth == 0;
      if (K == BuiltinKind::Exit || K == BuiltinKind::Halt)
        return true;
    }
    return false;
  }
  if (llvm::isa<LabeledStmt>(S) || llvm::isa<GotoStmt>(S) ||
      llvm::isa<TryStmt>(S) || llvm::isa<ScopeStmt>(S) ||
      llvm::isa<RaiseStmt>(S) || llvm::isa<YieldStmt>(S) ||
      llvm::isa<DetachedStmt>(S))
    return true;
  return false;
}

static bool isPureInvariantForK(Expr *E, RoutineDecl *CurRoutine, VarDecl *ForV,
                                const VarSet &WrittenInBody) {
  E = unwrapParensExpr(E);
  if (!E)
    return false;
  if (llvm::isa<IntegerLiteralExpr>(E))
    return true;
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
    if (N->getWith())
      return false;
    Decl *D = N->getDecl();
    if (llvm::isa_and_nonnull<ConstDecl>(D))
      return true;
    auto *KV = llvm::dyn_cast_or_null<VarDecl>(D);
    if (!KV || KV == ForV || WrittenInBody.count(KV) ||
        KV->getAbsolute() || KV->getAbsoluteRoot() ||
        KV->getOwner() != CurRoutine || KV->isCaptured() ||
        KV->isAliased() || KV->isVarParam() || KV->isOutParam())
      return false;
    return true;
  }
  if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
    return !U->getOperator() &&
           (U->getOp() == UnaryOp::Plus || U->getOp() == UnaryOp::Minus ||
            U->getOp() == UnaryOp::Not) &&
           isPureInvariantForK(U->getOperand(), CurRoutine, ForV, WrittenInBody);
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
    if (B->getOperator())
      return false;
    switch (B->getOp()) {
    case BinaryOp::Add:
    case BinaryOp::Sub:
    case BinaryOp::Mul:
    case BinaryOp::Shl:
    case BinaryOp::Shr:
    case BinaryOp::And:
    case BinaryOp::Or:
    case BinaryOp::Xor:
      return isPureInvariantForK(B->getLHS(), CurRoutine, ForV, WrittenInBody) &&
             isPureInvariantForK(B->getRHS(), CurRoutine, ForV, WrittenInBody);
    default:
      return false;
    }
  }
  return false;
}

static bool matchExclusionForBody(ForStmt *S, RoutineDecl *CurRoutine,
                                  VarDecl *V, Expr *&KExpr, Stmt *&ThenStmt) {
  if (V->isCaptured() || V->isAliased() ||
      V->getAbsolute() || V->getAbsoluteRoot())
    return false;
  Stmt *Single = S->getBody();
  while (auto *C = llvm::dyn_cast_or_null<CompoundStmt>(Single)) {
    if (C->getBody().size() != 1)
      return false;
    Single = C->getBody()[0];
  }
  auto *If = llvm::dyn_cast_or_null<IfStmt>(Single);
  if (!If || If->getElse() || !If->getThen())
    return false;
  auto *Cond = llvm::dyn_cast_or_null<BinaryExpr>(unwrapParensExpr(If->getCond()));
  if (!Cond || Cond->getOp() != BinaryOp::Ne || Cond->getOperator())
    return false;
  Expr *LHS = unwrapParensExpr(Cond->getLHS());
  Expr *RHS = unwrapParensExpr(Cond->getRHS());
  if (PinAnalysis::plainAssignTarget(LHS) == V)
    KExpr = Cond->getRHS();
  else if (PinAnalysis::plainAssignTarget(RHS) == V)
    KExpr = Cond->getLHS();
  else
    return false;
  if (!KExpr)
    return false;
  ThenStmt = If->getThen();
  if (hasOuterLoopJump(ThenStmt, 0))
    return false;
  VarSet WrittenInThen;
  PinAnalysis(CurRoutine).writtenBy(ThenStmt, WrittenInThen);
  if (WrittenInThen.count(V))
    return false;
  return isPureInvariantForK(KExpr, CurRoutine, V, WrittenInThen);
}


void CodeGenModule::visitForStmt(ForStmt *S){
  auto *V = llvm::cast<VarDecl>(S->getVar()->getDecl());
  Type *VarTy = V->getType();
  bool Signed = isSignedOrdinal(VarTy);
  bool Down = S->isDownto();

  // Variables of RangeLocals the loop writes: their ranges are forgotten
  // in it and after it, except for accumulators (x := x + e), which stay
  // within their start value plus the most the loop can add.
  struct Accumulator {
    VarDecl *V;
    ValueRange Start;
    int64_t DLo, DHi;
  };
  llvm::SmallVector<Accumulator, 2> Accs;
  VarSet Written;
  if (!RangeLocals.empty()) {
    VarSet AllWritten;
    PinAnalysis(CurRoutine).writtenBy(S, AllWritten);
    Written = rangeLocalsWrittenBy(S);
    for (VarDecl *A : Written) {
      auto It = VarRanges.find(A);
      int64_t DLo = 0, DHi = 0;
      if (It != VarRanges.end() &&
          accumulatorSteps(S->getBody(), A, AllWritten, DLo, DHi))
        Accs.push_back({A, It->second, DLo, DHi});
    }
  }

  llvm::Value *Start = visitExpr(S->getInit());
  llvm::Value *Final = visitExpr(S->getFinal());
  // The bounds may have other integer types than the variable: compare
  // them as i64, check them, then convert them to the variable's type.
  llvm::Value *Start64 = toI64(Start, S->getInit()->getType());
  llvm::Value *Final64 = toI64(Final, S->getFinal()->getType());
  // (a qword variable: its bounds compare unsigned)
  llvm::Value *Enter =
      isQWord(VarTy)
          ? (Down ? B.CreateICmpUGE(Start64, Final64)
                  : B.CreateICmpULE(Start64, Final64))
          : (Down ? B.CreateICmpSGE(Start64, Final64)
                  : B.CreateICmpSLE(Start64, Final64));
  (void)Signed;
  Expr *ExclKExpr = nullptr;
  Stmt *ExclThenStmt = nullptr;
  bool SplitExcl =
      VarTy && VarTy->isIntegerLike() && Signed && !isQWord(VarTy) &&
      matchExclusionForBody(S, CurRoutine, V, ExclKExpr, ExclThenStmt) &&
      ExclKExpr->getType() && ExclKExpr->getType()->isIntegerLike() &&
      isSignedOrdinal(ExclKExpr->getType()) && !isQWord(ExclKExpr->getType());
  auto *CheckBB = newBlock("for.check");
  llvm::BasicBlock *LoopBB = nullptr, *LatchBB = nullptr, *IncBB = nullptr;
  if (!SplitExcl) {
    LoopBB = newBlock("for.body");
    LatchBB = newBlock("for.latch");
    IncBB = newBlock("for.inc");
  }
  auto *EndBB = newBlock("for.end");
  B.CreateCondBr(Enter, CheckBB, EndBB);

  // ISO 6.8.3.9: if the loop runs, both bounds must be assignment
  // compatible with the control variable.
  B.SetInsertPoint(CheckBB);
  emitRangeCheck(Start, S->getInit()->getType(), VarTy,
                 S->getInit()->getBeginLoc(), "'for' loop bound out of range");
  emitRangeCheck(Final, S->getFinal()->getType(), VarTy,
                 S->getFinal()->getBeginLoc(), "'for' loop bound out of range");
  Start = convertOrdinal(Start, S->getInit()->getType(), VarTy);
  Final = convertOrdinal(Final, S->getFinal()->getType(), VarTy);
  // LB-5 (localdocs/llvm-23.md): the hoisted length checks of the counted
  // bases, on the path where the loop is entered (Start ≤ Last). The
  // block for the loop's incoming phi is captured after (the checks
  // split the block).
  llvm::SmallVector<std::pair<VarDecl *, Expr *>, 2> Hoists =
      hoistableBases(S);
  bool Hoisted = !Hoists.empty();
  if (Hoisted) {
    bool WantChecks = rangeChecks(S->getInit()->getBeginLoc());
    llvm::SmallVector<llvm::Value *, 2> Datas;
    llvm::SmallVector<llvm::Value *, 2> SpanCounts;
    for (auto &[Base, BaseNode] : Hoists) {
      if (Base->getType()->isSpan()) {
        llvm::Value *Sp = visitExpr(BaseNode);
        Datas.push_back(B.CreateExtractValue(Sp, 0, "hoist.ptr"));
        SpanCounts.push_back(B.CreateExtractValue(Sp, 1, "hoist.len"));
      } else {
        Datas.push_back(Base->getType()->isOpenArray() ? emitAddress(BaseNode)
                                                       : visitExpr(BaseNode));
        SpanCounts.push_back(nullptr);
      }
    }
    if (WantChecks) {
      ValueRange StartRange = rangeOfValue(Start),
                 FinalRange = rangeOfValue(Final);
      llvm::Value *Last64 = toI64(Final, VarTy);
      llvm::Value *Start64v = toI64(Start, VarTy);
      bool QWord = isQWord(VarTy);
      bool StartGe0 = QWord || (StartRange.Known && StartRange.Lo >= 0);
      bool FinalGe0 = QWord || (FinalRange.Known && FinalRange.Lo >= 0);
      for (unsigned HI = 0; HI < Hoists.size(); ++HI) {
        auto &[Base, BaseNode] = Hoists[HI];
        llvm::Value *Data = Datas[HI];
        Type *BT = Base->getType();
        if (!BT->isOpenArray() && !BT->isSpan()) {
          auto DIt = DynConstLen.find(Base);
          auto Offs = HoistOffsets.lookup(Base);
          if (DIt != DynConstLen.end() && DIt->second >= 0 &&
              Offs.first == 0 && Offs.second == 0) {
            bool SafeDyn = Down ? (FinalGe0 && StartRange.Known &&
                                   StartRange.Hi < DIt->second)
                                : (StartGe0 && FinalRange.Known &&
                                   FinalRange.Hi < DIt->second);
            if (SafeDyn)
              continue;
          }
        }
        llvm::Value *Count =
            BT->isSpan()        ? SpanCounts[HI]
            : BT->isOpenArray() ? openCount(openDescriptor(BaseNode))
                                : dynLength(Data, BaseNode);
        auto [MinOff, MaxOff] = HoistOffsets.lookup(Base);
        if (MinOff != 0 || MaxOff != 0) {
          // Every access is i + c, MinOff <= c <= MaxOff: the lowest index is
          // (the smallest i) + MinOff and the highest (the largest i) +
          // MaxOff. Compared without a sum that could wrap: the smallest i
          // at least -MinOff, the largest below Count - MaxOff (and, when
          // the sum is computed in a narrow type, within it).
          llvm::Value *Lo64 = Down ? Last64 : Start64v;
          llvm::Value *Hi64 = Down ? Start64v : Last64;
          emitRuntimeCheck(B.CreateICmpSLT(Lo64, B.getInt64(-MinOff)),
                           "array index out of bounds",
                           S->getInit()->getBeginLoc());
          llvm::Value *HiBad = B.CreateICmpSGE(
              Hi64, B.CreateSub(Count, B.getInt64(MaxOff)));
          unsigned Bits = intBits(VarTy);
          if (Bits < 64)
            HiBad = B.CreateOr(
                HiBad, B.CreateICmpSGT(
                           Hi64, B.getInt64((int64_t(1) << (Bits - 1)) - 1 -
                                            MaxOff)));
          emitRuntimeCheck(HiBad, "array index out of bounds",
                           S->getFinal()->getBeginLoc());
          continue;
        }
        if (Down) {
          if (!FinalGe0)
            emitRuntimeCheck(B.CreateICmpSLT(Last64, B.getInt64(0)),
                             "array index out of bounds",
                             S->getInit()->getBeginLoc());
          emitRuntimeCheck(B.CreateICmpUGE(Start64v, Count),
                           "array index out of bounds",
                           S->getFinal()->getBeginLoc());
        } else {
          if (!StartGe0)
            emitRuntimeCheck(B.CreateICmpSLT(Start64v, B.getInt64(0)),
                             "array index out of bounds",
                             S->getInit()->getBeginLoc());
          emitRuntimeCheck(B.CreateICmpUGE(Last64, Count),
                           "array index out of bounds",
                           S->getFinal()->getBeginLoc());
        }
      }
    }
    for (unsigned HI = 0; HI < Hoists.size(); ++HI)
      CheckedBases.push_back({Hoists[HI].first, Datas[HI]});
  }
  llvm::Value *ExclK64 = nullptr;
  if (SplitExcl) {
    llvm::Value *KVal = visitExpr(ExclKExpr);
    ExclK64 = toI64(KVal, ExclKExpr->getType());
  }

  auto OldRange = VarRanges.find(V);
  bool HadRange = OldRange != VarRanges.end();
  ValueRange Saved = HadRange ? OldRange->second : ValueRange{};
  ValueRange StartRange = rangeOfValue(Start), FinalRange = rangeOfValue(Final);
  ValueRange ForTR, ForVR;
  if (isSignedOrdinal(VarTy) && signedRange(intBits(VarTy), ForTR) &&
      (StartRange.Known || FinalRange.Known)) {
    // Only entered when Start <= Final (to) or Start >= Final (downto), so
    // inside the body the loop variable stays between the lower bound of the
    // smaller endpoint and the upper bound of the larger endpoint.
    int64_t Lo = Down ? (FinalRange.Known ? std::max(ForTR.Lo, FinalRange.Lo)
                                          : ForTR.Lo)
                      : (StartRange.Known ? std::max(ForTR.Lo, StartRange.Lo)
                                          : ForTR.Lo);
    int64_t Hi = Down ? (StartRange.Known ? std::min(ForTR.Hi, StartRange.Hi)
                                          : ForTR.Hi)
                      : (FinalRange.Known ? std::min(ForTR.Hi, FinalRange.Hi)
                                          : ForTR.Hi);
    if (Lo <= Hi)
      ForVR = {true, Lo, Hi};
  }
  // At most Trips iterations: an accumulator stays within its start
  // range plus Trips times the most one iteration adds (or subtracts),
  // at every point of the loop and after it. Only a bound that fits its
  // type counts (so that no step can have wrapped), computed in int64
  // (an overflow: no bound).
  llvm::SmallVector<std::pair<VarDecl *, ValueRange>, 2> Bounds;
  llvm::SmallVector<std::pair<VarDecl *, std::optional<ValueRange>>, 2> OldLoop;
  ValueRange First, Last;
  if (!Accs.empty() && isSignedOrdinal(VarTy)) {
    First = forBoundRange(Start, S->getInit(), VarTy);
    Last = forBoundRange(Final, S->getFinal(), VarTy);
  }
  if (First.Known && Last.Known) {
    int64_t Trips;
    bool Overflow =
        Down ? __builtin_sub_overflow(First.Hi, Last.Lo, &Trips)
             : __builtin_sub_overflow(Last.Hi, First.Lo, &Trips);
    Overflow = Overflow || __builtin_add_overflow(Trips, 1, &Trips);
    if (!Overflow && Trips < 0)
      Trips = 0;
    for (const Accumulator &A : Accs) {
      ValueRange TypeRange;
      int64_t Lo, Hi;
      if (Overflow ||
          !signedRange(regType(A.V->getType())->getIntegerBitWidth(), TypeRange) ||
          __builtin_mul_overflow(Trips, A.DLo, &Lo) ||
          __builtin_add_overflow(A.Start.Lo, Lo, &Lo) ||
          __builtin_mul_overflow(Trips, A.DHi, &Hi) ||
          __builtin_add_overflow(A.Start.Hi, Hi, &Hi) ||
          Lo < TypeRange.Lo || Hi > TypeRange.Hi)
        continue;
      Bounds.push_back({A.V, {true, Lo, Hi}});
    }
  }
  for (VarDecl *A : Written) {
    auto It = VarRanges.find(A);
    int64_t ModM = 0;
    if (It != VarRanges.end() && It->second.Known && It->second.Lo >= 0 &&
        nonNegModLoop(S->getBody(), A, It->second.Hi, &Written, ModM)) {
      bool Covered = false;
      for (auto &[BVar, BR] : Bounds)
        if (BVar == A) {
          Covered = true;
          break;
        }
      if (!Covered)
        Bounds.push_back({A, {true, 0, ModM}});
    }
  }
  for (auto &[A, R] : Bounds) {
    auto It = LoopRanges.find(A);
    OldLoop.push_back({A, It != LoopRanges.end()
                              ? std::optional<ValueRange>(It->second)
                              : std::nullopt});
    LoopRanges[A] = R;
  }
  VarDecl *GrowArr = nullptr;
  const Stmt *GrowStmt = nullptr;
  bool HaveGrow = false;
  if (Signed && !Down && StartRange.Known && StartRange.Lo == 0 &&
      StartRange.Hi == 0) {
    VarSet DirectW;
    PinAnalysis(CurRoutine).directWrites(S->getBody(), DirectW);
    if (!DirectW.count(V))
      HaveGrow = findLoopAppendSetLength(S->getBody(), GrowArr, GrowStmt);
  }
  if (!TrackableDynVars.empty()) {
    llvm::SmallVector<VarDecl *, 4> Mut;
    for (VarDecl *D : TrackableDynVars)
      if (D != GrowArr && dynKeyMutatedIn(S, D, nullptr))
        Mut.push_back(D);
    if (HaveGrow && GrowArr)
      Mut.push_back(GrowArr);
    for (VarDecl *D : Mut)
      invalidateDynBase(D);
  }
  if (!ActiveLengthBounds.empty()) {
    llvm::erase_if(ActiveLengthBounds, [&](const LengthBound &B) {
      return B.BaseIdx && dynKeyMutatedIn(S, B.Base, B.BaseIdx);
    });
  }
  bool PushedForBound = false;
  LengthBound ForBound;
  if (Signed && !Down && StartRange.Known && StartRange.Lo >= 0) {
    VarSet DirectW;
    PinAnalysis(CurRoutine).directWrites(S->getBody(), DirectW);
    VarDecl *HBase = nullptr, *HBaseIdx = nullptr;
    int64_t HExtra = 0;
    if (!DirectW.count(V) &&
        matchHighOrLenExpr(S->getFinal(), HBase, HBaseIdx, HExtra) &&
        HExtra >= 1 && !dynKeyMutatedIn(S->getBody(), HBase, HBaseIdx)) {
      ForBound = {V, HBase, HBaseIdx, HExtra};
      ActiveLengthBounds.push_back(ForBound);
      PushedForBound = true;
    }
  }
  VarSet WrittenReal;
  if (!RealRangeLocals.empty())
    WrittenReal = realRangeLocalsWrittenBy(S);
  VarDecl *BoundVar = nullptr;
  bool HadBoundRange = false;
  ValueRange SavedBoundRange;
  if (Signed && !Down && StartRange.Known) {
    if (auto *SubB = llvm::dyn_cast_or_null<BinaryExpr>(skipParens(S->getFinal()));
        SubB && SubB->getOp() == BinaryOp::Sub && !SubB->getOperator()) {
      VarDecl *BV = PinAnalysis::plainAssignTarget(SubB->getLHS());
      int64_t BC = 0;
      ValueRange BoundTR;
      if (BV && BV != V && BV->getOwner() == CurRoutine &&
          !BV->getAbsolute() && !BV->getAbsoluteRoot() && !BV->isCaptured() &&
          !BV->isAliased() && !BV->isVarParam() && !BV->isOutParam() &&
          BV->getType() && BV->getType()->isIntegerLike() &&
          isSignedOrdinal(BV->getType()) &&
          signedRange(intBits(BV->getType()), BoundTR) &&
          constInt(SubB->getRHS(), BC) && BC >= 1) {
        VarSet AllW;
        PinAnalysis(CurRoutine).writtenBy(S->getBody(), AllW);
        int64_t SafeCheckLo = 0;
        bool NoWrap =
            overflowChecks(S->getFinal()->getBeginLoc()) ||
            (!__builtin_add_overflow(BoundTR.Lo, BC, &SafeCheckLo) &&
             VarRanges.count(BV) && VarRanges[BV].Known &&
             VarRanges[BV].Lo >= SafeCheckLo);
        int64_t MinVal = 0;
        if (NoWrap && !AllW.count(BV) &&
            !__builtin_add_overflow(StartRange.Lo, BC, &MinVal)) {
          auto BIt = VarRanges.find(BV);
          HadBoundRange = BIt != VarRanges.end();
          if (HadBoundRange)
            SavedBoundRange = BIt->second;
          int64_t NewLo = std::max(BoundTR.Lo, MinVal);
          int64_t NewHi = BoundTR.Hi;
          if (HadBoundRange && SavedBoundRange.Known) {
            NewLo = std::max(NewLo, SavedBoundRange.Lo);
            NewHi = std::min(NewHi, SavedBoundRange.Hi);
          }
          if (NewLo <= NewHi) {
            VarRanges[BV] = {true, NewLo, NewHi};
            BoundVar = BV;
          }
        }
      }
    }
  }
  if (HaveGrow)
    ActiveDynGrows.push_back({GrowStmt, V, GrowArr});

  auto EmitForRange = [&](llvm::Value *SubStart, llvm::Value *SubFinal,
                          llvm::BasicBlock *SubLoopBB,
                          llvm::BasicBlock *SubLatchBB,
                          llvm::BasicBlock *SubIncBB,
                          llvm::BasicBlock *SubEndBB, Stmt *SubBody) {
    llvm::BasicBlock *PreBB = B.GetInsertBlock();
    B.CreateBr(SubLoopBB);

    B.SetInsertPoint(SubLoopBB);
    llvm::PHINode *I = B.CreatePHI(SubStart->getType(), 2, V->getName().Name);
    I->addIncoming(SubStart, PreBB);
    storeScalar(varAddress(V), I, VarTy,
                !(V->isAliased() || V->getAbsolute() != nullptr ||
                  (V->getAbsoluteRoot() && V->getAbsoluteRoot()->isAliased())));
    if (ForVR.Known)
      VarRanges[V] = ForVR;
    else
      VarRanges.erase(V);
    forgetRanges(Written);
    for (auto &[A, R] : Bounds)
      VarRanges[A] = R;
    if (!WrittenReal.empty())
      forgetRealBounds(WrittenReal);
    Loops.push_back({SubLatchBB, SubEndBB, Cleanups.size()});
    visitStmt(SubBody);
    Loops.pop_back();
    B.CreateBr(SubLatchBB);

    B.SetInsertPoint(SubLatchBB);
    B.CreateCondBr(B.CreateICmpEQ(I, SubFinal, "for.done"), SubEndBB, SubIncBB);

    B.SetInsertPoint(SubIncBB);
    llvm::Value *One = llvm::ConstantInt::get(I->getType(), 1);
    llvm::Value *Next = Down ? B.CreateSub(I, One, "for.next")
                             : B.CreateAdd(I, One, "for.next");
    I->addIncoming(Next, SubIncBB);
    B.CreateBr(SubLoopBB);
  };

  if (!SplitExcl) {
    EmitForRange(Start, Final, LoopBB, LatchBB, IncBB, EndBB, S->getBody());
  } else {
    auto TruncToVar = [&](llvm::Value *Val64) -> llvm::Value * {
      return Val64->getType() == Start->getType()
                 ? Val64
                 : B.CreateTrunc(Val64, Start->getType());
    };
    llvm::Value *Enter1 = Down ? B.CreateICmpSGT(Start64, ExclK64)
                               : B.CreateICmpSLT(Start64, ExclK64);
    auto *Sub1BB = newBlock("for.sub1");
    auto *Join1BB = newBlock("for.split");
    auto *Sub1LoopBB = newBlock("for.body");
    auto *Sub1LatchBB = newBlock("for.latch");
    auto *Sub1IncBB = newBlock("for.inc");
    B.CreateCondBr(Enter1, Sub1BB, Join1BB);

    B.SetInsertPoint(Sub1BB);
    llvm::Value *SubF64;
    if (Down) {
      llvm::Value *Kp1 = B.CreateAdd(ExclK64, B.getInt64(1));
      SubF64 = B.CreateSelect(B.CreateICmpSGT(Kp1, Final64), Kp1, Final64);
    } else {
      llvm::Value *Km1 = B.CreateSub(ExclK64, B.getInt64(1));
      SubF64 = B.CreateSelect(B.CreateICmpSLT(Km1, Final64), Km1, Final64);
    }
    EmitForRange(Start, TruncToVar(SubF64), Sub1LoopBB, Sub1LatchBB, Sub1IncBB,
                 Join1BB, ExclThenStmt);

    B.SetInsertPoint(Join1BB);
    llvm::Value *Enter2 = Down ? B.CreateICmpSGT(ExclK64, Final64)
                               : B.CreateICmpSLT(ExclK64, Final64);
    auto *Sub2BB = newBlock("for.sub2");
    auto *Sub2LoopBB = newBlock("for.body");
    auto *Sub2LatchBB = newBlock("for.latch");
    auto *Sub2IncBB = newBlock("for.inc");
    B.CreateCondBr(Enter2, Sub2BB, EndBB);

    B.SetInsertPoint(Sub2BB);
    llvm::Value *SubS64;
    if (Down) {
      llvm::Value *Km1 = B.CreateSub(ExclK64, B.getInt64(1));
      SubS64 = B.CreateSelect(B.CreateICmpSLT(Km1, Start64), Km1, Start64);
    } else {
      llvm::Value *Kp1 = B.CreateAdd(ExclK64, B.getInt64(1));
      SubS64 = B.CreateSelect(B.CreateICmpSGT(Kp1, Start64), Kp1, Start64);
    }
    EmitForRange(TruncToVar(SubS64), Final, Sub2LoopBB, Sub2LatchBB, Sub2IncBB,
                 EndBB, ExclThenStmt);
  }

  if (BoundVar) {
    if (HadBoundRange)
      VarRanges[BoundVar] = SavedBoundRange;
    else
      VarRanges.erase(BoundVar);
  }
  if (!WrittenReal.empty())
    forgetRealBounds(WrittenReal);
  if (HaveGrow) {
    ActiveDynGrows.pop_back();
    invalidateDynBase(GrowArr);
  }
  if (PushedForBound) {
    llvm::erase_if(ActiveLengthBounds, [&](const LengthBound &B) {
      return B.Idx == ForBound.Idx && B.Base == ForBound.Base &&
             B.BaseIdx == ForBound.BaseIdx && B.Slack == ForBound.Slack;
    });
  }
  if (Hoisted)
    for (unsigned K = 0; K < Hoists.size(); ++K)
      CheckedBases.pop_back(); // (the loop's own, innermost last)
  invalidateRangeLocalLength(V);
  if (HadRange)
    VarRanges[V] = Saved;
  else
    VarRanges.erase(V);
  for (auto &[A, Old] : OldLoop) {
    if (Old)
      LoopRanges[A] = *Old;
    else
      LoopRanges.erase(A);
  }
  forgetRanges(Written);
  for (auto &[A, R] : Bounds)
    VarRanges[A] = R;

  B.SetInsertPoint(EndBB);
}


//   [hold the collection] lo, hi = its first and last index (i64)
//   if lo > hi goto end
// loop:
//   i = phi [lo, pre], [next, inc]
//   [bind the element variable to element i]; Var := element; Body
// latch:                                    (continue)
//   if i == hi goto end                     (test before stepping)
// inc:
//   next = i + 1; goto loop
// An enumerator: e := Coll.GetEnumerator; while e.MoveNext do begin
// Var := e.Current; Body end, a class's e freed in a finally part.
void CodeGenModule::visitForInStmt(ForInStmt *S){
  // `for var x in`: x's lifetime ends with the loop.
  VarDecl *Var = S->getInlineVar();
  if (Var && Var->hasBlockLifetime())
    emitScoped(Var, [&] { emitForIn(S); });
  else
    emitForIn(S);
}


void CodeGenModule::emitForIn(ForInStmt *S){
  Expr *C = S->getCollection();
  Type *Elem = S->getElementType();
  auto Iteration = [&](llvm::Value *ElemAddr) {
    if (VarDecl *EV = S->getElementVar())
      HandlerVars[EV] = ElemAddr;
    if (S->getStep())
      visitStmt(S->getStep());
    visitStmt(S->getBody());
  };
  auto Indexed = [&](llvm::Value *Lo, llvm::Value *Hi, llvm::Type *ElemTy,
                     llvm::Value *Base, bool ClampHeapAlign = false) {
    emitForInLoop(Lo, Hi, [&](llvm::Value *I, llvm::BasicBlock *) {
      llvm::Value *ElemAddr = B.CreateInBoundsGEP(ElemTy, Base, I, "in.elem");
      if (ClampHeapAlign && alignOf(Elem) > 16)
        AddrAligns[ElemAddr] = 16;
      Iteration(ElemAddr);
    });
  };
  switch (S->getInKind()) {
  case ForInStmt::Invalid:
    return; // (errors were reported)
  case ForInStmt::Enumerator:
    emitForInEnumerator(S);
    return;
  case ForInStmt::Iterator: {
    // Held during the loop (and released after it, which stops it if it
    // has more values: its finally parts run).
    llvm::PointerType *Ptr = B.getPtrTy();
    llvm::Value *It = visitExpr(C);
    B.CreateCall(classRuntime("__pas_gen_addref", B.getVoidTy(), {Ptr}), {It});
    holdResult(It, C->getType());
    auto *CondBB = newBlock("forin.cond");
    auto *BodyBB = newBlock("forin.body");
    auto *EndBB = newBlock("forin.end");
    B.CreateBr(CondBB);
    B.SetInsertPoint(CondBB);
    B.CreateCondBr(emitIteratorNext(It), BodyBB, EndBB);
    B.SetInsertPoint(BodyBB);
    Loops.push_back({CondBB, EndBB, Cleanups.size()});
    Iteration(iteratorValueAddr(It));
    Loops.pop_back();
    B.CreateBr(CondBB);
    B.SetInsertPoint(EndBB);
    return;
  }
  case ForInStmt::Array: {
    auto *AT = llvm::cast<ArrayType>(C->getType());
    llvm::Value *Base = emitAddress(C);
    OrdinalBounds Bd = getOrdinalBounds(AT->getIndexType());
    if (AT->hasBitElements()) { // each element's bits, copied
      Type *ET = AT->getElementType();
      llvm::Value *Tmp = createTemp(memType(ET), "in.bits");
      emitForInLoop(B.getInt64(0), B.getInt64(Bd.Hi - Bd.Lo),
                    [&](llvm::Value *I, llvm::BasicBlock *) {
                      llvm::Value *Bit = B.CreateMul(
                          I, B.getInt64(bitPackedWidth(ET)), "bit");
                      storeScalar(Tmp, bitLoad({Base, Bit, 0, sizeOf(AT), ET}), ET);
                      Iteration(Tmp);
                    });
      return;
    }
    emitForInLoop(B.getInt64(0), B.getInt64(Bd.Hi - Bd.Lo),
                  [&](llvm::Value *I, llvm::BasicBlock *) {
                    Iteration(B.CreateInBoundsGEP(memType(AT), Base,
                                                  {B.getInt64(0), I}, "in.elem"));
                  });
    return;
  }
  case ForInStmt::OpenArray: {
    llvm::Value *Desc = openDescriptor(C);
    llvm::Value *Data = B.CreateLoad(B.getPtrTy(), Desc, "data");
    llvm::Value *Hi = B.CreateSub(openCount(Desc), B.getInt64(1), "in.hi");
    Indexed(B.getInt64(0), Hi, memType(Elem), Data, true);
    return;
  }
  case ForInStmt::Span: {
    llvm::Value *Sp = visitExpr(C);
    llvm::Value *Data = B.CreateExtractValue(Sp, 0, "span.ptr");
    llvm::Value *N = B.CreateExtractValue(Sp, 1, "span.len");
    llvm::Value *Hi = B.CreateSub(N, B.getInt64(1), "in.hi");
    Indexed(B.getInt64(0), Hi, memType(Elem), Data, true);
    return;
  }
  case ForInStmt::DynArray:
  case ForInStmt::AnsiString: {
    // A reference is held during the loop: changing the variable does
    // not change the elements enumerated, as in Free Pascal.
    bool Dyn = S->getInKind() == ForInStmt::DynArray;
    llvm::Value *V = visitExpr(C);
    astrCall(Dyn ? "__pas_dyn_addref" : "__pas_astr_addref", B.getVoidTy(), {V});
    holdResult(V, C->getType());
    llvm::Value *N =
        Dyn ? dynLength(V, C)
            : B.CreateZExt(astrCall("__pas_astr_length", B.getInt32Ty(), {V}),
                           B.getInt64Ty());
    Indexed(B.getInt64(0), B.CreateSub(N, B.getInt64(1), "in.hi"),
            memType(Elem), V, Dyn);
    return;
  }
  case ForInStmt::ShortString: {
    llvm::Value *Base = emitPStr(C); // its characters are 1..length
    llvm::Value *N = B.CreateZExt(B.CreateLoad(B.getInt8Ty(), Base, "length"),
                                  B.getInt64Ty());
    Indexed(B.getInt64(1), N, B.getInt8Ty(), Base);
    return;
  }
  case ForInStmt::StringConst:
    Indexed(B.getInt64(0),
            B.getInt64(static_cast<int64_t>(C->getType()->getStringLength()) - 1),
            B.getInt8Ty(), emitAddress(C));
    return;
  case ForInStmt::Set: {
    // The members in order: the set is evaluated once.
    llvm::Value *V = visitExpr(C);
    int64_t Lo = 0, Hi = -1; // [] has none
    if (Elem) {
      OrdinalBounds Bd = getOrdinalBounds(Elem);
      Lo = std::max<int64_t>(Bd.Lo, 0);
      Hi = std::min<int64_t>(Bd.Hi, setBits(C->getType()) - 1);
    }
    llvm::Value *Slot = Elem ? createTemp(memType(Elem), "in.elem") : nullptr;
    emitForInLoop(B.getInt64(Lo), B.getInt64(Hi),
                  [&](llvm::Value *I, llvm::BasicBlock *Latch) {
                    llvm::Value *Bit = B.CreateTrunc(
                        B.CreateLShr(V, B.CreateZExtOrTrunc(I, V->getType())),
                        B.getInt1Ty(), "in.member");
                    auto *Member = newBlock("forin.member");
                    B.CreateCondBr(Bit, Member, Latch);
                    B.SetInsertPoint(Member);
                    if (Slot)
                      storeScalar(Slot, B.CreateTrunc(I, regType(Elem)), Elem);
                    Iteration(Slot);
                  });
    return;
  }
  case ForInStmt::Ordinals: {
    OrdinalBounds Bd = getOrdinalBounds(Elem);
    llvm::Value *Slot = createTemp(memType(Elem), "in.elem");
    emitForInLoop(B.getInt64(Bd.Lo), B.getInt64(Bd.Hi),
                  [&](llvm::Value *I, llvm::BasicBlock *) {
                    storeScalar(Slot, B.CreateTrunc(I, regType(Elem)), Elem);
                    Iteration(Slot);
                  });
    return;
  }
  }
}


/// for I := Lo to Hi (i64, signed; nothing if Lo > Hi), with break and
/// continue: Fn(I, latch) emits an iteration, which may branch to the
/// latch to skip the rest of it.
void CodeGenModule::emitForInLoop(
    llvm::Value *Lo, llvm::Value *Hi,
    llvm::function_ref<void(llvm::Value *, llvm::BasicBlock *)> Fn){
  auto *LoopBB = newBlock("forin.body");
  auto *LatchBB = newBlock("forin.latch");
  auto *IncBB = newBlock("forin.inc");
  auto *EndBB = newBlock("forin.end");
  B.CreateCondBr(B.CreateICmpSLE(Lo, Hi), LoopBB, EndBB);
  B.SetInsertPoint(LoopBB);
  llvm::PHINode *I = B.CreatePHI(B.getInt64Ty(), 2, "in.index");
  llvm::BasicBlock *InPreBB = B.GetInsertBlock()->getSinglePredecessor();
  I->addIncoming(Lo, InPreBB);
  Loops.push_back({LatchBB, EndBB, Cleanups.size()});
  Fn(I, LatchBB);
  Loops.pop_back();
  B.CreateBr(LatchBB);
  B.SetInsertPoint(LatchBB);
  B.CreateCondBr(B.CreateICmpEQ(I, Hi, "in.done"), EndBB, IncBB);
  B.SetInsertPoint(IncBB);
  I->addIncoming(B.CreateAdd(I, B.getInt64(1), "in.next"), IncBB);
  B.CreateBr(LoopBB);
  B.SetInsertPoint(EndBB);
}


void CodeGenModule::emitForInEnumerator(ForInStmt *S){
  Expr *C = S->getCollection();
  Type *CT = C->getType();
  if (CT->isClass() || CT->isInterface()) {
    llvm::Value *Slot = createTemp(memType(CT), "in.coll");
    B.CreateStore(visitExpr(C), Slot);
    HandlerVars[S->getCollectionVar()] = Slot;
  } else { // a record: its methods get its address
    HandlerVars[S->getCollectionVar()] = emitAddress(C);
  }
  VarDecl *EnumV = S->getEnumeratorVar();
  Type *ET = EnumV->getType();
  if (!ET->isClass() && !ET->isInterface()) {
    HandlerVars[EnumV] = emitAddress(S->getGetEnumerator());
    emitEnumeratorLoop(S);
    return;
  }
  llvm::Value *Slot = createTemp(memType(ET), "in.enum");
  B.CreateStore(visitExpr(S->getGetEnumerator()), Slot);
  HandlerVars[EnumV] = Slot;
  if (!ET->isClass()) {
    emitEnumeratorLoop(S);
    return;
  }
  emitTryFinally([&] { emitEnumeratorLoop(S); }, [&](llvm::Value *) {
    emitFree(B.CreateLoad(B.getPtrTy(), Slot, "enum"));
  });
}


//   while e.MoveNext do begin Var := e.Current; Body end
void CodeGenModule::emitEnumeratorLoop(ForInStmt *S){
  auto *CondBB = newBlock("forin.cond");
  auto *BodyBB = newBlock("forin.body");
  auto *EndBB = newBlock("forin.end");
  B.CreateBr(CondBB);
  B.SetInsertPoint(CondBB);
  B.CreateCondBr(visitExpr(S->getMoveNext()), BodyBB, EndBB);
  B.SetInsertPoint(BodyBB);
  Loops.push_back({CondBB, EndBB, Cleanups.size()});
  if (S->getStep())
    visitStmt(S->getStep());
  visitStmt(S->getBody());
  Loops.pop_back();
  B.CreateBr(CondBB);
  B.SetInsertPoint(EndBB);
}


void CodeGenModule::visitCaseStmt(CaseStmt *S){
  if (S->getLowered()) { // on a string
    visitStmt(S->getLowered());
    return;
  }
  llvm::Value *Sel = visitExpr(S->getSelector());
  auto *SelTy = llvm::cast<llvm::IntegerType>(Sel->getType());
  bool Signed = isSignedOrdinal(S->getSelector()->getType());
  auto *DefaultBB = newBlock("case.default");
  auto *EndBB = newBlock("case.end");
  llvm::SwitchInst *Switch = B.CreateSwitch(Sel, DefaultBB);

  // Ranges (TP) are expanded into switch cases when small; large ones are
  // tested with comparisons in the default block.
  constexpr int64_t MaxExpandedRange = 256;
  struct LargeRange { int64_t Lo, Hi; llvm::BasicBlock *Target; };
  llvm::SmallVector<LargeRange, 4> LargeRanges;

  auto Const = [&](int64_t V) {
    return llvm::ConstantInt::get(SelTy, static_cast<uint64_t>(V), Signed);
  };

  for (CaseArm *Arm : S->getArms()) {
    auto *ArmBB = newBlock("case.arm");
    for (CaseLabel *L : Arm->getLabels()) {
      // (the number of values less one; unsigned for qword's labels)
      uint64_t Span = static_cast<uint64_t>(L->HiValue) -
                      static_cast<uint64_t>(L->LoValue);
      if (Span >= static_cast<uint64_t>(MaxExpandedRange)) {
        LargeRanges.push_back({L->LoValue, L->HiValue, ArmBB});
        continue;
      }
      for (uint64_t K = 0; K <= Span; ++K)
        Switch->addCase(
            Const(static_cast<int64_t>(static_cast<uint64_t>(L->LoValue) + K)),
            ArmBB);
    }
    B.SetInsertPoint(ArmBB);
    visitStmt(Arm->getBody());
    B.CreateBr(EndBB);
  }

  B.SetInsertPoint(DefaultBB);
  for (const LargeRange &R : LargeRanges) {
    llvm::Value *AboveLo =
        Signed ? B.CreateICmpSGE(Sel, Const(R.Lo)) : B.CreateICmpUGE(Sel, Const(R.Lo));
    llvm::Value *BelowHi =
        Signed ? B.CreateICmpSLE(Sel, Const(R.Hi)) : B.CreateICmpULE(Sel, Const(R.Hi));
    llvm::Value *InRange = B.CreateAnd(AboveLo, BelowHi);
    auto *NextBB = newBlock("case.range");
    B.CreateCondBr(InRange, R.Target, NextBB);
    B.SetInsertPoint(NextBB);
  }
  if (S->hasElse()) {
    emitSequence(S->getElseBody());
    B.CreateBr(EndBB);
  } else if (LangOpts.Mode == LangMode::ISO) {
    // ISO 7185 6.8.3.5: it is an error if no label equals the selector.
    emitRuntimeError("no 'case' label matches the selector value",
                     S->getBeginLoc());
  } else {
    B.CreateBr(EndBB); // Turbo/FPC: do nothing
  }

  B.SetInsertPoint(EndBB);
}


void CodeGenModule::visitLabeledStmt(LabeledStmt *S){
  llvm::BasicBlock *BB = labelBlock(S->getDecl());
  B.CreateBr(BB);
  B.SetInsertPoint(BB);
  visitStmt(S->getBody());
}


void CodeGenModule::visitGotoStmt(GotoStmt *S){
  LabelDecl *L = S->getDecl();
  if (L->getOwner() == CurRoutine) {
    B.CreateBr(labelBlock(L));
  } else {
    // Non-local: unwind to the owner's activation with _longjmp.
    RoutineDecl *Owner = L->getOwner();
    llvm::Value *Buf =
        Owner ? B.CreateStructGEP(FrameTypes[Owner], framePtrFor(Owner),
                                  JmpBufSlots[Owner])
              : static_cast<llvm::Value *>(MainJmpBuf);
    B.CreateCall(RT.LongJmp, {Buf, B.getInt32(L->getIndex())});
    B.CreateUnreachable();
  }
  B.SetInsertPoint(newBlock("after.goto")); // unreachable code follows
}


//===--------------------------------------------------------------------===//
// Exceptions (objfpc)
//===--------------------------------------------------------------------===//

/// PasExcFrame (runtime/include/pascalrt.h): prev, object, where,
/// address, jmp_buf.
llvm::StructType *CodeGenModule::excFrameType(){
  return llvm::StructType::get(B.getPtrTy(), B.getPtrTy(), B.getPtrTy(),
                               B.getPtrTy(), jmpBufType());
}


/// The runtime's exception entry points, declared when first used.
llvm::FunctionCallee CodeGenModule::excRuntime(llvm::StringRef Name){
  llvm::Type *Ptr = B.getPtrTy();
  llvm::Type *Void = B.getVoidTy();
  bool NoReturn = false;
  llvm::FunctionCallee F;
  if (Name == "__pas_raise_assert" || Name == "__pas_assert_failed") {
    F = classRuntime(Name, Void, {Ptr, Ptr});
    llvm::cast<llvm::Function>(F.getCallee())->addFnAttr(llvm::Attribute::Cold);
    NoReturn = true;
  } else if (Name == "__pas_raise_divzero" || Name == "__pas_raise_overflow") {
    F = classRuntime(Name, Void, {Ptr});
    llvm::cast<llvm::Function>(F.getCallee())->addFnAttr(llvm::Attribute::Cold);
    NoReturn = true;
  } else if (Name == "__pas_raise" || Name == "__pas_reraise_free") {
    F = classRuntime(Name, Void, {Ptr, Ptr});
    NoReturn = true;
  } else if (Name == "__pas_raise_at") {
    F = classRuntime(Name, Void, {Ptr, Ptr, Ptr});
    NoReturn = true;
  } else {
    // __pas_exc_pop, __pas_free_object, __pas_reraise
    F = classRuntime(Name, Void, {Ptr});
    NoReturn = Name == "__pas_reraise";
  }
  if (NoReturn)
    llvm::cast<llvm::Function>(F.getCallee())
        ->addFnAttr(llvm::Attribute::NoReturn);
  return F;
}


/// Pushes a new PasExcFrame and calls _setjmp on it: an exception raised
/// to the frame continues at Landing, the protected code in a new block
/// named BodyName, or in Body if given (the insertion point). Returns
/// the frame.
llvm::Value *CodeGenModule::emitProtect(llvm::BasicBlock *Landing, const llvm::Twine &BodyName,
                         llvm::BasicBlock *Body){
  llvm::Value *F = createTemp(excFrameType(), "excframe");
  B.CreateCall(excRuntime("__pas_exc_push"), {F});
  llvm::Value *R = B.CreateCall(
      RT.SetJmp, {B.CreateStructGEP(excFrameType(), F, 4)}, "jmp");
  if (!Body)
    Body = newBlock(BodyName);
  B.CreateCondBr(B.CreateICmpNE(R, B.getInt32(0)), Landing, Body);
  B.SetInsertPoint(Body);
  return F;
}


/// Branches to Target (exit, break, continue), leaving the Cleanups
/// above Depth on the way.
void CodeGenModule::emitJump(llvm::BasicBlock *Target, size_t Depth){
  for (size_t I = Cleanups.size(); I > Depth; --I) {
    Cleanup &C = Cleanups[I - 1];
    B.CreateCall(excRuntime("__pas_exc_pop"), {C.Frame});
    if (C.K == Cleanup::Handler) {
      B.CreateCall(excRuntime("__pas_free_object"), {C.Object});
    } else if (C.K == Cleanup::Finally) {
      B.CreateStore(B.getInt32(2 + C.Exits.size()), C.State);
      auto *Cont = newBlock("finally.cont");
      C.Exits.push_back(Cont);
      B.CreateBr(C.FinallyBB);
      B.SetInsertPoint(Cont);
    }
  }
  B.CreateBr(Target);
}


void CodeGenModule::visitTryStmt(TryStmt *S){
  if (S->isFinally()) {
    emitTryFinally(S);
    return;
  }
  //   push F; if (_setjmp(F)) goto except;  body; pop F; goto end
  // except:
  //   exc = F.object; push H; if (_setjmp(H)) goto escape
  //   if (exc is C1) { E1 := exc; handler1; pop H; free exc; goto end } ...
  //   [else part; pop H; free exc; goto end]  or  pop H; reraise F
  // escape: (an exception left a handler) free exc unless it is the one
  //   raised; reraise it
  auto *Except = newBlock("try.except");
  auto *End = newBlock("try.end");
  llvm::Value *F = emitProtect(Except, "try.body");
  Cleanups.emplace_back(Cleanup::TryBody, F);
  emitSequence(S->getBody());
  Cleanups.pop_back();
  B.CreateCall(excRuntime("__pas_exc_pop"), {F});
  B.CreateBr(End);

  B.SetInsertPoint(Except);
  llvm::Value *Obj = B.CreateLoad(
      B.getPtrTy(), B.CreateStructGEP(excFrameType(), F, 1), "exc");
  auto *Escape = newBlock("handler.raise");
  llvm::Value *H = emitProtect(Escape, "handler.match");
  Cleanups.emplace_back(Cleanup::Handler, H, Obj);
  HandledFrames.push_back(F);
  auto Done = [&] { // a handler ran to its end
    B.CreateCall(excRuntime("__pas_exc_pop"), {H});
    B.CreateCall(excRuntime("__pas_free_object"), {Obj});
    B.CreateBr(End);
  };
  for (ExceptHandler *Handler : S->getHandlers()) {
    llvm::Value *HandlerVMT = B.CreateLoad(B.getPtrTy(), Obj, "vmt");
    llvm::Value *Is = classIsVMT(HandlerVMT, Handler->getClass());
    auto *Do = newBlock("handler.do");
    auto *Next = newBlock("handler.next");
    B.CreateCondBr(Is, Do, Next);
    B.SetInsertPoint(Do);
    if (VarDecl *V = Handler->getVar()) {
      llvm::Value *Slot = createTemp(B.getPtrTy(), V->getName().Name);
      B.CreateStore(Obj, Slot);
      HandlerVars[V] = Slot;
    }
    visitStmt(Handler->getBody());
    Done();
    B.SetInsertPoint(Next);
  }
  if (S->catchesAll()) {
    emitSequence(S->getExceptBody());
    Done();
  } else { // no handler matches: on to the next try statement
    B.CreateCall(excRuntime("__pas_exc_pop"), {H});
    B.CreateCall(excRuntime("__pas_reraise"), {F});
    B.CreateUnreachable();
  }
  HandledFrames.pop_back();
  Cleanups.pop_back();

  B.SetInsertPoint(Escape);
  B.CreateCall(excRuntime("__pas_reraise_free"), {H, Obj});
  B.CreateUnreachable();
  B.SetInsertPoint(End);
}


//   push F; if (_setjmp(F)) goto raised;  body; pop F; state = 0
// finally:
//   finally part
//   switch (state) { 0: end; 1: reraise F; 2 + k: exit k (exit, break or
//     continue out of the body) }
// raised: state = 1; goto finally
void CodeGenModule::emitTryFinally(TryStmt *S){
  emitTryFinally(
      [&] { emitSequence(S->getBody()); },
      [&](llvm::Value *) { emitSequence(S->getFinallyBody()); });
}


/// The finally part of a routine with owned variables: frees their
/// objects, the last declared first. A destructor's exception does not
/// stop the others; the first one is raised afterwards, unless an
/// exception is already leaving the routine (State 1), which goes on.
void CodeGenModule::emitFreeOwned(llvm::ArrayRef<VarDecl *> Owned, llvm::Value *State){
  llvm::Type *Ptr = B.getPtrTy();
  llvm::StructType *PendingTy = llvm::StructType::get(Ptr, Ptr, Ptr);
  llvm::Value *Pending = createTemp(PendingTy, "owned.exc");
  B.CreateStore(llvm::Constant::getNullValue(PendingTy), Pending);
  for (VarDecl *V : llvm::reverse(Owned))
    B.CreateCall(classRuntime("__pas_owned_free", B.getVoidTy(), {Ptr, Ptr}),
                 {varAddress(V), Pending});
  llvm::Value *Raised = B.CreateICmpEQ(
      B.CreateLoad(B.getInt32Ty(), State, "state"), B.getInt32(1), "raised");
  B.CreateCall(classRuntime("__pas_owned_done", B.getVoidTy(),
                            {Ptr, B.getInt32Ty()}),
               {Pending, B.CreateZExt(Raised, B.getInt32Ty())});
}


/// FinallyPart is given the state's variable: 0 after the body's normal
/// end, 1 after an exception, 2 + k after an exit, break or continue.
void CodeGenModule::emitTryFinally(llvm::function_ref<void()> Body,
                    llvm::function_ref<void(llvm::Value *)> FinallyPart){
  auto *Raised = newBlock("finally.raise");
  auto *Finally = newBlock("finally");
  auto *End = newBlock("try.end");
  llvm::Value *State = createTemp(B.getInt32Ty(), "finally.state");
  llvm::Value *F = emitProtect(Raised, "try.body");
  Cleanups.emplace_back(Cleanup::Finally, F, nullptr, State, Finally);
  Body();
  llvm::SmallVector<llvm::BasicBlock *, 2> Exits =
      std::move(Cleanups.back().Exits);
  Cleanups.pop_back();
  B.CreateCall(excRuntime("__pas_exc_pop"), {F});
  B.CreateStore(B.getInt32(0), State);
  B.CreateBr(Finally);

  B.SetInsertPoint(Raised);
  B.CreateStore(B.getInt32(1), State);
  B.CreateBr(Finally);

  B.SetInsertPoint(Finally);
  FinallyPart(State);
  auto *Reraise = newBlock("finally.reraise");
  llvm::SwitchInst *SW =
      B.CreateSwitch(B.CreateLoad(B.getInt32Ty(), State, "state"), End);
  SW->addCase(B.getInt32(1), Reraise);
  for (size_t K = 0; K < Exits.size(); ++K)
    SW->addCase(B.getInt32(2 + K), Exits[K]);
  B.SetInsertPoint(Reraise);
  B.CreateCall(excRuntime("__pas_reraise"), {F});
  B.CreateUnreachable();
  B.SetInsertPoint(End);
}


/// "file:line:col" for the runtime's exception functions, or null.
llvm::Value *CodeGenModule::whereText(SourceLocation L){
  std::string Where = where(L);
  if (Where.empty())
    return llvm::ConstantPointerNull::get(B.getPtrTy());
  return B.CreateGlobalString(Where.substr(4), ".where");
}


/// if (Cond) integer division by zero: a runtime error, or (objfpc) an
/// EDivByZero exception, as in Free Pascal with SysUtils.
void CodeGenModule::emitDivZeroCheck(llvm::Value *Cond, SourceLocation L){
  if (!LangOpts.ObjKeywords || provedHere("division by zero", L)) {
    emitRuntimeCheck(Cond, "division by zero", L);
    return;
  }
  if (auto *C = llvm::dyn_cast<llvm::ConstantInt>(Cond); C && C->isZero())
    return; // provably fine
  if (elidedHere("division by zero", L))
    return;
  auto *ErrBB = newBlock("rt.error");
  auto *ContBB = newBlock("rt.ok");
  llvm::MDBuilder MDB(M.getContext());
  B.CreateCondBr(Cond, ErrBB, ContBB, MDB.createUnlikelyBranchWeights());
  B.SetInsertPoint(ErrBB);
  B.CreateCall(excRuntime("__pas_raise_divzero"), {whereText(L)});
  B.CreateUnreachable();
  B.SetInsertPoint(ContBB);
}


/// ExceptAddr: the address of the exception the innermost enclosing
/// handler handles (the frame it was raised to), nil outside handlers.
llvm::Value *CodeGenModule::exceptAddr(){
  if (HandledFrames.empty())
    return llvm::ConstantPointerNull::get(B.getPtrTy());
  return B.CreateLoad(
      B.getPtrTy(),
      B.CreateStructGEP(excFrameType(), HandledFrames.back(), 3),
      "exceptaddr");
}


void CodeGenModule::visitRaiseStmt(RaiseStmt *S){
  if (S->isReraise()) {
    B.CreateCall(excRuntime("__pas_reraise"), {HandledFrames.back()});
  } else if (S->getAddress()) {
    // Free Pascal's order: the frame (only evaluated), the address, the
    // object.
    if (S->getFrame())
      visitExpr(S->getFrame());
    llvm::Value *Addr = visitExpr(S->getAddress());
    llvm::Value *Obj = visitExpr(S->getObject());
    B.CreateCall(excRuntime("__pas_raise_at"),
                 {Obj, whereText(S->getBeginLoc()), Addr});
  } else {
    llvm::Value *Obj = visitExpr(S->getObject());
    B.CreateCall(excRuntime("__pas_raise"), {Obj, whereText(S->getBeginLoc())});
  }
  B.CreateUnreachable();
  B.SetInsertPoint(newBlock("after.raise")); // unreachable code follows
}


void CodeGenModule::visitWithStmt(WithStmt *S){
  // The record designators are evaluated once, on entry (ISO 6.8.3.10).
  // An object (objfpc) is evaluated, a record's address taken.
  for (WithContext *W : S->getRecords())
    WithAddrs[W] = W->Record->getType()->isClass() ? emitObject(W->Record)
                                                   : emitAddress(W->Record);
  visitStmt(S->getBody());
}


//===--------------------------------------------------------------------===//
// Expressions (scalar values in register representation)
//===--------------------------------------------------------------------===//

llvm::Value *CodeGenModule::visitIntegerLiteralExpr(IntegerLiteralExpr *E){
  llvm::Value *V =
      llvm::ConstantInt::get(regType(E->getType()), E->getValue());
  if (isSignedOrdinal(E->getType()))
    noteRange(V, {true, static_cast<int64_t>(E->getValue()),
                  static_cast<int64_t>(E->getValue())});
  return V;
}


llvm::Value *CodeGenModule::visitRealLiteralExpr(RealLiteralExpr *E){
  return llvm::ConstantFP::get(B.getDoubleTy(), E->getValue());
}


llvm::Value *CodeGenModule::visitStringLiteralExpr(StringLiteralExpr *E){
  // Longer strings are aggregates and go through emitAddress.
  if (E->isWideCharLiteral())
    return B.getInt16(static_cast<uint16_t>(E->getWideCode()));
  assert(E->isCharLiteral() && "string values are handled by address");
  return B.getInt8(static_cast<uint8_t>(E->getValue()[0]));
}


llvm::Value *CodeGenModule::visitNameRefExpr(NameRefExpr *E){
  Decl *D = E->getDecl();
  if (auto *P = llvm::dyn_cast<PropertyDecl>(D)) {
    if (P->isClassProperty())
      return emitPropertyRead(P, nullptr, nullptr);
    WithContext *W = E->getWith();
    return emitPropertyRead(P, withBase(W), W->Record->getType());
  }
  if (auto *R = llvm::dyn_cast<RoutineDecl>(D); R && R->isStatic())
    return emitCall(R, {}); // a record's static method
  if (auto *R = llvm::dyn_cast<RoutineDecl>(D); R && R->isMethod())
    return emitMethodCall(R, withBase(E->getWith()), {}, /*Inherited=*/false,
                          E->getBeginLoc(), withIsClass(E->getWith()));
  if (auto *TD = llvm::dyn_cast<TypeDecl>(D)) // a class as a value
    return vmtOf(llvm::cast<ClassType>(TD->getType()));
  if (E->getType()->isShortString() &&
      (llvm::isa<VarDecl>(D) || llvm::isa<FieldDecl>(D)))
    return emitAddress(E);
  if (auto *V = llvm::dyn_cast<VarDecl>(D);
      V && llvm::isa_and_nonnull<RoutineType>(V->getType())) {
    if (llvm::isa<RoutineType>(E->getType())) // the value itself (TP)
      return B.CreateLoad(memType(V->getType()), varAddress(V));
    return emitIndirectCall(V, {}); // parameterless functional parameter
  }
  if (isBitPackedComponent(E))
    return bitLoad(E);
  if (const DynCopy *C = dynCopyOf(E))
    return B.CreateLoad(B.getPtrTy(), C->Data, E->getName().Name);
  if (llvm::isa<VarDecl>(D) || llvm::isa<FieldDecl>(D)) {
    llvm::Value *V = loadScalar(emitAddress(E), E->getType(), E->getName().Name,
                                !isAliasedExpr(E));
    if (auto *VD = llvm::dyn_cast<VarDecl>(D)) {
      auto It = VarRanges.find(VD);
      if (It != VarRanges.end())
        noteRange(V, It->second);
      auto FIt = VarFloatBounds.find(VD);
      if (FIt != VarFloatBounds.end())
        noteFloatBound(V, FIt->second);
    }
    return V;
  }
  if (auto *R = llvm::dyn_cast<RoutineDecl>(D))
    return emitCall(R, {}); // parameterless function
  if (auto *BD = llvm::dyn_cast<BuiltinDecl>(D)) {
    if (BD->getBuiltinKind() == BuiltinKind::ParamCount)
      return B.CreateCall(RT.ParamCount, {}, "paramcount");
    if (BD->getBuiltinKind() == BuiltinKind::ExceptAddr)
      return exceptAddr();
    return emitFileQuery(BD->getBuiltinKind(), nullptr); // eof / eoln
  }
  auto *C = llvm::cast<ConstDecl>(D);
  const ConstValue &V = C->getValue();
  if (V.K == ConstValue::Real)
    return llvm::ConstantFP::get(B.getDoubleTy(), V.RealVal);
  llvm::Value *R = llvm::ConstantInt::get(regType(C->getType()),
                                          static_cast<uint64_t>(V.Int), true);
  if (isSignedOrdinal(C->getType()))
    noteRange(R, {true, V.Int, V.Int});
  return R;
}


/// move p: p's object; p is nil afterwards.
llvm::Value *CodeGenModule::visitMoveExpr(MoveExpr *E){
  bool NoHold = NoHoldDynResult;
  NoHoldDynResult = false;
  llvm::Value *Slot = emitAddress(E->getOperand());
  if (containsMoveOnly(E->getType())) { // a moveonly value: the place is
    Type *T = E->getType();             // left zeroed
    llvm::Value *Tmp = newRecordTemp(memType(T), T);
    copyAggregate(Tmp, Slot, T);
    emitZeroInit(Slot, T);
    setTempLive(Tmp);
    return Tmp;
  }
  llvm::Value *Obj = B.CreateLoad(B.getPtrTy(), Slot, "moved");
  B.CreateStore(llvm::ConstantPointerNull::get(B.getPtrTy()), Slot);
  if (E->getType()->isClass()) // (it has no owner now)
    B.CreateCall(classRuntime("__pas_owned_moved", B.getVoidTy(),
                              {B.getPtrTy()}),
                 {Obj});
  if (E->getType()->isDynArray()) // (its reference, held to the statement's end)
    return takeOrHoldDyn(Obj, E->getType(), NoHold);
  return Obj;
}


llvm::Value *CodeGenModule::visitUnaryExpr(UnaryExpr *E){
  if (E->getOp() == UnaryOp::Old) { // the value kept at entry
    auto *Slot = llvm::cast<llvm::AllocaInst>(OldSlots.lookup(E));
    return B.CreateLoad(Slot->getAllocatedType(), Slot, "old");
  }
  if (RoutineDecl *Op = E->getOperator()) // a record's class operator
    return emitCall(Op, {E->getOperand()});
  llvm::Value *V = visitExpr(E->getOperand());
  Type *T = E->getType();
  if (T->isIntegerLike()) // promoted operand (byte -> integer, ...)
    V = convertOrdinal(V, E->getOperand()->getType(), T);
  switch (E->getOp()) {
  case UnaryOp::Old:
    llvm_unreachable("old() handled above");
  case UnaryOp::Plus:
    return V;
  case UnaryOp::Minus:
    if (T->isReal())
      return B.CreateFNeg(V, "neg");
    return emitCheckedArith(BinaryOp::Sub, isSignedOrdinal(T), intConst(V, 0),
                            V, E->getOpLoc(), "neg");
  case UnaryOp::Not:
    // a vector of booleans: lanes of 0 and 1
    if (auto *VT = llvm::dyn_cast<VectorType>(T);
        VT && VT->getElementType()->getBase()->isBoolean())
      return B.CreateXor(V, llvm::ConstantInt::get(V->getType(), 1), "not");
    return B.CreateNot(V, "not");
  }
  llvm_unreachable("bad unary op");
}


/// vector[N] of T: a comparison lane by lane (a vector of booleans, lanes
/// of 0 and 1), or and/or/xor of the lanes; a scalar operand is
/// broadcast to every lane.
llvm::Value *CodeGenModule::emitVectorLanes(BinaryExpr *E){
  Type *LT = E->getLHS()->getType(), *RTy = E->getRHS()->getType();
  auto *OT = llvm::cast<VectorType>(LT->isVector() ? LT : RTy);
  Type *ET = OT->getElementType();
  llvm::Type *LaneTy = memType(ET);
  auto Operand = [&](Expr *X) -> llvm::Value * {
    llvm::Value *V = visitExpr(X);
    if (X->getType()->isVector())
      return V;
    if (ET->isReal())
      V = toReal(V, X->getType(), ET);
    else
      V = B.CreateZExtOrTrunc(convertOrdinal(V, X->getType(), ET), LaneTy);
    return B.CreateVectorSplat(lanesOf(OT), V, "splat");
  };
  llvm::Value *L = Operand(E->getLHS());
  llvm::Value *R = Operand(E->getRHS());
  BinaryOp Op = E->getOp();
  switch (Op) {
  case BinaryOp::And: return B.CreateAnd(L, R, "ve.and");
  case BinaryOp::Or: return B.CreateOr(L, R, "ve.or");
  case BinaryOp::Xor: return B.CreateXor(L, R, "ve.xor");
  default: break;
  }
  llvm::Value *C;
  if (ET->isReal()) {
    llvm::CmpInst::Predicate P =
        Op == BinaryOp::Eq ? llvm::CmpInst::FCMP_OEQ
        : Op == BinaryOp::Ne ? llvm::CmpInst::FCMP_UNE
        : Op == BinaryOp::Lt ? llvm::CmpInst::FCMP_OLT
        : Op == BinaryOp::Le ? llvm::CmpInst::FCMP_OLE
        : Op == BinaryOp::Gt ? llvm::CmpInst::FCMP_OGT
                             : llvm::CmpInst::FCMP_OGE;
    C = B.CreateFCmp(P, L, R, "ve.cmp");
  } else {
    bool S = isSignedOrdinal(ET);
    llvm::CmpInst::Predicate P =
        Op == BinaryOp::Eq ? llvm::CmpInst::ICMP_EQ
        : Op == BinaryOp::Ne ? llvm::CmpInst::ICMP_NE
        : Op == BinaryOp::Lt ? (S ? llvm::CmpInst::ICMP_SLT : llvm::CmpInst::ICMP_ULT)
        : Op == BinaryOp::Le ? (S ? llvm::CmpInst::ICMP_SLE : llvm::CmpInst::ICMP_ULE)
        : Op == BinaryOp::Gt ? (S ? llvm::CmpInst::ICMP_SGT : llvm::CmpInst::ICMP_UGT)
                             : (S ? llvm::CmpInst::ICMP_SGE : llvm::CmpInst::ICMP_UGE);
    C = B.CreateICmp(P, L, R, "ve.cmp");
  }
  return B.CreateZExt(C, memType(E->getType()), "ve.mask");
}


llvm::Value *CodeGenModule::visitBinaryExpr(BinaryExpr *E){
  if (NameRefExpr *Ref = E->getConstRef()) // 'a' + 'b': a constant
    return visitExpr(Ref);
  BinaryOp Op = E->getOp();
  if (RoutineDecl *ClassOp = E->getOperator()) { // a record's operator
    llvm::Value *V = emitCall(ClassOp, {E->getLHS(), E->getRHS()});
    return E->isNegated() ? B.CreateNot(V, "ne") : V;
  }
  if (Op == BinaryOp::Is || Op == BinaryOp::As)
    return emitIsAs(E);
  if ((Op == BinaryOp::And || Op == BinaryOp::Or) && E->getType()->isBoolean())
    return emitShortCircuit(E);
  if (E->getType()->isAnsiString()) {
    // (a + b) + c, the characters of all three joined in one allocation
    // (optimization3.md item 7): __pas_astr_join reads its pieces before
    // the fresh buffer is written, so no piece can be it. The middle
    // piece may be a character: an own byte, instead of a fresh string.
    bool NoHold = NoHoldAnsiResult;
    NoHoldAnsiResult = false;
    if (auto *BLHS = llvm::dyn_cast<BinaryExpr>(E->getLHS());
        BLHS && BLHS->getOp() == BinaryOp::Add &&
        BLHS->getType()->isAnsiString() &&
        (BLHS->getRHS()->getType()->isAnsiString() ||
         BLHS->getRHS()->getType()->isCharLike())) {
      llvm::Value *A = emitAnsi(BLHS->getLHS());
      llvm::Value *M = nullptr, *N = nullptr;
      if (BLHS->getRHS()->getType()->isAnsiString()) {
        M = emitAnsi(BLHS->getRHS());
        N = B.CreateZExt(astrCall("__pas_astr_length", B.getInt32Ty(), {M}),
                         B.getInt64Ty());
      } else {
        M = emitCharPiece(BLHS->getRHS());
        N = B.getInt64(1);
      }
      llvm::Value *C = emitAnsi(E->getRHS());
      return takeOrHoldAnsi(
          astrCall("__pas_astr_join", B.getPtrTy(), {A, M, N, C}), NoHold);
    }
    // c + s and s + c, with the character on its own byte and the
    // string's or the empty end's characters as the nil side of the
    // join (item 7): one allocation, where a fresh one-character
    // string and a concat were two.
    if (E->getLHS()->getType()->isCharLike() &&
        E->getRHS()->getType()->isAnsiString()) {
      llvm::Value *M = emitCharPiece(E->getLHS());
      llvm::Value *C = emitAnsi(E->getRHS());
      return takeOrHoldAnsi(
          astrCall("__pas_astr_join", B.getPtrTy(),
                   {llvm::ConstantPointerNull::get(B.getPtrTy()), M,
                    B.getInt64(1), C}),
          NoHold);
    }
    if (E->getLHS()->getType()->isAnsiString() &&
        E->getRHS()->getType()->isCharLike()) {
      llvm::Value *L = emitAnsi(E->getLHS());
      llvm::Value *M = emitCharPiece(E->getRHS());
      return takeOrHoldAnsi(
          astrCall("__pas_astr_join", B.getPtrTy(),
                   {L, M, B.getInt64(1),
                    llvm::ConstantPointerNull::get(B.getPtrTy())}),
          NoHold);
    }
    llvm::Value *L = emitAnsi(E->getLHS());
    llvm::Value *R = emitAnsi(E->getRHS());
    return takeOrHoldAnsi(astrCall("__pas_astr_concat", B.getPtrTy(), {L, R}),
                          NoHold);
  }
  if (E->getType()->isShortString()) { // Turbo/FPC concatenation
    llvm::Value *Tmp = newStringTemp();
    B.CreateCall(RT.StrConcat,
                 {Tmp, emitPStr(E->getLHS()), emitPStr(E->getRHS())});
    return Tmp;
  }
  if (E->getType()->isVector() &&
      (isRelational(Op) || Op == BinaryOp::And || Op == BinaryOp::Or ||
       Op == BinaryOp::Xor))
    return emitVectorLanes(E);
  if (isRelational(Op))
    return emitCompare(E);

  Type *LT = E->getLHS()->getType(), *RTy = E->getRHS()->getType();
  llvm::Value *L = visitExpr(E->getLHS());
  llvm::Value *R = visitExpr(E->getRHS());

  // Turbo/FPC pointer arithmetic, in units of what is pointed to.
  if (auto *PT = llvm::dyn_cast<PointerType>(E->getType())) {
    if (!LT->isPointer()) { // n + p
      llvm::Value *N = toI64(L, LT);
      if (pointerMathChecked(E->getOpLoc()))
        emitPointerAddCheck(PT, R, N, E->getOpLoc());
      return B.CreateGEP(pointeeMemType(PT), R, N, "ptr.add");
    }
    llvm::Value *N = toI64(R, RTy);
    if (Op == BinaryOp::Sub)
      N = B.CreateNeg(N);
    if (pointerMathChecked(E->getOpLoc()))
      emitPointerAddCheck(PT, L, N, E->getOpLoc());
    return B.CreateGEP(pointeeMemType(PT), L, N, "ptr.add");
  }
  if (auto *PT = llvm::dyn_cast<PointerType>(LT)) { // p - q
    // (instructions even for constant addresses: the self-hosted compiler
    // writes the same)
    if (pointerMathChecked(E->getOpLoc()))
      emitPointerDiffCheck(L, R, E->getOpLoc());
    llvm::Value *LI = B.Insert(llvm::CastInst::Create(
        llvm::Instruction::PtrToInt, L, B.getInt64Ty()));
    llvm::Value *RI = B.Insert(llvm::CastInst::Create(
        llvm::Instruction::PtrToInt, R, B.getInt64Ty()));
    llvm::Value *Diff = B.CreateSub(LI, RI, "ptr.diff");
    uint64_t Size = DL.getTypeAllocSize(pointeeMemType(PT));
    return Size > 1 ? B.CreateSDiv(Diff, B.getInt64(Size), "ptr.count") : Diff;
  }

  if (E->getType()->isSet()) {
    // (the result has the larger of the two representations)
    L = convertSet(L, LT, E->getType());
    R = convertSet(R, RTy, E->getType());
    switch (Op) {
    case BinaryOp::Add: return B.CreateOr(L, R, "union");
    case BinaryOp::Mul: return B.CreateAnd(L, R, "intersection");
    default:            return B.CreateAnd(L, B.CreateNot(R), "difference");
    }
  }

  if (E->getType()->isReal()) {
    L = toReal(L, LT, E->getType());
    R = toReal(R, RTy, E->getType());
    FloatBound FL = floatBoundOfValue(L), FR = floatBoundOfValue(R);
    switch (Op) {
    case BinaryOp::Add: {
      llvm::Value *Res = B.CreateFAdd(L, R, "add");
      if (FL.NonNegOrNaN && FR.NonNegOrNaN) {
        double MP = std::max(FL.MinPos, FR.MinPos);
        noteFloatBound(Res, {true, MP > 0.0, MP});
      }
      return Res;
    }
    case BinaryOp::Sub: return B.CreateFSub(L, R, "sub");
    case BinaryOp::Mul: {
      llvm::Value *Res = B.CreateFMul(L, R, "mul");
      VarDecl *VA = PinAnalysis::plainAssignTarget(E->getLHS());
      VarDecl *VB = PinAnalysis::plainAssignTarget(E->getRHS());
      bool SameVar = VA && VA == VB && VA->getOwner() == CurRoutine &&
                     !VA->isAliased() && !VA->isCaptured() &&
                     !VA->getAbsolute() && !VA->getAbsoluteRoot() &&
                     !VA->isVarParam() && !VA->isOutParam() &&
                     VA->getType() && VA->getType()->isReal();
      FloatBound Out;
      Out.NonNegOrNaN = (L == R) || SameVar ||
                        (FL.NonNegOrNaN && FR.NonNegOrNaN);
      if (FL.MinPos > 0.0 && FR.MinPos > 0.0) {
        double P = FL.MinPos * FR.MinPos;
        if (P > 0.0) {
          Out.MinPos = P;
          Out.NonZero = true;
        }
      }
      noteFloatBound(Res, Out);
      return Res;
    }
    case BinaryOp::RealDiv: {
      if (rangeChecks(E->getOpLoc()) && !(FR.NonZero || FR.MinPos > 0.0))
        emitRuntimeCheck(
            B.CreateFCmpOEQ(R, llvm::ConstantFP::get(R->getType(), 0.0)),
            "division by zero", E->getOpLoc());
      llvm::Value *Res = B.CreateFDiv(L, R, "div");
      if (FL.NonNegOrNaN && FR.NonNegOrNaN)
        noteFloatBound(Res, {true, false, 0.0});
      return Res;
    }
    default: llvm_unreachable("not a real operator");
    }
  }

  // vector[N] of T (llvm-23.md LB-6): elementwise, without the per-lane
  // overflow checks (LLVM's vectors have no checked add/sub/mul).
  if (auto *VT = llvm::dyn_cast<VectorType>(E->getType())) {
    // The scalar operand of a vector-scalar op: broadcast to the lanes.
    auto Broadcast = [&](llvm::Value *V, Type *T) -> llvm::Value * {
      if (llvm::isa<VectorType>(T))
        return V;
      Type *ET = VT->getElementType();
      V = ET->isReal() ? toReal(V, T, ET) : convertOrdinal(V, T, ET);
      return B.CreateVectorSplat(lanesOf(VT), V, "splat");
    };
    L = Broadcast(L, LT);
    R = Broadcast(R, RTy);
    bool RealLane = VT->getElementType()->isReal();
    switch (Op) {
    case BinaryOp::Add:
      return RealLane ? B.CreateFAdd(L, R, "ve.add")
                      : B.CreateAdd(L, R, "ve.add");
    case BinaryOp::Sub:
      return RealLane ? B.CreateFSub(L, R, "ve.sub")
                      : B.CreateSub(L, R, "ve.sub");
    case BinaryOp::Mul:
      return RealLane ? B.CreateFMul(L, R, "ve.mul")
                      : B.CreateMul(L, R, "ve.mul");
    default:
      llvm_unreachable("operator rejected by Sema");
    }
  }

  SourceLocation Loc = E->getOpLoc();
  // Integer operators: both operands in the operand type chosen by Sema.
  bool Signed = true;
  if (Type *OpTy = E->getOperandType()) {
    L = convertOrdinal(L, LT, OpTy);
    R = convertOrdinal(R, RTy, OpTy);
    Signed = isSignedOrdinal(OpTy);
  }
  switch (Op) {
  // Turbo/FPC bitwise operators (booleans: xor only).
  case BinaryOp::And: {
    llvm::Value *V = B.CreateAnd(L, R, "and");
    if (Signed)
      noteRange(V, andRange(rangeOfValue(L), rangeOfValue(R)));
    return V;
  }
  case BinaryOp::Or:  return B.CreateOr(L, R, "or");
  case BinaryOp::Xor: return B.CreateXor(L, R, "xor");
  case BinaryOp::Shl: {
    unsigned Bits = L->getType()->getIntegerBitWidth();
    return B.CreateShl(L, B.CreateAnd(R, intConst(R, Bits - 1)), "shl");
  }
  case BinaryOp::Shr: { // logical, like Turbo/FPC
    unsigned Bits = L->getType()->getIntegerBitWidth();
    return B.CreateLShr(L, B.CreateAnd(R, intConst(R, Bits - 1)), "shr");
  }
  case BinaryOp::Add: case BinaryOp::Sub: case BinaryOp::Mul:
    return emitCheckedArith(Op, Signed, L, R, Loc,
                            Op == BinaryOp::Add   ? "add"
                            : Op == BinaryOp::Sub ? "sub"
                                                  : "mul");
  case BinaryOp::IntDiv: {
    llvm::Value *V = emitDiv(L, R, Signed, Loc);
    if (Signed)
      noteRange(V, divRange(L, R));
    return V;
  }
  case BinaryOp::Mod: {
    llvm::Value *V = emitMod(L, R, Signed, Loc);
    if (Signed)
      noteRange(V, modRange(L, R));
    return V;
  }
  default:
    llvm_unreachable("operator rejected by Sema");
  }
}


llvm::Value *CodeGenModule::visitCallExpr(CallExpr *E){
  if (E->isMethodCast())
    return emitAddress(E);
  if (Expr *V = E->getCalleeValue()) // a procedural field or property
    return emitCallThrough(visitExpr(V), llvm::cast<RoutineType>(V->getType()),
                           E->getArgs(), E->getBeginLoc());
  if (E->isVarCast()) { // T(x) of an untyped parameter x
    if (E->getType()->isShortString())
      return emitAddress(E);
    return loadScalar(emitAddress(E), E->getType(), "", /*AllowTBAA=*/false);
  }
  if (llvm::isa<TypeDecl>(E->getDecl()))
    return emitTypecast(E);
  if (auto *R = llvm::dyn_cast<RoutineDecl>(E->getDecl())) {
    if (R->isStatic()) // a record's static method
      return emitCall(R, E->getArgs());
    if (R->isMethod())
      return emitMethodCall(R, withBase(E->getWith()), E->getArgs(),
                            /*Inherited=*/false, E->getBeginLoc(),
                            withIsClass(E->getWith()));
    return emitCall(R, E->getArgs());
  }
  if (auto *V = llvm::dyn_cast<VarDecl>(E->getDecl()))
    return emitIndirectCall(V, E->getArgs());
  return emitBuiltinCall(E, llvm::cast<BuiltinDecl>(E->getDecl()));
}


/// `a ${x} b`: each value is written, as `write` writes it, to the
/// runtime's text file that collects characters (__pas_tmpl_sink);
/// __pas_tmpl_add then makes the string so far, what was collected and
/// the text that follows into one string. (Nothing but the write itself
/// runs between the two, so a template inside a value is done by then.)
llvm::Value *CodeGenModule::visitTemplateExpr(TemplateExpr *E){
  llvm::ArrayRef<Expr *> Parts = E->getParts();
  llvm::Type *Ptr = B.getPtrTy();
  auto Text = [&](Expr *P) -> llvm::Value * {
    auto *SL = llvm::cast<StringLiteralExpr>(P);
    if (SL->getValue().empty())
      return llvm::ConstantPointerNull::get(B.getPtrTy());
    return getAnsiConstant(SL->getValue());
  };
  llvm::Value *R = Text(Parts[0]);
  for (size_t I = 1; I < Parts.size(); I += 2) {
    llvm::Value *File = astrCall("__pas_tmpl_sink", Ptr, {});
    emitWriteArg(File, Parts[I]);
    R = holdResult(astrCall("__pas_tmpl_add", Ptr, {R, Text(Parts[I + 1])}));
  }
  return R;
}


llvm::Value *CodeGenModule::visitFormattedExpr(FormattedExpr *){
  llvm_unreachable("formatted expressions are handled by emitWriteArg");
}


llvm::Value *CodeGenModule::visitNamedArgExpr(NamedArgExpr *){
  llvm_unreachable("Sema puts named arguments in the parameters' order");
}


llvm::Value *CodeGenModule::visitIndirectCallExpr(IndirectCallExpr *E){
  Expr *Callee = E->getCallee();
  if (auto *I = llvm::dyn_cast<InheritedExpr>(Callee))
    return emitInheritedCall(I, E->getArgs());
  if (auto *F = llvm::dyn_cast<FieldExpr>(Callee);
      F && llvm::isa_and_nonnull<RoutineDecl>(F->getMember()))
    return emitMemberCall(F, E->getArgs());
  auto *RT = llvm::cast<RoutineType>(Callee->getType());
  llvm::Value *Pair = RT->isOfObject() || RT->isReference()
                          ? visitExpr(Callee) // (a closure: also a call's result)
                          : emitRoutinePair(Callee, RT); // (also a lambda, @f)
  return emitCallThrough(Pair, RT, E->getArgs(), Callee->getBeginLoc());
}


llvm::Value *CodeGenModule::visitInheritedExpr(InheritedExpr *E){
  return emitInheritedCall(E, {});
}


/// Is the reference of type T at Addr nil? (an i1)
llvm::Value *CodeGenModule::isNilAt(llvm::Value *Addr, Type *T){
  llvm::Value *P;
  if (T->isInterface()) // {object, table}
    P = B.CreateLoad(B.getPtrTy(), Addr, "obj");
  else
    P = B.CreateLoad(B.getPtrTy(), Addr, "ref");
  return B.CreateICmpEQ(P, llvm::ConstantPointerNull::get(B.getPtrTy()), "isnil");
}


/// The default value of type T (0, false, '', nil), as visitExpr gives it.
llvm::Value *CodeGenModule::zeroValue(Type *T){
  if (T->getBase()->isBoolean())
    return B.getInt1(false);
  return llvm::Constant::getNullValue(memType(T));
}


/// x?.m: x's value in a hidden variable; where it is not nil, m (in
/// another, which is the value; else the default value) or the call.
llvm::Value *CodeGenModule::visitSafeNavExpr(SafeNavExpr *E){
  Expr *Base = E->getBase();
  Type *BT = Base->getType();
  llvm::Value *Tmp = varAddress(E->getTmp());
  storeExpr(Tmp, BT, Base);
  llvm::Value *Res = E->getRes() ? varAddress(E->getRes()) : nullptr;
  Type *RT = E->getRes() ? E->getRes()->getType() : nullptr;
  if (Res)
    storeValue(Res, zeroValue(RT), RT);
  auto *ThenBB = newBlock("nav.then");
  auto *EndBB = newBlock("nav.end");
  B.CreateCondBr(isNilAt(Tmp, BT), EndBB, ThenBB);
  B.SetInsertPoint(ThenBB);
  if (E->isStatement()) {
    visitStmt(E->getCall());
  } else {
    storeExpr(Res, RT, E->getAccess());
    if (VarDecl *Ok = E->getOk())
      storeScalar(varAddress(Ok), B.getInt1(true), Ok->getType());
  }
  B.CreateBr(EndBB);
  B.SetInsertPoint(EndBB);
  return E->isStatement() ? nullptr : visitExpr(E->getResRef());
}


/// a ?? b: a in a hidden variable, replaced by b where a is nil (or where
/// a's chain of ?. stopped).
/// e? is always lowered by Sema (visitExpr emits its statements).
llvm::Value *CodeGenModule::visitPropagateExpr(PropagateExpr *E){
  llvm_unreachable("a '?' is lowered by Sema");
}


llvm::Value *CodeGenModule::visitCoalesceExpr(CoalesceExpr *E){
  Expr *L = E->getLeft();
  while (auto *P = llvm::dyn_cast<ParenExpr>(L))
    L = P->getInner();
  VarDecl *Ok = nullptr;
  if (auto *Nav = llvm::dyn_cast<SafeNavExpr>(L)) {
    while (auto *Inner = llvm::dyn_cast<SafeNavExpr>(Nav->getAccess()))
      Nav = Inner;
    Ok = Nav->getOk();
  }
  if (Ok)
    storeScalar(varAddress(Ok), B.getInt1(false), Ok->getType());
  Type *T = E->getType();
  llvm::Value *Res = varAddress(E->getRes());
  storeExpr(Res, T, E->getLeft());
  llvm::Value *Missing =
      Ok ? B.CreateNot(loadScalar(varAddress(Ok), Ok->getType()), "missing")
         : isNilAt(Res, T);
  auto *ThenBB = newBlock("coalesce.else");
  auto *EndBB = newBlock("coalesce.end");
  B.CreateCondBr(Missing, ThenBB, EndBB);
  B.SetInsertPoint(ThenBB);
  storeExpr(Res, T, E->getRight());
  B.CreateBr(EndBB);
  B.SetInsertPoint(EndBB);
  if (containsManagementOp(E->getType()))
    return carriedValue(E->getRes());
  return visitExpr(E->getResRef());
}


/// if c then a else b: the if statement Sema made of it sets a hidden
/// variable, which is the value.
llvm::Value *CodeGenModule::visitCondExpr(CondExpr *E){
  visitStmt(E->getLowered());
  if (!E->getType()->isStructured())
    return visitExpr(E->getResult());
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E->getResult()))
    return carriedValue(llvm::cast<VarDecl>(N->getDecl()));
  return emitAddress(E->getResult());
}


/// case x of ... end: the case statement Sema made of it sets a hidden
/// variable, which is the value.
llvm::Value *CodeGenModule::visitCaseExpr(CaseExpr *E){
  visitStmt(E->getLowered());
  if (!E->getType()->isStructured())
    return visitExpr(E->getResult());
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E->getResult()))
    return carriedValue(llvm::cast<VarDecl>(N->getDecl()));
  return emitAddress(E->getResult());
}


llvm::Value *CodeGenModule::visitAggregateExpr(AggregateExpr *){
  llvm_unreachable("aggregates only initialize typed constants");
}


llvm::Value *CodeGenModule::visitAddrOfExpr(AddrOfExpr *E){
  if (E->getMethod())
    return emitMethodPointer(E);
  if (RoutineDecl *L = E->getLambda(); L && L->isMethodLambda()) {
    // {code, object}: the object is the Self where it is made
    VarDecl *Obj = L->getLambdaSelf();
    llvm::Value *Pair = llvm::UndefValue::get(
        llvm::StructType::get(B.getPtrTy(), B.getPtrTy()));
    Pair = B.CreateInsertValue(Pair, Functions[L], 0);
    return B.CreateInsertValue(
        Pair,
        Obj ? loadScalar(varAddress(Obj), Obj->getType(), "obj")
            : llvm::ConstantPointerNull::get(B.getPtrTy()),
        1);
  }
  if (E->getCode())
    return Functions[E->getCode()];
  return emitAddress(E->getOperand());
}


llvm::Value *CodeGenModule::visitNilExpr(NilExpr *){
  return llvm::ConstantPointerNull::get(B.getPtrTy());
}


llvm::Value *CodeGenModule::visitDerefExpr(DerefExpr *E){
  if (E->getType()->isShortString())
    return emitAddress(E);
  return loadScalar(emitAddress(E), E->getType(), "", /*AllowTBAA=*/false);
}


llvm::Value *CodeGenModule::visitSetCtorExpr(SetCtorExpr *E){
  if (auto *DA = llvm::dyn_cast_or_null<DynArrayType>(E->getType()))
    return emitDynArrayCtor(E, DA);
  return emitSetCtor(E);
}


llvm::Value *CodeGenModule::visitIndexExpr(IndexExpr *E){
  if (E->getProperty())
    return emitArrayPropertyRead(E);
  if (isBitPackedComponent(E))
    return bitLoad(E);
  if (E->getType()->isShortString())
    return emitAddress(E);
  if (E->getBase()->getType()->isAnsiString()) { // reading: no copy
    if (isSliceExpr(E->getBase()))
      return emitSliceIndex(E);
    bool SafeBounds = canElideAnsiBoundsCheck(E->getBase(), E->getIndex());
    llvm::Value *S = visitExpr(E->getBase());
    llvm::Value *X = toI64(visitExpr(E->getIndex()), E->getIndex()->getType());
    if (!SafeBounds)
      emitAnsiIndexCheck(S, X, E->getIndex()->getBeginLoc());
    return loadScalar(B.CreateGEP(B.getInt8Ty(), S,
                                  B.CreateSub(X, B.getInt64(1)), "",
                                  indexFlags(E->getIndex(), 1)),
                      E->getType());
  }
  return loadScalar(emitAddress(E), E->getType(), "", !isAliasedExpr(E));
}


llvm::Value *CodeGenModule::visitFieldExpr(FieldExpr *E){
  if (NameRefExpr *Ref = E->getConstRef()) // TFoo.C
    return visitExpr(Ref);
  if (isBitPackedComponent(E))
    return bitLoad(E);
  if (E->getBase()->getType()->isRecord() &&
      !llvm::isa_and_nonnull<FieldDecl>(E->getMember())) {
    if (llvm::isa_and_nonnull<RoutineDecl>(E->getMember()))
      return emitMemberCall(E, {}); // a record's method
    return emitMemberValue(E);      // a record's property
  }
  if (!llvm::isa_and_nonnull<FieldDecl>(E->getMember()) ||
      E->getBase()->getType()->isClass() ||
      E->getBase()->getType()->isClassRef())
    return emitMemberValue(E); // objfpc: a member of an object
  if (E->getType()->isShortString())
    return emitAddress(E);
  return loadScalar(emitAddress(E), E->getType(), E->getField().Name,
                    !isAliasedExpr(E));
}

static bool tryAnsiConstLength(Expr *E, uint32_t &Len) {
  E = CodeGenModule::unwrapConst(E);
  if (auto *SL = llvm::dyn_cast_or_null<StringLiteralExpr>(E)) {
    Len = static_cast<uint32_t>(SL->getValue().size());
    return true;
  }
  if (auto *N = llvm::dyn_cast_or_null<NameRefExpr>(E); N && !N->getWith()) {
    if (auto *C = llvm::dyn_cast_or_null<ConstDecl>(N->getDecl());
        C && C->getValue().K == ConstValue::String) {
      Len = static_cast<uint32_t>(C->getValue().Str.size());
      return true;
    }
  }
  return false;
}

bool CodeGenModule::isSliceExpr(Expr *E) const {
  E = skipParens(E);
  if (auto *N = llvm::dyn_cast_or_null<NameRefExpr>(E); N && !N->getWith())
    if (auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl()))
      return SliceLocals.count(V) || SliceParams.count(V);
  if (auto *C = llvm::dyn_cast_or_null<CallExpr>(E);
      C && !C->isVarCast() && !C->isMethodCast() && !C->getCalleeValue() &&
      !C->getWith() && C->getArgs().size() == 3 &&
      C->getArgs()[0]->getType()->isAnsiString()) {
    if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl());
        BD && BD->getBuiltinKind() == BuiltinKind::Copy) {
      Expr *Src = skipParens(C->getArgs()[0]);
      if (auto *SN = llvm::dyn_cast_or_null<NameRefExpr>(Src);
          SN && !SN->getWith())
        if (auto *SV = llvm::dyn_cast_or_null<VarDecl>(SN->getDecl()))
          return !SV->isCaptured() && !SV->isAliased() && !SV->isVarParam() &&
                 !SV->isOutParam() && (SV->isConstParam() || SliceLocals.count(SV) || SliceParams.count(SV));
    }
  }
  return false;
}

CodeGenModule::AnsiSliceVal CodeGenModule::emitSliceCopy(Expr *SrcExpr,
                                                         Expr *IdxExpr,
                                                         Expr *CntExpr) {
  AnsiSliceVal Src = emitSliceExpr(SrcExpr);
  llvm::Value *Idx = emitI32(IdxExpr);
  llvm::Value *Cnt = emitI32(CntExpr);
  llvm::Value *N = B.CreateSExt(Src.Len, B.getInt64Ty());
  llvm::Value *I = B.CreateSExt(Idx, B.getInt64Ty());
  llvm::Value *C = B.CreateSExt(Cnt, B.getInt64Ty());
  llvm::Value *ILt1 = B.CreateICmpSLT(I, B.getInt64(1));
  llvm::Value *Start = B.CreateSelect(ILt1, B.getInt64(1), I, "slice.start");
  llvm::Value *ValidC = B.CreateICmpSGT(C, B.getInt64(0));
  llvm::Value *ValidS = B.CreateICmpSLE(Start, N);
  llvm::Value *Valid = B.CreateAnd(ValidC, ValidS, "slice.ok");
  llvm::Value *Avail =
      B.CreateAdd(B.CreateSub(N, Start), B.getInt64(1), "slice.avail");
  llvm::Value *MinLen = B.CreateSelect(B.CreateICmpSGT(C, Avail), Avail, C);
  llvm::Value *ClipLen = B.CreateTrunc(MinLen, B.getInt32Ty());
  llvm::Value *Len = B.CreateSelect(Valid, ClipLen, B.getInt32(0), "slice.len");
  llvm::Value *Off = B.CreateSub(Start, B.getInt64(1), "slice.off");
  llvm::Value *RawPtr = B.CreateGEP(B.getInt8Ty(), Src.Ptr, Off, "slice.raw");
  llvm::Value *Ptr = B.CreateSelect(
      Valid, RawPtr, llvm::ConstantPointerNull::get(B.getPtrTy()), "slice.ptr");
  return {Ptr, Len};
}

CodeGenModule::AnsiSliceVal CodeGenModule::emitSliceExpr(Expr *E) {
  E = skipParens(E);
  if (auto *N = llvm::dyn_cast_or_null<NameRefExpr>(E); N && !N->getWith()) {
    if (auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl())) {
      if (auto It = SliceLocals.find(V); It != SliceLocals.end()) {
        llvm::Value *Ptr =
            B.CreateLoad(B.getPtrTy(), It->second.Ptr, V->getName().Name + ".ptr");
        llvm::Value *Len =
            B.CreateLoad(B.getInt32Ty(), It->second.Len, V->getName().Name + ".len");
        return {Ptr, Len};
      }
      if (auto It = SliceParams.find(V); It != SliceParams.end())
        return It->second;
    }
  }
  if (auto *C = llvm::dyn_cast_or_null<CallExpr>(E);
      C && !C->isVarCast() && !C->isMethodCast() && !C->getCalleeValue() &&
      !C->getWith() && C->getArgs().size() == 3 &&
      C->getArgs()[0]->getType()->isAnsiString()) {
    if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl());
        BD && BD->getBuiltinKind() == BuiltinKind::Copy)
      return emitSliceCopy(C->getArgs()[0], C->getArgs()[1], C->getArgs()[2]);
  }
  llvm::Value *Ptr = emitAnsi(E);
  uint32_t ConstLen = 0;
  if (tryAnsiConstLength(E, ConstLen))
    return {Ptr, B.getInt32(ConstLen)};
  return {Ptr, astrCall("__pas_astr_length", B.getInt32Ty(), {Ptr})};
}

llvm::Value *CodeGenModule::emitSliceIndex(IndexExpr *E) {
  AnsiSliceVal S = emitSliceExpr(E->getBase());
  llvm::Value *X = toI64(visitExpr(E->getIndex()), E->getIndex()->getType());
  if (rangeChecks(E->getIndex()->getBeginLoc())) {
    llvm::Value *Lt1 = B.CreateICmpSLT(X, B.getInt64(1));
    llvm::Value *GtLen =
        B.CreateICmpSGT(X, B.CreateSExt(S.Len, B.getInt64Ty()));
    emitRuntimeCheck(B.CreateOr(Lt1, GtLen), "string index out of bounds",
                     E->getIndex()->getBeginLoc());
  }
  return loadScalar(B.CreateGEP(B.getInt8Ty(), S.Ptr,
                                B.CreateSub(X, B.getInt64(1)), "",
                                indexFlags(E->getIndex(), 1)),
                    E->getType());
}

llvm::Value *CodeGenModule::emitAnsiEqSlices(BinaryOp Op, AnsiSliceVal L,
                                             AnsiSliceVal R) {
  auto *CL = llvm::dyn_cast<llvm::ConstantInt>(L.Len);
  auto *CR = llvm::dyn_cast<llvm::ConstantInt>(R.Len);
  if (CL || CR) {
    bool LeftConst = CL != nullptr;
    uint32_t K = LeftConst ? CL->getZExtValue() : CR->getZExtValue();
    AnsiSliceVal Var = LeftConst ? R : L;
    AnsiSliceVal Con = LeftConst ? L : R;
    if (K == 0)
      return B.CreateICmp(Op == BinaryOp::Eq ? llvm::CmpInst::ICMP_EQ
                                             : llvm::CmpInst::ICMP_NE,
                          Var.Len, B.getInt32(0), "str.empty");
    llvm::BasicBlock *EntryBB = B.GetInsertBlock();
    llvm::BasicBlock *CmpBB = newBlock("str.cmp");
    llvm::BasicBlock *DoneBB = newBlock("str.eq.done");
    llvm::Value *LenEq =
        B.CreateICmpEQ(Var.Len, B.getInt32(K), "str.leneq");
    B.CreateCondBr(LenEq, CmpBB, DoneBB);

    B.SetInsertPoint(CmpBB);
    llvm::Value *Cmp = B.CreateCall(RT.Memcmp, {Var.Ptr, Con.Ptr, B.getInt64(K)});
    llvm::Value *MemEq = B.CreateICmpEQ(Cmp, B.getInt32(0), "str.memeq");
    llvm::BasicBlock *CmpEndBB = B.GetInsertBlock();
    B.CreateBr(DoneBB);

    B.SetInsertPoint(DoneBB);
    llvm::PHINode *Eq = B.CreatePHI(B.getInt1Ty(), 2, "str.eq");
    Eq->addIncoming(B.getInt1(false), EntryBB);
    Eq->addIncoming(MemEq, CmpEndBB);
    return Op == BinaryOp::Ne ? B.CreateNot(Eq, "str.ne") : Eq;
  }

  llvm::BasicBlock *EntryBB = B.GetInsertBlock();
  llvm::BasicBlock *EmptyBB = newBlock("str.empty.chk");
  llvm::BasicBlock *CmpBB = newBlock("str.cmp");
  llvm::BasicBlock *DoneBB = newBlock("str.eq.done");
  llvm::Value *LenEq = B.CreateICmpEQ(L.Len, R.Len, "str.leneq");
  B.CreateCondBr(LenEq, EmptyBB, DoneBB);

  B.SetInsertPoint(EmptyBB);
  llvm::Value *IsEmpty = B.CreateICmpEQ(L.Len, B.getInt32(0), "str.empty");
  B.CreateCondBr(IsEmpty, DoneBB, CmpBB);

  B.SetInsertPoint(CmpBB);
  llvm::Value *Cmp = B.CreateCall(
      RT.Memcmp, {L.Ptr, R.Ptr, B.CreateSExt(L.Len, B.getInt64Ty())});
  llvm::Value *MemEq = B.CreateICmpEQ(Cmp, B.getInt32(0), "str.memeq");
  llvm::BasicBlock *CmpEndBB = B.GetInsertBlock();
  B.CreateBr(DoneBB);

  B.SetInsertPoint(DoneBB);
  llvm::PHINode *Eq = B.CreatePHI(B.getInt1Ty(), 3, "str.eq");
  Eq->addIncoming(B.getInt1(false), EntryBB);
  Eq->addIncoming(B.getInt1(true), EmptyBB);
  Eq->addIncoming(MemEq, CmpEndBB);
  return Op == BinaryOp::Ne ? B.CreateNot(Eq, "str.ne") : Eq;
}

llvm::Value *CodeGenModule::emitSliceCompare(BinaryOp Op, Expr *LHS, Expr *RHS) {
  AnsiSliceVal L = emitSliceExpr(LHS);
  AnsiSliceVal R = emitSliceExpr(RHS);
  if (Op == BinaryOp::Eq || Op == BinaryOp::Ne)
    return emitAnsiEqSlices(Op, L, R);
  llvm::Value *Cmp = astrCall("__pas_astr_slice_compare", B.getInt32Ty(),
                              {L.Ptr, L.Len, R.Ptr, R.Len});
  return compareInts(Op, Cmp, B.getInt32(0), /*Signed=*/true);
}

void CodeGenModule::spanContainerParts(Expr *E, llvm::Value *&BasePtr,
                                       llvm::Value *&BaseLen, int64_t &BaseLow,
                                       Type *&ElemTy, bool NeedUniqueAnsi,
                                       bool HoldOwner) {
  Type *T = E->getType();
  BaseLow = 0;
  if (auto *SP = llvm::dyn_cast<SpanType>(T)) {
    // (a builtin's own slice argument is used by the builtin alone)
    NoSliceHold = !HoldOwner && llvm::isa<SliceExpr>(skipParens(E));
    llvm::Value *Sp = visitExpr(E);
    NoSliceHold = false;
    BasePtr = B.CreateExtractValue(Sp, 0, "span.ptr");
    BaseLen = B.CreateExtractValue(Sp, 1, "span.len");
    ElemTy = SP->getElementType();
    return;
  }
  if (auto *DA = llvm::dyn_cast<DynArrayType>(T)) {
    BasePtr = visitExpr(E);
    if (HoldOwner && ownerMayMove(E, CallVarContainerArg || SpanKeptInVar))
      holdOwner(BasePtr, T, SpanKeptInVar);
    BaseLen = dynLength(BasePtr, E);
    ElemTy = DA->getElementType();
    return;
  }
  if (auto *OA = llvm::dyn_cast<OpenArrayType>(T)) {
    llvm::Value *Desc = openDescriptor(E);
    BasePtr = B.CreateLoad(B.getPtrTy(), Desc, "open.ptr");
    BaseLen = openCount(Desc);
    ElemTy = OA->getElementType();
    return;
  }
  if (auto *AT = llvm::dyn_cast<ArrayType>(T)) {
    OrdinalBounds Bd = getOrdinalBounds(AT->getIndexType());
    BasePtr = emitAddress(E);
    BaseLen = B.getInt64(Bd.Hi - Bd.Lo + 1);
    BaseLow = Bd.Lo;
    ElemTy = AT->getElementType();
    return;
  }
  if (T->isAnsiString()) {
    BaseLow = 1;
    BasePtr = NeedUniqueAnsi
                  ? astrCall("__pas_astr_unique", B.getPtrTy(), {emitAddress(E)})
                  : emitAnsi(E);
    if (HoldOwner && ownerMayMove(E, CallVarContainerArg || SpanKeptInVar))
      holdOwner(BasePtr, T, SpanKeptInVar);
    llvm::Value *Len32 = astrCall("__pas_astr_length", B.getInt32Ty(), {BasePtr});
    BaseLen = B.CreateZExt(Len32, B.getInt64Ty());
    ElemTy = nullptr;
    return;
  }
  if (T->isShortString()) {
    BaseLow = 1;
    llvm::Value *PS = emitPStr(E);
    BaseLen = B.CreateZExt(B.CreateLoad(B.getInt8Ty(), PS, "pstr.len"),
                           B.getInt64Ty());
    BasePtr = B.CreateConstInBoundsGEP1_64(B.getInt8Ty(), PS, 1, "pstr.chars");
    ElemTy = nullptr;
    return;
  }
  if (T->isCharLike()) {
    BaseLow = 1;
    BasePtr = emitCharPiece(E);
    BaseLen = B.getInt64(1);
    ElemTy = nullptr;
    return;
  }
  BaseLow = 1;
  BasePtr = emitAddress(E);
  BaseLen = B.getInt64(T->getStringLength());
  ElemTy = nullptr;
}

llvm::Value *CodeGenModule::emitSpanValue(Expr *E, Type *To) {
  if (E->getType()->isSpan())
    return visitExpr(E);
  llvm::Value *BasePtr = nullptr, *BaseLen = nullptr;
  int64_t BaseLow = 0;
  Type *ElemTy = nullptr;
  spanContainerParts(E, BasePtr, BaseLen, BaseLow, ElemTy, false, true);
  llvm::Value *NonEmpty = B.CreateICmpSGT(BaseLen, B.getInt64(0));
  llvm::Value *DataPtr = B.CreateSelect(
      NonEmpty, BasePtr, llvm::ConstantPointerNull::get(B.getPtrTy()),
      "span.ptr");
  llvm::Value *Count = B.CreateSelect(NonEmpty, BaseLen, B.getInt64(0), "span.len");
  llvm::Value *Res = llvm::UndefValue::get(memType(To));
  Res = B.CreateInsertValue(Res, DataPtr, 0);
  return B.CreateInsertValue(Res, Count, 1);
}

llvm::Value *CodeGenModule::visitSliceExpr(SliceExpr *E) {
  llvm::Value *BasePtr = nullptr, *BaseLen = nullptr;
  int64_t BaseLow = 0;
  Type *ElemTy = nullptr;
  bool Hold = !NoSliceHold;
  NoSliceHold = false;
  spanContainerParts(E->getBase(), BasePtr, BaseLen, BaseLow, ElemTy, false,
                     Hold);
  llvm::Type *ElMemTy = ElemTy ? memType(ElemTy) : B.getInt8Ty();
  llvm::Value *Low64 = B.getInt64(BaseLow);
  llvm::Value *HiMax = B.CreateAdd(Low64, B.CreateSub(BaseLen, B.getInt64(1)));
  llvm::Value *Lo =
      E->getLo() ? toI64(visitExpr(E->getLo()), E->getLo()->getType()) : Low64;
  llvm::Value *Hi =
      E->getHi() ? toI64(visitExpr(E->getHi()), E->getHi()->getType()) : HiMax;
  if (rangeChecks(E->getBeginLoc())) {
    llvm::Value *BadLo = B.CreateOr(
        B.CreateICmpSLT(Lo, Low64),
        B.CreateICmpSGT(Lo, B.CreateAdd(HiMax, B.getInt64(1))));
    llvm::Value *BadHi = B.CreateOr(
        B.CreateICmpSLT(Hi, B.CreateSub(Lo, B.getInt64(1))),
        B.CreateICmpSGT(Hi, HiMax));
    emitRuntimeCheck(B.CreateOr(BadLo, BadHi), "slice bounds out of range",
                     E->getBeginLoc());
  }
  llvm::Value *NonEmpty = B.CreateICmpSLE(Lo, Hi);
  llvm::Value *RawCount = B.CreateAdd(B.CreateSub(Hi, Lo), B.getInt64(1));
  llvm::Value *Count = B.CreateSelect(NonEmpty, RawCount, B.getInt64(0), "slice.len");
  llvm::Value *Off = B.CreateSub(Lo, Low64, "slice.off");
  llvm::Value *OffsetPtr = B.CreateGEP(ElMemTy, BasePtr, Off, "slice.gep");
  llvm::Value *DataPtr = B.CreateSelect(
      NonEmpty, OffsetPtr, llvm::ConstantPointerNull::get(B.getPtrTy()),
      "slice.ptr");
  llvm::Value *Res = llvm::UndefValue::get(memType(E->getType()));
  Res = B.CreateInsertValue(Res, DataPtr, 0);
  return B.CreateInsertValue(Res, Count, 1);
}

