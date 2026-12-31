// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- CodeGenAnalysis.cpp - AST -> LLVM IR ---------------------------------------===//

#include "CodeGenInternal.h"
#include "p3/Basic/LibraryPath.h"

#include <optional>

using namespace p3;
using namespace p3::detail;

/// The variable of a plain `x := e`: a bare variable name, not reached
/// through `with` and not an `absolute` overlay.
VarDecl *PinAnalysis::plainAssignTarget(Expr *E){
  auto *N = llvm::dyn_cast<NameRefExpr>(E);
  if (!N || N->getWith())
    return nullptr;
  auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
  return V && !V->getAbsoluteRoot() ? V : nullptr;
}


/// The variable whose storage an assignment to E writes, if local: x,
/// r.f and a[i] write x, r and a (not the index).
void PinAnalysis::addTarget(Expr *E, VarSet &Out){
  if (!E)
    return;
  if (auto *P = llvm::dyn_cast<ParenExpr>(E)) {
    addTarget(P->getInner(), Out);
    return;
  }
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
    if (auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl())) {
      Out.insert(V->getAbsoluteRoot() ? V->getAbsoluteRoot() : V);
    } else if (N->getWith()) {
      addTarget(N->getWith()->Record, Out);
    }
    return;
  }
  if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
    addTarget(F->getBase(), Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
    if (!SkipIndexWrites)
      addTarget(I->getBase(), Out);
    return;
  }
  if (auto *D = llvm::dyn_cast<DerefExpr>(E)) {
    // The pointee changes. Keep the pointer in memory too: if LLVM keeps it
    // in a register, it may forward a field through it across the setjmp.
    addTarget(D->getBase(), Out);
    return;
  }
}


/// Calls that can write through a var/out parameter. A routine's parameter
/// list says which arguments; builtins are handled by their known effects;
/// an unknown call gets the conservative answer (every argument).
void PinAnalysis::addCallWrites(Decl *D, llvm::ArrayRef<Expr *> Args, VarSet &Out){
  auto Mark = [&](size_t I) {
    if (I < Args.size())
      addTarget(Args[I], Out);
  };
  if (auto *B = llvm::dyn_cast_or_null<BuiltinDecl>(D)) {
    switch (B->getBuiltinKind()) {
    case BuiltinKind::Write:
    case BuiltinKind::Writeln:
    case BuiltinKind::Halt:
    case BuiltinKind::Break:
    case BuiltinKind::Continue:
    case BuiltinKind::SizeOf:
    case BuiltinKind::OffsetOf:
    case BuiltinKind::Low:
    case BuiltinKind::High:
    case BuiltinKind::Assigned:
    case BuiltinKind::ParamCount:
    case BuiltinKind::ParamStr:
    case BuiltinKind::ExceptAddr:
    case BuiltinKind::Length:
    case BuiltinKind::Copy:
    case BuiltinKind::Slice:
    case BuiltinKind::Pos:
    case BuiltinKind::Concat:
    case BuiltinKind::UpCase:
    case BuiltinKind::Eof:
    case BuiltinKind::Eoln:
    case BuiltinKind::FilePos:
    case BuiltinKind::FileSize:
    case BuiltinKind::GetFileHandle:
    case BuiltinKind::Abs:
    case BuiltinKind::Sqr:
    case BuiltinKind::Odd:
    case BuiltinKind::Ord:
    case BuiltinKind::Chr:
    case BuiltinKind::Succ:
    case BuiltinKind::Pred:
    case BuiltinKind::Sin:
    case BuiltinKind::Cos:
    case BuiltinKind::Exp:
    case BuiltinKind::Ln:
    case BuiltinKind::Sqrt:
    case BuiltinKind::Arctan:
    case BuiltinKind::Trunc:
    case BuiltinKind::Round:
    case BuiltinKind::BEtoN:
    case BuiltinKind::NtoBE:
    case BuiltinKind::LEtoN:
    case BuiltinKind::NtoLE:
    case BuiltinKind::SwapEndian:
    case BuiltinKind::PopCnt:
    case BuiltinKind::CountTrailingZeros:
    case BuiltinKind::CountLeadingZeros:
    case BuiltinKind::VectorSelect:
    case BuiltinKind::VectorMin:
    case BuiltinKind::VectorMax:
    case BuiltinKind::VectorAbs:
    case BuiltinKind::VectorSum:
    case BuiltinKind::VectorAny:
    case BuiltinKind::VectorAll:
    case BuiltinKind::VectorLen:
    case BuiltinKind::VectorWhile:
    case BuiltinKind::TileZero:
    case BuiltinKind::TileMopa:
    case BuiltinKind::TileMops:
    case BuiltinKind::TileLoadRow:
    case BuiltinKind::TileStoreRow:
    case BuiltinKind::VectorSqrt:
    case BuiltinKind::VectorFma:
    case BuiltinKind::VectorShuffle:
    case BuiltinKind::VectorLookup16:
    case BuiltinKind::VectorDot:
      return;
    case BuiltinKind::Exit:
      if (!Args.empty() && R && R->isFunction() && !SkipArrayWrites)
        Out.insert(R->getResultVar());
      return;
    case BuiltinKind::SetLength:
      if (!SkipArrayWrites || Args.empty() || !plainAssignTarget(Args[0]))
        Mark(0);
      return;
    case BuiltinKind::Inc:
    case BuiltinKind::Dec:
    case BuiltinKind::Delete:
    case BuiltinKind::Insert:
    case BuiltinKind::GetMem:
    case BuiltinKind::FreeMem:
    case BuiltinKind::ReallocMem:
    case BuiltinKind::FillChar:
    case BuiltinKind::New:
    case BuiltinKind::Dispose:
    case BuiltinKind::Assign:
    case BuiltinKind::AssignFile:
    case BuiltinKind::Reset:
    case BuiltinKind::Rewrite:
    case BuiltinKind::Get:
    case BuiltinKind::Put:
    case BuiltinKind::Page:
    case BuiltinKind::Close:
    case BuiltinKind::CloseFile:
    case BuiltinKind::Flush:
    case BuiltinKind::Seek:
      Mark(0);
      return;
    case BuiltinKind::Move:
      Mark(1);
      return;
    case BuiltinKind::BlockRead:
    case BuiltinKind::BlockWrite:
      for (size_t I = 1; I < Args.size(); ++I)
        Mark(I);
      return;
    case BuiltinKind::Pack:
    case BuiltinKind::Unpack:
      for (size_t I = 0; I < Args.size(); ++I)
        Mark(I);
      return;
    default:
      for (size_t I = 0; I < Args.size(); ++I)
        Mark(I);
      return;
    }
  }
  if (auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(D)) {
    auto Params = RD->getParams();
    for (size_t I = 0; I < Args.size() && I < Params.size(); ++I)
      if (Params[I]->isVarParam() || Params[I]->isOutParam())
        addTarget(Args[I], Out);
    return;
  }
  // A procedural value or an unknown declaration.
  for (size_t I = 0; I < Args.size(); ++I)
    Mark(I);
}


void PinAnalysis::addWrittenExpr(Expr *E, VarSet &Out){
  if (!E)
    return;
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    addCallWrites(C->getDecl(), C->getArgs(), Out);
    if (C->getWith())
      addTarget(C->getWith()->Record, Out);
    addTarget(C->getCalleeValue(), Out);
    addWrittenExpr(C->getCalleeValue(), Out);
    for (Expr *A : C->getArgs())
      addWrittenExpr(A, Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<IndirectCallExpr>(E)) {
    for (Expr *A : C->getArgs())
      addTarget(A, Out);
    addTarget(C->getCallee(), Out);
    addWrittenExpr(C->getCallee(), Out);
    for (Expr *A : C->getArgs())
      addWrittenExpr(A, Out);
    return;
  }
  if (auto *P = llvm::dyn_cast<ParenExpr>(E)) {
    addWrittenExpr(P->getInner(), Out);
    return;
  }
  if (auto *U = llvm::dyn_cast<UnaryExpr>(E)) {
    addWrittenExpr(U->getOperand(), Out);
    return;
  }
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
    addWrittenExpr(B->getLHS(), Out);
    addWrittenExpr(B->getRHS(), Out);
    return;
  }
  if (auto *F = llvm::dyn_cast<FormattedExpr>(E)) {
    addWrittenExpr(F->getValue(), Out);
    addWrittenExpr(F->getWidth(), Out);
    addWrittenExpr(F->getPrecision(), Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
    addWrittenExpr(I->getBase(), Out);
    addWrittenExpr(I->getIndex(), Out);
    return;
  }
  if (auto *Sl = llvm::dyn_cast<SliceExpr>(E)) {
    addWrittenExpr(Sl->getBase(), Out);
    addWrittenExpr(Sl->getLo(), Out);
    addWrittenExpr(Sl->getHi(), Out);
    return;
  }
  if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
    addWrittenExpr(F->getBase(), Out);
    return;
  }
  if (auto *A = llvm::dyn_cast<AddrOfExpr>(E)) {
    // The address escapes: a call inside the protected code may write it.
    addTarget(A->getOperand(), Out);
    addWrittenExpr(A->getOperand(), Out);
    return;
  }
  if (auto *D = llvm::dyn_cast<DerefExpr>(E)) {
    addWrittenExpr(D->getBase(), Out);
    return;
  }
  if (auto *S = llvm::dyn_cast<SetCtorExpr>(E)) {
    for (const SetElement &El : S->getElements()) {
      addWrittenExpr(El.Lo, Out);
      addWrittenExpr(El.Hi, Out);
    }
    return;
  }
  if (auto *A = llvm::dyn_cast<AggregateExpr>(E)) {
    for (AggregateElement *El : A->getElements())
      addWrittenExpr(El->Value, Out);
    return;
  }
  if (auto *T = llvm::dyn_cast<TemplateExpr>(E)) {
    for (Expr *P : T->getParts())
      addWrittenExpr(P, Out);
    return;
  }
  if (auto *T = llvm::dyn_cast<TupleExpr>(E)) {
    for (Expr *X : T->getElements())
      addWrittenExpr(X, Out);
    return;
  }
  if (auto *N = llvm::dyn_cast<NamedArgExpr>(E)) {
    addWrittenExpr(N->getValue(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
    addWrittenExpr(C->getSelector(), Out);
    for (CaseArm *A : C->getArms())
      addWrittenExpr(A->getValue(), Out);
    addWrittenExpr(C->getElseValue(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CondExpr>(E)) {
    addWrittenExpr(C->getCond(), Out);
    addWrittenExpr(C->getThen(), Out);
    addWrittenExpr(C->getElse(), Out);
    return;
  }
  if (auto *A = llvm::dyn_cast<AwaitExpr>(E)) {
    addWrittenExpr(A->getOperand(), Out);
    return;
  }
  if (auto *P = llvm::dyn_cast<PropagateExpr>(E)) {
    addWrittenExpr(P->getOperand(), Out);
    return;
  }
  if (auto *S = llvm::dyn_cast<SpawnExpr>(E)) {
    addWrittenExpr(S->getCall(), Out);
    return;
  }
  if (auto *S = llvm::dyn_cast<SafeNavExpr>(E)) {
    addWrittenExpr(S->getBase(), Out);
    addWrittenExpr(S->getAccess(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CoalesceExpr>(E)) {
    addWrittenExpr(C->getLeft(), Out);
    addWrittenExpr(C->getRight(), Out);
    return;
  }
  if (auto *W = llvm::dyn_cast<WithCopyExpr>(E)) {
    addWrittenExpr(W->getBase(), Out);
    for (AggregateElement *El : W->getElements())
      addWrittenExpr(El->Value, Out);
    return;
  }
  if (auto *M = llvm::dyn_cast<MoveExpr>(E)) {
    if (SkipArrayWrites)
      addTarget(M->getOperand(), Out);
    addWrittenExpr(M->getOperand(), Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<InheritedExpr>(E)) {
    for (Expr *A : I->getImplicitArgs())
      addWrittenExpr(A, Out);
    return;
  }
}


void PinAnalysis::addWrittenList(llvm::ArrayRef<Stmt *> Body, VarSet &Out){
  for (Stmt *S : Body)
    addWrittenStmt(S, Out);
}


void PinAnalysis::addWrittenStmt(Stmt *S, VarSet &Out){
  if (!S)
    return;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    addWrittenList(C->getBody(), Out);
    return;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (!SkipPlainAssigns || !plainAssignTarget(A->getTarget()))
      addTarget(A->getTarget(), Out);
    addWrittenExpr(A->getValue(), Out);
    return;
  }
  if (auto *P = llvm::dyn_cast<ProcCallStmt>(S)) {
    addCallWrites(P->getDecl(), P->getArgs(), Out);
    if (P->getWith())
      addTarget(P->getWith()->Record, Out);
    addTarget(P->getCalleeValue(), Out);
    addWrittenExpr(P->getCalleeValue(), Out);
    for (Expr *A : P->getArgs())
      addWrittenExpr(A, Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<IndirectCallStmt>(S)) {
    addWrittenExpr(I->getCall(), Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S)) {
    addWrittenExpr(I->getCond(), Out);
    addWrittenStmt(I->getThen(), Out);
    addWrittenStmt(I->getElse(), Out);
    return;
  }
  if (auto *W = llvm::dyn_cast<WhileStmt>(S)) {
    addWrittenExpr(W->getCond(), Out);
    addWrittenStmt(W->getBody(), Out);
    return;
  }
  if (auto *R = llvm::dyn_cast<RepeatStmt>(S)) {
    addWrittenList(R->getBody(), Out);
    addWrittenExpr(R->getCond(), Out);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
    addTarget(F->getVar(), Out);
    addWrittenExpr(F->getInit(), Out);
    addWrittenExpr(F->getFinal(), Out);
    addWrittenStmt(F->getBody(), Out);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForInStmt>(S)) {
    addTarget(F->getVar(), Out);
    if (F->getElementVar())
      Out.insert(F->getElementVar());
    if (F->getCollectionVar())
      Out.insert(F->getCollectionVar());
    if (F->getEnumeratorVar())
      Out.insert(F->getEnumeratorVar());
    addWrittenExpr(F->getCollection(), Out);
    if (F->getStep())
      addWrittenStmt(F->getStep(), Out);
    addWrittenExpr(F->getGetEnumerator(), Out);
    addWrittenExpr(F->getMoveNext(), Out);
    addWrittenStmt(F->getBody(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
    if (C->getLowered()) { // (a union or string: its guards and names)
      addWrittenStmt(C->getLowered(), Out);
      return;
    }
    addWrittenExpr(C->getSelector(), Out);
    for (CaseArm *A : C->getArms()) {
      for (CaseLabel *L : A->getLabels()) {
        addWrittenExpr(L->Lo, Out);
        addWrittenExpr(L->Hi, Out);
      }
      addWrittenStmt(A->getBody(), Out);
    }
    addWrittenList(C->getElseBody(), Out);
    return;
  }
  if (auto *W = llvm::dyn_cast<WithStmt>(S)) {
    for (WithContext *C : W->getRecords())
      addWrittenExpr(C->Record, Out);
    addWrittenStmt(W->getBody(), Out);
    return;
  }
  if (auto *L = llvm::dyn_cast<LabeledStmt>(S)) {
    addWrittenStmt(L->getBody(), Out);
    return;
  }
  if (auto *T = llvm::dyn_cast<TryStmt>(S)) {
    addWrittenList(T->getBody(), Out);
    for (ExceptHandler *H : T->getHandlers())
      addWrittenStmt(H->getBody(), Out);
    addWrittenList(T->getExceptBody(), Out);
    return;
  }
  if (auto *R = llvm::dyn_cast<RaiseStmt>(S)) {
    addWrittenExpr(R->getObject(), Out);
    addWrittenExpr(R->getAddress(), Out);
    addWrittenExpr(R->getFrame(), Out);
    return;
  }
  if (auto *V = llvm::dyn_cast<VarDeclStmt>(S)) {
    for (VarDecl *D : V->getVars())
      Out.insert(D);
    addWrittenExpr(V->getInit(), Out);
    return;
  }
  if (auto *D = llvm::dyn_cast<DestructureStmt>(S)) {
    for (VarDecl *V : D->getVars())
      Out.insert(V);
    for (Expr *T : D->getTargets())
      addTarget(T, Out);
    addWrittenExpr(D->getValue(), Out);
    return;
  }
  if (auto *E = llvm::dyn_cast<ExprStmt>(S)) {
    addWrittenExpr(E->getExpr(), Out);
    return;
  }
  if (auto *S2 = llvm::dyn_cast<ScopeStmt>(S)) {
    addWrittenExpr(S2->getToken(), Out);
    addWrittenList(S2->getBody(), Out);
    return;
  }
  if (auto *D = llvm::dyn_cast<DetachedStmt>(S)) {
    addWrittenExpr(D->getHandler(), Out);
    addWrittenExpr(D->getCall(), Out);
    return;
  }
  if (auto *Y = llvm::dyn_cast<YieldStmt>(S)) {
    addWrittenExpr(Y->getValue(), Out);
    return;
  }
}


/// The variables an assignment target reads to compute its address: a[i]
/// reads a and i, p^ reads p, r.f reads r, but x := e does not read x.
void PinAnalysis::addTargetReads(Expr *E, VarSet &Out){
  if (!E)
    return;
  if (auto *P = llvm::dyn_cast<ParenExpr>(E)) {
    addTargetReads(P->getInner(), Out);
    return;
  }
  if (llvm::isa<NameRefExpr>(E))
    return;
  if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
    addUsed(F->getBase(), Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
    addUsed(I->getBase(), Out);
    addUsed(I->getIndex(), Out);
    return;
  }
  if (auto *Sl = llvm::dyn_cast<SliceExpr>(E)) {
    addUsed(Sl->getBase(), Out);
    addUsed(Sl->getLo(), Out);
    addUsed(Sl->getHi(), Out);
    return;
  }
  if (auto *D = llvm::dyn_cast<DerefExpr>(E)) {
    addUsed(D->getBase(), Out);
    return;
  }
}


void PinAnalysis::addUsed(Expr *E, VarSet &Out){
  if (!E)
    return;
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
    if (auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl())) {
      Out.insert(V->getAbsoluteRoot() ? V->getAbsoluteRoot() : V);
    } else if (N->getWith()) {
      addUsed(N->getWith()->Record, Out);
    }
    return;
  }
  if (auto *P = llvm::dyn_cast<ParenExpr>(E)) {
    addUsed(P->getInner(), Out);
    return;
  }
  if (auto *U = llvm::dyn_cast<UnaryExpr>(E)) {
    if (U->getOp() == UnaryOp::Old) // the value kept at entry, not x
      return;
    addUsed(U->getOperand(), Out);
    return;
  }
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
    addUsed(B->getLHS(), Out);
    addUsed(B->getRHS(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    if (C->getWith())
      addUsed(C->getWith()->Record, Out);
    addUsed(C->getCalleeValue(), Out);
    for (Expr *A : C->getArgs())
      addUsed(A, Out);
    return;
  }
  if (auto *F = llvm::dyn_cast<FormattedExpr>(E)) {
    addUsed(F->getValue(), Out);
    addUsed(F->getWidth(), Out);
    addUsed(F->getPrecision(), Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
    addUsed(I->getBase(), Out);
    addUsed(I->getIndex(), Out);
    return;
  }
  if (auto *Sl = llvm::dyn_cast<SliceExpr>(E)) {
    addUsed(Sl->getBase(), Out);
    addUsed(Sl->getLo(), Out);
    addUsed(Sl->getHi(), Out);
    return;
  }
  if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
    addUsed(F->getBase(), Out);
    return;
  }
  if (auto *A = llvm::dyn_cast<AddrOfExpr>(E)) {
    addUsed(A->getOperand(), Out);
    return;
  }
  if (auto *D = llvm::dyn_cast<DerefExpr>(E)) {
    addUsed(D->getBase(), Out);
    return;
  }
  if (auto *S = llvm::dyn_cast<SetCtorExpr>(E)) {
    for (const SetElement &El : S->getElements()) {
      addUsed(El.Lo, Out);
      addUsed(El.Hi, Out);
    }
    return;
  }
  if (auto *A = llvm::dyn_cast<AggregateExpr>(E)) {
    for (AggregateElement *El : A->getElements())
      addUsed(El->Value, Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<IndirectCallExpr>(E)) {
    addUsed(C->getCallee(), Out);
    for (Expr *A : C->getArgs())
      addUsed(A, Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<InheritedExpr>(E)) {
    for (Expr *A : I->getImplicitArgs())
      addUsed(A, Out);
    return;
  }
  if (auto *M = llvm::dyn_cast<MoveExpr>(E)) {
    addUsed(M->getOperand(), Out);
    return;
  }
  if (auto *T = llvm::dyn_cast<TemplateExpr>(E)) {
    for (Expr *P : T->getParts())
      addUsed(P, Out);
    return;
  }
  if (auto *T = llvm::dyn_cast<TupleExpr>(E)) {
    for (Expr *X : T->getElements())
      addUsed(X, Out);
    return;
  }
  if (auto *N = llvm::dyn_cast<NamedArgExpr>(E)) {
    addUsed(N->getValue(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
    addUsed(C->getSelector(), Out);
    for (CaseArm *A : C->getArms())
      addUsed(A->getValue(), Out);
    addUsed(C->getElseValue(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CondExpr>(E)) {
    addUsed(C->getCond(), Out);
    addUsed(C->getThen(), Out);
    addUsed(C->getElse(), Out);
    return;
  }
  if (auto *A = llvm::dyn_cast<AwaitExpr>(E)) {
    addUsed(A->getOperand(), Out);
    return;
  }
  if (auto *P = llvm::dyn_cast<PropagateExpr>(E)) {
    addUsed(P->getOperand(), Out);
    return;
  }
  if (auto *S = llvm::dyn_cast<SpawnExpr>(E)) {
    addUsed(S->getCall(), Out);
    return;
  }
  if (auto *S = llvm::dyn_cast<SafeNavExpr>(E)) {
    addUsed(S->getBase(), Out);
    addUsed(S->getAccess(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CoalesceExpr>(E)) {
    addUsed(C->getLeft(), Out);
    addUsed(C->getRight(), Out);
    return;
  }
  if (auto *W = llvm::dyn_cast<WithCopyExpr>(E)) {
    addUsed(W->getBase(), Out);
    for (AggregateElement *El : W->getElements())
      addUsed(El->Value, Out);
    return;
  }
}


void PinAnalysis::addUsedList(llvm::ArrayRef<Stmt *> Body, VarSet &Out){
  for (Stmt *S : Body)
    addUsedStmt(S, Out);
}


void PinAnalysis::addUsedStmt(Stmt *S, VarSet &Out){
  if (!S)
    return;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    addUsedList(C->getBody(), Out);
    return;
  }
  if (auto *P = llvm::dyn_cast<ProcCallStmt>(S)) {
    if (P->getWith())
      addUsed(P->getWith()->Record, Out);
    addUsed(P->getCalleeValue(), Out);
    for (Expr *A : P->getArgs())
      addUsed(A, Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<IndirectCallStmt>(S)) {
    addUsed(I->getCall(), Out);
    return;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (A->isCompound())
      addUsed(A->getTarget(), Out);
    else
      addTargetReads(A->getTarget(), Out);
    addUsed(A->getValue(), Out);
    return;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S)) {
    addUsed(I->getCond(), Out);
    addUsedStmt(I->getThen(), Out);
    addUsedStmt(I->getElse(), Out);
    return;
  }
  if (auto *W = llvm::dyn_cast<WhileStmt>(S)) {
    addUsed(W->getCond(), Out);
    addUsedStmt(W->getBody(), Out);
    return;
  }
  if (auto *R = llvm::dyn_cast<RepeatStmt>(S)) {
    addUsedList(R->getBody(), Out);
    addUsed(R->getCond(), Out);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
    addUsed(F->getVar(), Out);
    addUsed(F->getInit(), Out);
    addUsed(F->getFinal(), Out);
    addUsedStmt(F->getBody(), Out);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForInStmt>(S)) {
    addUsed(F->getVar(), Out);
    addUsed(F->getCollection(), Out);
    addUsedStmt(F->getBody(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
    if (C->getLowered()) {
      addUsedStmt(C->getLowered(), Out);
      return;
    }
    addUsed(C->getSelector(), Out);
    for (CaseArm *A : C->getArms()) {
      for (CaseLabel *L : A->getLabels()) {
        addUsed(L->Lo, Out);
        addUsed(L->Hi, Out);
      }
      addUsedStmt(A->getBody(), Out);
    }
    addUsedList(C->getElseBody(), Out);
    return;
  }
  if (auto *W = llvm::dyn_cast<WithStmt>(S)) {
    for (WithContext *C : W->getRecords())
      addUsed(C->Record, Out);
    addUsedStmt(W->getBody(), Out);
    return;
  }
  if (auto *L = llvm::dyn_cast<LabeledStmt>(S)) {
    addUsedStmt(L->getBody(), Out);
    return;
  }
  if (auto *T = llvm::dyn_cast<TryStmt>(S)) {
    addUsedList(T->getBody(), Out);
    for (ExceptHandler *H : T->getHandlers())
      addUsedStmt(H->getBody(), Out);
    addUsedList(T->getExceptBody(), Out);
    return;
  }
  if (auto *R = llvm::dyn_cast<RaiseStmt>(S)) {
    addUsed(R->getObject(), Out);
    addUsed(R->getAddress(), Out);
    addUsed(R->getFrame(), Out);
    return;
  }
  if (auto *V = llvm::dyn_cast<VarDeclStmt>(S)) {
    addUsed(V->getInit(), Out);
    return;
  }
  if (auto *D = llvm::dyn_cast<DestructureStmt>(S)) {
    for (Expr *T : D->getTargets())
      addUsed(T, Out);
    addUsed(D->getValue(), Out);
    return;
  }
  if (auto *E = llvm::dyn_cast<ExprStmt>(S)) {
    addUsed(E->getExpr(), Out);
    return;
  }
  if (auto *S2 = llvm::dyn_cast<ScopeStmt>(S)) {
    addUsed(S2->getToken(), Out);
    addUsedList(S2->getBody(), Out);
    return;
  }
  if (auto *D = llvm::dyn_cast<DetachedStmt>(S)) {
    addUsed(D->getHandler(), Out);
    addUsed(D->getCall(), Out);
    return;
  }
  if (auto *Y = llvm::dyn_cast<YieldStmt>(S)) {
    addUsed(Y->getValue(), Out);
    return;
  }
}


void PinAnalysis::notePin(VarDecl *V, TryStmt *T, bool InPart){
  if (!Kept)
    return;
  bool IsResult = R->isFunction() && V == R->getResultVar();
  // (Self has no place of its own)
  PresumedLoc Var = SM->getPresumedLoc(
      IsResult || !V->getLocation().isValid() ? R->getLocation()
                                              : V->getLocation());
  PresumedLoc At = T ? SM->getPresumedLoc(T->getBeginLoc()) : Var;
  if (!At.isValid() || isLibraryPath(At.Filename))
    return;
  std::string Name = "'" + V->getName().Spelling.str() + "'";
  if (IsResult)
    Name = "the result of " + Name;
  std::string Why = "the routine frees its owned variables when an exception "
                    "leaves it";
  if (T)
    Why = std::string("written in this try, read ") +
          (!InPart ? "after it"
                   : T->isFinally() ? "in its finally part"
                                    : "in its except part");
  Kept->Lines.insert({At.Filename.str(), At.Line, At.Column,
                      Name + " is kept in memory: " + Why});
  Kept->Vars.insert((Var.Filename + ":" + llvm::Twine(Var.Line) + ":" +
                     llvm::Twine(Var.Column) + ":" + Name).str());
}


void PinAnalysis::pinList(llvm::ArrayRef<Stmt *> Body, VarSet After){
  for (auto It = Body.rbegin(); It != Body.rend(); ++It) {
    pinStmt(*It, After);
    addUsedStmt(*It, After);
  }
}


void PinAnalysis::pinStmt(Stmt *S, const VarSet &After){
  if (!S)
    return;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    pinList(C->getBody(), After);
    return;
  }
  if (auto *T = llvm::dyn_cast<TryStmt>(S)) {
    VarSet InPart;
    for (ExceptHandler *H : T->getHandlers())
      addUsedStmt(H->getBody(), InPart);
    addUsedList(T->getExceptBody(), InPart);
    VarSet Landing = After;
    Landing.insert(InPart.begin(), InPart.end());
    VarSet Written;
    addWrittenList(T->getBody(), Written);
    for (VarDecl *V : Written)
      if (Landing.count(V)) {
        Pins.insert(V);
        notePin(V, T, InPart.count(V));
      }
    pinList(T->getBody(), Landing);
    for (ExceptHandler *H : T->getHandlers())
      pinStmt(H->getBody(), After);
    pinList(T->getExceptBody(), After);
    return;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S)) {
    pinStmt(I->getThen(), After);
    pinStmt(I->getElse(), After);
    return;
  }
  if (auto *W = llvm::dyn_cast<WhileStmt>(S)) {
    VarSet LoopAfter = After;
    addUsed(W->getCond(), LoopAfter);
    addUsedStmt(W->getBody(), LoopAfter);
    pinStmt(W->getBody(), LoopAfter);
    return;
  }
  if (auto *R = llvm::dyn_cast<RepeatStmt>(S)) {
    VarSet LoopAfter = After;
    addUsedList(R->getBody(), LoopAfter);
    addUsed(R->getCond(), LoopAfter);
    pinList(R->getBody(), LoopAfter);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
    VarSet LoopAfter = After;
    addUsed(F->getVar(), LoopAfter);
    addUsed(F->getInit(), LoopAfter);
    addUsed(F->getFinal(), LoopAfter);
    addUsedStmt(F->getBody(), LoopAfter);
    pinStmt(F->getBody(), LoopAfter);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForInStmt>(S)) {
    VarSet LoopAfter = After;
    addUsed(F->getVar(), LoopAfter);
    addUsed(F->getCollection(), LoopAfter);
    addUsedStmt(F->getBody(), LoopAfter);
    pinStmt(F->getBody(), LoopAfter);
    return;
  }
  if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
    for (CaseArm *A : C->getArms())
      pinStmt(A->getBody(), After);
    pinList(C->getElseBody(), After);
    return;
  }
  if (auto *W = llvm::dyn_cast<WithStmt>(S)) {
    pinStmt(W->getBody(), After);
    return;
  }
  if (auto *L = llvm::dyn_cast<LabeledStmt>(S)) {
    pinStmt(L->getBody(), After);
    return;
  }
  if (auto *S2 = llvm::dyn_cast<ScopeStmt>(S)) {
    pinList(S2->getBody(), After);
    return;
  }
}


/// The variables that S writes other than by a plain `x := e`: through
/// a var argument, @x, a for loop, an overlay... (optimization3 item 4).
VarSet PinAnalysis::otherWrites(Stmt *S){
  VarSet Out;
  SkipPlainAssigns = true;
  addWrittenStmt(S, Out);
  SkipPlainAssigns = false;
  return Out;
}


VarSet PinAnalysis::arrayOtherWrites(Stmt *S){
  SkipArrayWrites = true;
  SkipIndexWrites = true; // (`a[i] := e` leaves a's pointer and length alone)
  VarSet Out = otherWrites(S);
  SkipIndexWrites = false;
  SkipArrayWrites = false;
  return Out;
}


VarSet PinAnalysis::run(const VarSet &AtReturn){
  VarSet After = AtReturn;
  if (R->isFunction())
    After.insert(R->getResultVar());
  // Owned variables are freed by an implicit try-finally around the body;
  // its landing reads them, and any write to one happens inside it.
  bool Owned = false;
  for (Decl *D : R->getBody()->getDecls())
    if (auto *V = llvm::dyn_cast<VarDecl>(D)) {
      // A file local is closed on the way out, after the landing.
      if (V->getType() && containsFile(V->getType()))
        After.insert(V);
      if (V->isOwned()) {
        After.insert(V);
        Owned = true;
      }
    }
  if (Owned) {
    VarSet Written;
    addWrittenStmt(R->getBody()->getBody(), Written);
    for (VarDecl *V : Written)
      if (After.count(V)) {
        Pins.insert(V);
        notePin(V, nullptr, false);
      }
  }
  pinStmt(R->getBody()->getBody(), After);
  return Pins;
}


/// Are range / overflow checks on at L? (command line, then {$R±}/{$Q±})
bool CodeGenModule::rangeChecks(SourceLocation L) const{
  return !CGOpts.Directives
             ? CGOpts.RangeChecks
             : CGOpts.Directives->isEnabled(CheckDirectives::Range, L,
                                            CGOpts.RangeChecks);
}

/// In an unchecked block at L: integer values converted to a narrower
/// integer type wrap instead of being range-checked.
bool CodeGenModule::wraps(SourceLocation L) const{
  return CGOpts.Directives &&
         CGOpts.Directives->isEnabled(CheckDirectives::Wrap, L, false);
}

/// In a checked block or expression at L (Wrap explicitly off): integer
/// values converted to a narrower integer type are checked, whatever
/// {$R} says.
bool CodeGenModule::checksConversions(SourceLocation L) const{
  return CGOpts.Directives && CGOpts.Directives->stateAt(
                                  CheckDirectives::Wrap, L) == CheckDirectives::Off;
}

bool CodeGenModule::overflowChecks(SourceLocation L) const{
  return !CGOpts.Directives
             ? CGOpts.OverflowChecks
             : CGOpts.Directives->isEnabled(CheckDirectives::Overflow, L,
                                            CGOpts.OverflowChecks);
}

bool CodeGenModule::pointerMathChecked(SourceLocation L) const{
  return CGOpts.Directives &&
         CGOpts.Directives->stateAt(CheckDirectives::PointerMath, L) ==
             CheckDirectives::Checked;
}

void CodeGenModule::emitPointerAddCheck(PointerType *PT, llvm::Value *Base,
                                        llvm::Value *Delta, SourceLocation L){
  UsesCheckedPointers = true;
  int64_t ElemSize = static_cast<int64_t>(DL.getTypeAllocSize(pointeeMemType(PT)));
  if (ElemSize < 1)
    ElemSize = 1;
  llvm::Value *Bad = B.CreateICmpNE(
      astrCall("__pas_ptr_bad_add", B.getInt32Ty(),
               {Base, Delta, B.getInt64(ElemSize)}),
      B.getInt32(0));
  emitRuntimeCheck(Bad, "pointer arithmetic out of bounds", L);
}

void CodeGenModule::emitPointerIndexCheck(PointerType *PT, llvm::Value *Base,
                                          llvm::Value *Index, SourceLocation L){
  UsesCheckedPointers = true;
  int64_t ElemSize = static_cast<int64_t>(DL.getTypeAllocSize(pointeeMemType(PT)));
  if (ElemSize < 1)
    ElemSize = 1;
  llvm::Value *Bad = B.CreateICmpNE(
      astrCall("__pas_ptr_bad_index", B.getInt32Ty(),
               {Base, Index, B.getInt64(ElemSize)}),
      B.getInt32(0));
  emitRuntimeCheck(Bad, "pointer index out of bounds", L);
}

void CodeGenModule::emitPointerDiffCheck(llvm::Value *LHS, llvm::Value *RHS,
                                         SourceLocation L){
  UsesCheckedPointers = true;
  llvm::Value *Bad = B.CreateICmpNE(
      astrCall("__pas_ptr_bad_diff", B.getInt32Ty(), {LHS, RHS}),
      B.getInt32(0));
  emitRuntimeCheck(
      Bad, "pointer difference requires pointers in the same live allocation", L);
}


/// Ordinal values compare as signed if their host is a signed integer
/// type, unsigned otherwise (byte, word, cardinal, char, boolean, enum).
bool CodeGenModule::isSignedOrdinal(Type *T){
  if (auto *E = llvm::dyn_cast<EnumType>(T->getBase()))
    return E->getLo() < 0; // (A = -1, B)
  return T->isSignedIntegerLike();
}


OrdinalBounds CodeGenModule::storageBounds(Type *T){
  Type *B = T->getBase(); // (a subrange: its host)
  if (B->isEnum()) { // held in 32 bits
    if (isSignedOrdinal(B))
      return {INT32_MIN, INT32_MAX};
    return {0, int64_t(UINT32_MAX)};
  }
  if (B->isBoolean())
    return {0, 255}; // held in a byte
  return getOrdinalBounds(B);
}


/// The loop's hoist scope that covers the index's base: the array whose
/// length check is hoisted, innermost loop last.
/// The loop's hoist scope that covers the index's base: the array whose
/// length this for checks (null: none). Innermost loop last.
const std::pair<VarDecl *, llvm::Value *> *CodeGenModule::checkedScopeOf(const Expr *E) const{
  // E is the array itself: only a plain variable has a hoisted data pointer.
  // For `keep[i]` (the base of `keep[i][j]`), countedBase would look through
  // the index and give `keep`, whose data is the wrong level.
  const Expr *U = unwrapConst(const_cast<Expr *>(E));
  while (auto *P = llvm::dyn_cast<ParenExpr>(U))
    U = unwrapConst(P->getInner());
  if (!llvm::isa<NameRefExpr>(U))
    return nullptr;
  auto *V = countedBase(E);
  if (!V)
    return nullptr;
  for (size_t I = CheckedBases.size(); I > 0; --I)
    if (CheckedBases[I - 1].first == V)
      return &CheckedBases[I - 1];
  return nullptr;
}


/// An integer expression as i32 (field widths, string positions).
llvm::Value *CodeGenModule::emitI32(Expr *E){
  return B.CreateTrunc(toI64(visitExpr(E), E->getType()), B.getInt32Ty());
}


/// The new length E of a string of at most Max characters (SetLength), as
/// i32: what does not fit one is not cut to its low bits.
llvm::Value *CodeGenModule::emitStringCount(Expr *E, int64_t Max){
  OrdinalBounds Of = storageBounds(E->getType());
  int64_t C;
  if ((Of.Lo >= INT32_MIN && Of.Hi <= INT32_MAX) ||
      (constInt(E, C) && C >= 0 && C <= INT32_MAX))
    return emitI32(E);
  llvm::Value *N = toI64(visitExpr(E), E->getType());
  return astrCall("__pas_string_count", B.getInt32Ty(),
                  {N, B.getInt32(!isSignedOrdinal(E->getType())),
                   B.getInt32(static_cast<uint32_t>(Max))});
}


/// The no-wrap flags for an element index: `nuw` when the index is a
/// plain variable whose range the analysis knows at or above LoNeeded
/// and small enough that the scaled offset stays inside 64 bits
/// (llvm-23.md LB-1). Inbounds is the GEP's own.
llvm::GEPNoWrapFlags CodeGenModule::indexFlags(Expr *Idx, int64_t LoNeeded){
  auto *N = llvm::dyn_cast<NameRefExpr>(unwrapConst(Idx));
  auto *VD =
      N ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl()) : nullptr;
  if (!VD)
    return llvm::GEPNoWrapFlags::inBounds();
  auto It = VarRanges.find(VD);
  if (It == VarRanges.end())
    return llvm::GEPNoWrapFlags::inBounds();
  const ValueRange &R = It->second;
  if (!R.Known || R.Lo < LoNeeded || R.Hi > LoNeeded + (int64_t(1) << 30))
    return llvm::GEPNoWrapFlags::inBounds();
  return llvm::GEPNoWrapFlags::fromRaw(
      llvm::GEPNoWrapFlags::inBounds().getRaw() |
      llvm::GEPNoWrapFlags::noUnsignedWrap().getRaw());
}


unsigned CodeGenModule::intBits(Type *T){
  if (T->getBase()->isEnum())
    return 32; // (one with negative values is a signed ordinal)
  return llvm::cast<IntegerType>(T->getBase())->getBits();
}


/// Widens an ordinal register value to i64 for range comparisons.
llvm::Value *CodeGenModule::toI64(llvm::Value *V, Type *T){
  return isSignedOrdinal(T) ? B.CreateSExt(V, B.getInt64Ty())
                            : B.CreateZExt(V, B.getInt64Ty());
}


/// The range of an already emitted integer value: a literal, a load of an
/// active loop variable, or a result noted by the arithmetic below.
CodeGenModule::ValueRange CodeGenModule::rangeOfValue(const llvm::Value *V) const {
  if (CGOpts.NoCheckElision)
    return {};
  auto It = ValueRanges.find(V);
  if (It != ValueRanges.end())
    return It->second;
  if (auto *C = llvm::dyn_cast<llvm::ConstantInt>(V))
    if (C->getBitWidth() <= 64)
      return {true, C->getSExtValue(), C->getSExtValue()};
  return {};
}


/// (Not for a constant: those are shared, and rangeOfValue knows their
/// exact range.)
void CodeGenModule::noteRange(const llvm::Value *V, ValueRange R){
  if (R.Known && !llvm::isa<llvm::Constant>(V))
    ValueRanges[V] = R;
}


/// Sets (or, R unknown, forgets) the range of a variable of RangeLocals.
/// Inside a loop that bounds it, a forgotten range is that bound, and any
/// stored range is clamped to it.
void CodeGenModule::setVarRange(VarDecl *V, ValueRange R){
  invalidateRangeLocalLength(V);
  auto It = LoopRanges.find(V);
  if (It != LoopRanges.end()) {
    if (!R.Known) {
      R = It->second;
    } else {
      R.Lo = std::max(R.Lo, It->second.Lo);
      R.Hi = std::min(R.Hi, It->second.Hi);
      if (R.Lo > R.Hi)
        R = It->second;
    }
  }
  if (R.Known)
    VarRanges[V] = R;
  else
    VarRanges.erase(V);
}


/// The variables of RangeLocals that S may write.
VarSet CodeGenModule::rangeLocalsWrittenBy(Stmt *S){
  VarSet All, Out;
  PinAnalysis(CurRoutine).writtenBy(S, All);
  for (VarDecl *V : All)
    if (RangeLocals.count(V))
      Out.insert(V);
  return Out;
}


void CodeGenModule::forgetRanges(const VarSet &Vars){
  for (VarDecl *V : Vars)
    setVarRange(V, {});
}


CodeGenModule::FloatBound
CodeGenModule::floatBoundOfValue(const llvm::Value *V) const {
  auto It = FloatBounds.find(V);
  if (It != FloatBounds.end())
    return It->second;
  if (auto *C = llvm::dyn_cast<llvm::ConstantFP>(V)) {
    if (C->getType()->isDoubleTy()) {
      const llvm::APFloat &F = C->getValueAPF();
      if (!F.isNaN()) {
        double Val = F.convertToDouble();
        return {Val >= 0.0, Val != 0.0, Val > 0.0 ? Val : 0.0};
      }
    }
  }
  return {};
}


void CodeGenModule::noteFloatBound(const llvm::Value *V, FloatBound B){
  if ((B.NonNegOrNaN || B.NonZero || B.MinPos > 0.0) &&
      !llvm::isa<llvm::Constant>(V))
    FloatBounds[V] = B;
}


void CodeGenModule::setRealFloatBound(VarDecl *V, FloatBound B){
  if (B.NonNegOrNaN || B.NonZero || B.MinPos > 0.0)
    VarFloatBounds[V] = B;
  else
    VarFloatBounds.erase(V);
}


VarSet CodeGenModule::realRangeLocalsWrittenBy(Stmt *S){
  VarSet All, Out;
  PinAnalysis(CurRoutine).writtenBy(S, All);
  for (VarDecl *V : All)
    if (RealRangeLocals.count(V))
      Out.insert(V);
  return Out;
}


void CodeGenModule::forgetRealBounds(const VarSet &Vars){
  for (VarDecl *V : Vars)
    VarFloatBounds.erase(V);
}


/// A bare variable reference, unwrapping parens and const wrappers.
NameRefExpr *CodeGenModule::plainVarRef(const Expr *E){
  return llvm::dyn_cast_or_null<NameRefExpr>(unwrapConst(const_cast<Expr *>(E)));
}


/// The base's variable when E reads or writes a counted type (dynamic
/// array, open array, array of const) through a plain variable of the
/// routine itself (never captured: a nested routine or a spawn block
/// could write it unseen).
VarDecl *CodeGenModule::countedBase(const Expr *E) const{
  E = unwrapConst(const_cast<Expr *>(E));
  if (auto *P = llvm::dyn_cast<ParenExpr>(E))
    return countedBase(P->getInner());
  if (llvm::isa<FieldExpr>(E))
    return nullptr;
  const Expr *Base = E;
  if (auto *I = llvm::dyn_cast<IndexExpr>(E))
    Base = I->getBase();
  auto *N = plainVarRef(Base);
  if (!N || N->getWith())
    return nullptr;
  auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
  if (!V || V->isCaptured() || !V->getType() || V->getAbsoluteRoot())
    return nullptr;
  Type *T = V->getType();
  if (!T->isDynArray() && !T->isOpenArray() && !T->isSpan())
    return nullptr;
  if (V->getOwner() != CurRoutine) {
    // A global: only when the routine is flat — no nested routines in
    // its declarations (none of them — however deep — could otherwise
    // write the global's length with no var parameter to see).
    if (CurRoutine && CurRoutine->getBody())
      for (Decl *ND : CurRoutine->getBody()->getDecls())
        if (llvm::isa<RoutineDecl>(ND))
          return nullptr;
  }
  return V;
}


void CodeGenModule::hoistWalk(const Stmt *S, HoistWalk &W, bool Unconditional) const{
  if (!S)
    return;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *X : C->getBody())
      hoistWalk(X, W, Unconditional);
    return;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    hoistExpr(A->getTarget(), W, Unconditional);
    hoistExpr(A->getValue(), W, Unconditional);
    return;
  }
  if (auto *P = llvm::dyn_cast<ProcCallStmt>(S)) {
    if (!P->getDecl() || P->getCalleeValue()) {
      W.Bail = true;
      return;
    }
    if (auto *B = llvm::dyn_cast<BuiltinDecl>(P->getDecl())) {
      switch (B->getBuiltinKind()) {
      case BuiltinKind::Break:
      case BuiltinKind::Continue:
      case BuiltinKind::Exit:
      case BuiltinKind::Halt:
      case BuiltinKind::GetMem:
      case BuiltinKind::FreeMem:
      case BuiltinKind::ReallocMem:
        W.Bail = true;
        return;
      default:
        break;
      }
    } else if (llvm::isa<RoutineDecl>(P->getDecl())) {
      W.HasCall = true;
    }
    if (P->getWith())
      hoistExpr(P->getWith()->Record, W, Unconditional);
    for (Expr *A : P->getArgs())
      hoistExpr(A, W, Unconditional);
    return;
  }
  if (llvm::isa<IndirectCallStmt>(S)) {
    W.Bail = true;
    return;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S)) {
    hoistExpr(I->getCond(), W, Unconditional);
    // the accesses inside are conditional
    hoistWalk(I->getThen(), W, false);
    if (I->getElse())
      hoistWalk(I->getElse(), W, false);
    return;
  }
  if (auto *W2 = llvm::dyn_cast<WhileStmt>(S)) {
    hoistExpr(W2->getCond(), W, Unconditional);
    // the cond may run unseen rounds: its accesses are conditional
    hoistWalk(W2->getBody(), W, false);
    return;
  }
  if (auto *R = llvm::dyn_cast<RepeatStmt>(S)) {
    for (Stmt *X : R->getBody())
      hoistWalk(X, W, Unconditional);
    hoistExpr(R->getCond(), W, Unconditional);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
    hoistExpr(F->getInit(), W, Unconditional);
    hoistExpr(F->getFinal(), W, Unconditional);
    bool AlwaysEnters = false;
    int64_t Lo = 0, Hi = 0;
    if (constInt(F->getInit(), Lo) && constInt(F->getFinal(), Hi))
      AlwaysEnters = F->isDownto() ? (Lo >= Hi) : (Lo <= Hi);
    hoistWalk(F->getBody(), W, Unconditional && AlwaysEnters);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForInStmt>(S)) {
    hoistExpr(F->getCollection(), W, Unconditional);
    // (a collection may be empty: its body's accesses are conditional)
    hoistWalk(F->getBody(), W, false);
    return;
  }
  if (llvm::isa<TryStmt>(S)) {
    W.Bail = true;
    return;
  }
  if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
    if (C->getLowered()) {
      hoistWalk(C->getLowered(), W, Unconditional);
      return;
    }
    hoistExpr(C->getSelector(), W, Unconditional);
    for (CaseArm *A : C->getArms()) {
      for (CaseLabel *L : A->getLabels()) {
        hoistExpr(L->Lo, W, Unconditional);
        if (L->Hi)
          hoistExpr(L->Hi, W, Unconditional);
      }
      hoistWalk(A->getBody(), W, false);
    }
    for (Stmt *X : C->getElseBody())
      hoistWalk(X, W, false);
    return;
  }
  if (auto *W2 = llvm::dyn_cast<WithStmt>(S)) {
    // the records' own evaluations may name arrays
    for (WithContext *X : W2->getRecords())
      if (X->Record)
        hoistExpr(X->Record, W, Unconditional);
    hoistWalk(W2->getBody(), W, Unconditional);
    return;
  }
  if (auto *L = llvm::dyn_cast<LabeledStmt>(S)) {
    (void)L;
    W.Bail = true; // a goto target inside
    return;
  }
  if (llvm::isa<ScopeStmt>(S) || llvm::isa<ExprStmt>(S) ||
      llvm::isa<VarDeclStmt>(S) || llvm::isa<DestructureStmt>(S) ||
      llvm::isa<RaiseStmt>(S) || llvm::isa<GotoStmt>(S) ||
      llvm::isa<YieldStmt>(S) || llvm::isa<DetachedStmt>(S))
    W.Bail = true;
}


void CodeGenModule::hoistExpr(const Expr *E, HoistWalk &W, bool Unconditional) const{
  if (!E)
    return;
  E = unwrapConst(const_cast<Expr *>(E));
  if (auto *P = llvm::dyn_cast<ParenExpr>(E))
    return hoistExpr(P->getInner(), W, Unconditional);
  if (llvm::isa<SpawnExpr>(E) || llvm::isa<AwaitExpr>(E) ||
      llvm::isa<PropagateExpr>(E) ||
      llvm::isa<MoveExpr>(E) || llvm::isa<AddrOfExpr>(E) ||
      llvm::isa<IndirectCallExpr>(E) || llvm::isa<DerefExpr>(E) ||
      llvm::isa<SafeNavExpr>(E)) {
    W.Bail = true;
    return;
  }
  if (auto *I = llvm::dyn_cast<InheritedExpr>(E)) {
    W.HasCall = true;
    for (Expr *A : I->getImplicitArgs())
      hoistExpr(A, W, Unconditional);
    return;
  }
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    if (!C->getDecl()) {
      W.Bail = true;
      return;
    }
    if (auto *B = llvm::dyn_cast<BuiltinDecl>(C->getDecl())) {
      switch (B->getBuiltinKind()) {
      case BuiltinKind::GetMem:
      case BuiltinKind::FreeMem:
      case BuiltinKind::ReallocMem:
        W.Bail = true;
        return;
      default:
        break;
      }
    } else if (llvm::isa<RoutineDecl>(C->getDecl())) {
      W.HasCall = true;
    }
    if (C->getWith())
      hoistExpr(C->getWith()->Record, W, Unconditional);
    hoistExpr(C->getCalleeValue(), W, Unconditional);
    for (Expr *A : C->getArgs())
      hoistExpr(A, W, Unconditional);
    return;
  }
  if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
    hoistExpr(I->getBase(), W, Unconditional);
    hoistExpr(I->getIndex(), W, Unconditional);
    // an element access of a counted type (whose base is a plain
    // variable), recorded: bare index, and whether unconditional
    if (auto *V = countedBase(E)) {
      int64_t Off = 0;
      bool Bare = loopIndexOffset(I->getIndex(), Off);
      bool ChecksMatch =
          rangeChecks(I->getIndex()->getBeginLoc()) == W.WantChecks;
      W.touch(V, const_cast<Expr *>(I->getBase()), Bare, Unconditional,
              ChecksMatch, Off);
    }
    return;
  }
  if (auto *Sl = llvm::dyn_cast<SliceExpr>(E)) {
    hoistExpr(Sl->getBase(), W, Unconditional);
    hoistExpr(Sl->getLo(), W, Unconditional);
    hoistExpr(Sl->getHi(), W, Unconditional);
    return;
  }
  if (auto *F = llvm::dyn_cast<FieldExpr>(E))
    return hoistExpr(F->getBase(), W, Unconditional);
  if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
    return hoistExpr(U->getOperand(), W, Unconditional);
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
    bool ShortCircuit =
        (B->getOp() == BinaryOp::And || B->getOp() == BinaryOp::Or) &&
        B->getLHS()->getType() && B->getLHS()->getType()->isBoolean();
    hoistExpr(B->getLHS(), W, Unconditional);
    hoistExpr(B->getRHS(), W, ShortCircuit ? false : Unconditional);
    return;
  }
  if (auto *F = llvm::dyn_cast<FormattedExpr>(E)) {
    hoistExpr(F->getValue(), W, Unconditional);
    hoistExpr(F->getWidth(), W, Unconditional);
    hoistExpr(F->getPrecision(), W, Unconditional);
    return;
  }
  if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
    hoistExpr(C->getSelector(), W, Unconditional);
    for (CaseArm *A : C->getArms())
      hoistExpr(A->getValue(), W, false);
    hoistExpr(C->getElseValue(), W, false);
    return;
  }
  if (auto *C = llvm::dyn_cast<CondExpr>(E)) {
    hoistExpr(C->getCond(), W, Unconditional);
    hoistExpr(C->getThen(), W, false);
    hoistExpr(C->getElse(), W, false);
    return;
  }
  if (auto *C = llvm::dyn_cast<CoalesceExpr>(E)) {
    hoistExpr(C->getLeft(), W, Unconditional);
    hoistExpr(C->getRight(), W, false);
    return;
  }
  if (auto *SC = llvm::dyn_cast<SetCtorExpr>(E)) {
    for (const SetElement &El : SC->getElements()) {
      hoistExpr(El.Lo, W, Unconditional);
      hoistExpr(El.Hi, W, Unconditional);
    }
    return;
  }
  if (auto *AG = llvm::dyn_cast<AggregateExpr>(E)) {
    for (AggregateElement *El : AG->getElements())
      hoistExpr(El->Value, W, Unconditional);
    return;
  }
  if (auto *TM = llvm::dyn_cast<TemplateExpr>(E)) {
    for (Expr *P : TM->getParts())
      hoistExpr(P, W, Unconditional);
    return;
  }
  if (auto *TP = llvm::dyn_cast<TupleExpr>(E)) {
    for (Expr *X : TP->getElements())
      hoistExpr(X, W, Unconditional);
    return;
  }
  if (auto *NA = llvm::dyn_cast<NamedArgExpr>(E)) {
    hoistExpr(NA->getValue(), W, Unconditional);
    return;
  }
  if (auto *WC = llvm::dyn_cast<WithCopyExpr>(E)) {
    hoistExpr(WC->getBase(), W, Unconditional);
    for (AggregateElement *El : WC->getElements())
      hoistExpr(El->Value, W, Unconditional);
    return;
  }
}


bool CodeGenModule::loopIndexOffset(const Expr *Idx, int64_t &Off) const{
  auto IsControl = [&](const Expr *X) {
    auto *N = plainVarRef(X);
    return N && !N->getWith() && N->getDecl() == CurForVar;
  };
  Off = 0;
  if (IsControl(Idx))
    return true;
  // i + c, c + i, i - c: only for a signed control variable, whose sum is
  // computed in a signed type (so that it is exact where it is checked).
  auto *B = llvm::dyn_cast<BinaryExpr>(unwrapConst(const_cast<Expr *>(Idx)));
  if (!B || B->getOperator() || !CurForVar || !CurForVar->getType() ||
      !isSignedOrdinal(CurForVar->getType()) || !B->getType() ||
      !B->getType()->isIntegerLike() || !isSignedOrdinal(B->getType()) ||
      !B->getOperandType() || !isSignedOrdinal(B->getOperandType()))
    return false;
  int64_t C = 0;
  const int64_t Limit = int64_t(1) << 30;
  if (B->getOp() == BinaryOp::Add) {
    if (IsControl(B->getLHS()) && constInt(B->getRHS(), C))
      Off = C;
    else if (IsControl(B->getRHS()) && constInt(B->getLHS(), C))
      Off = C;
    else
      return false;
  } else if (B->getOp() == BinaryOp::Sub) {
    if (IsControl(B->getLHS()) && constInt(B->getRHS(), C))
      Off = -C;
    else
      return false;
  } else {
    return false;
  }
  return Off >= -Limit && Off <= Limit;
}


/// The bases the loop hoists: every access's index is the control variable
/// plus or minus a constant, unconditional, with nothing that bails. Null
/// on none.
llvm::SmallVector<std::pair<VarDecl *, Expr *>, 2>
CodeGenModule::hoistableBases(ForStmt *S){
  llvm::SmallVector<std::pair<VarDecl *, Expr *>, 2> Out;
  HoistOffsets.clear();
  if (CGOpts.NoCheckElision || Eliding) // (a proved check needs no other place)
    return Out;
  auto *ForN = S->getVar() ? llvm::dyn_cast<NameRefExpr>(S->getVar()) : nullptr;
  auto *Var = ForN ? llvm::dyn_cast_or_null<VarDecl>(ForN->getDecl()) : nullptr;
  if (!Var)
    return Out;
  VarDecl *SavedForVar = CurForVar;
  CurForVar = Var;
  HoistWalk W;
  W.WantChecks = rangeChecks(S->getInit()->getBeginLoc());
  hoistWalk(S->getBody(), W, true);
  hoistExpr(S->getInit(), W, true);
  hoistExpr(S->getFinal(), W, true);
  CurForVar = SavedForVar;
  if (W.Bail)
    return Out;
  VarSet Written;
  PinAnalysis(CurRoutine).directWrites(S->getBody(), Written);
  if (Written.count(Var) ||
      (W.HasCall && (!CurRoutine || Var->getOwner() != CurRoutine)))
    return Out; // the control variable may be written inside
  for (const HoistEntry &E : W.Entries) {
    auto *BaseExpr = plainVarRef(E.Base);
    auto *Base =
        BaseExpr ? llvm::dyn_cast_or_null<VarDecl>(BaseExpr->getDecl())
                 : nullptr;
    if (!E.Bare || E.Conditional || E.BadChecks || !Base ||
        Written.count(Base))
      continue;
    if (W.HasCall && (!CurRoutine || E.V->getOwner() != CurRoutine))
      continue;
    Out.push_back({E.V, E.Base});
    HoistOffsets[E.V] = {E.MinOff, E.MaxOff};
  }
  return Out;
}


namespace {
static bool aliasWriteUnsafeBuiltin(BuiltinKind BK) {
  switch (BK) {
  case BuiltinKind::Length:
  case BuiltinKind::Copy:
  case BuiltinKind::Pos:
  case BuiltinKind::Concat:
  case BuiltinKind::Ord:
  case BuiltinKind::Chr:
  case BuiltinKind::High:
  case BuiltinKind::Low:
  case BuiltinKind::SizeOf:
  case BuiltinKind::OffsetOf:
  case BuiltinKind::Assigned:
  case BuiltinKind::Succ:
  case BuiltinKind::Pred:
  case BuiltinKind::Abs:
  case BuiltinKind::Sqr:
  case BuiltinKind::Odd:
  case BuiltinKind::UpCase:
  case BuiltinKind::Inc:
  case BuiltinKind::Dec:
  case BuiltinKind::SetLength:
  case BuiltinKind::Write:
  case BuiltinKind::Writeln:
  case BuiltinKind::Break:
  case BuiltinKind::Continue:
  case BuiltinKind::Exit:
  case BuiltinKind::Halt:
    return false;
  default:
    return true;
  }
}

static bool hasExternalAliasWritesExpr(Expr *E, VarSet *AnsiWritten = nullptr,
                                       VarSet *DynAlias = nullptr);
static bool hasExternalAliasWritesStmt(Stmt *S, VarSet *AnsiWritten = nullptr,
                                       VarSet *DynAlias = nullptr);

static bool hasExternalAliasWritesTarget(Expr *E, VarSet *AnsiWritten = nullptr,
                                         VarSet *DynAlias = nullptr,
                                         bool IsAddr = false) {
  if (!E)
    return false;
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
    if (!N->getWith()) {
      if (auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl())) {
        if (AnsiWritten)
          AnsiWritten->insert(V);
        if (DynAlias && IsAddr)
          DynAlias->insert(V);
      }
    }
    return false;
  }
  if (llvm::isa<DerefExpr>(E) || llvm::isa<SafeNavExpr>(E))
    return true;
  if (auto *I = llvm::dyn_cast<IndexExpr>(E))
    return hasExternalAliasWritesTarget(I->getBase(), AnsiWritten, DynAlias, IsAddr) ||
           hasExternalAliasWritesExpr(I->getIndex(), AnsiWritten, DynAlias);
  if (auto *F = llvm::dyn_cast<FieldExpr>(E))
    return hasExternalAliasWritesTarget(F->getBase(), AnsiWritten, DynAlias, IsAddr);
  return hasExternalAliasWritesExpr(E, AnsiWritten, DynAlias);
}

static bool hasExternalAliasWritesExpr(Expr *E, VarSet *AnsiWritten,
                                       VarSet *DynAlias) {
  if (!E)
    return false;
  E = const_cast<Expr *>(E);
  if (auto *P = llvm::dyn_cast<ParenExpr>(E))
    return hasExternalAliasWritesExpr(P->getInner(), AnsiWritten, DynAlias);
  if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
    return U->getOperator() || hasExternalAliasWritesExpr(U->getOperand(), AnsiWritten, DynAlias);
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E))
    return B->getOperator() || hasExternalAliasWritesExpr(B->getLHS(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(B->getRHS(), AnsiWritten, DynAlias);
  if (auto *I = llvm::dyn_cast<IndexExpr>(E))
    return I->getProperty() || hasExternalAliasWritesExpr(I->getBase(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(I->getIndex(), AnsiWritten, DynAlias);
  if (auto *Sl = llvm::dyn_cast<SliceExpr>(E))
    return hasExternalAliasWritesExpr(Sl->getBase(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(Sl->getLo(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(Sl->getHi(), AnsiWritten, DynAlias);
  if (auto *F = llvm::dyn_cast<FieldExpr>(E))
    return (!F->getConstRef() &&
            !llvm::isa_and_nonnull<FieldDecl>(F->getMember())) ||
           hasExternalAliasWritesExpr(F->getBase(), AnsiWritten, DynAlias);
  if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
    for (CaseArm *A : C->getArms())
      if (hasExternalAliasWritesExpr(A->getValue(), AnsiWritten, DynAlias))
        return true;
    return hasExternalAliasWritesExpr(C->getSelector(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(C->getElseValue(), AnsiWritten, DynAlias);
  }
  if (auto *C = llvm::dyn_cast<CondExpr>(E))
    return hasExternalAliasWritesExpr(C->getCond(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(C->getThen(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(C->getElse(), AnsiWritten, DynAlias);
  if (auto *SC = llvm::dyn_cast<SetCtorExpr>(E)) {
    for (const SetElement &El : SC->getElements())
      if (hasExternalAliasWritesExpr(El.Lo, AnsiWritten, DynAlias) ||
          hasExternalAliasWritesExpr(El.Hi, AnsiWritten, DynAlias))
        return true;
    return false;
  }
  if (auto *AO = llvm::dyn_cast<AddrOfExpr>(E)) {
    hasExternalAliasWritesTarget(AO->getOperand(), AnsiWritten, DynAlias, /*IsAddr=*/true);
    return false;
  }
  if (auto *WC = llvm::dyn_cast<WithCopyExpr>(E)) {
    if (hasExternalAliasWritesExpr(WC->getBase(), AnsiWritten, DynAlias))
      return true;
    for (AggregateElement *El : WC->getElements())
      if (hasExternalAliasWritesExpr(El->Value, AnsiWritten, DynAlias))
        return true;
    return false;
  }
  if (llvm::isa<IndirectCallExpr>(E) || llvm::isa<InheritedExpr>(E) ||
      llvm::isa<SpawnExpr>(E) || llvm::isa<AwaitExpr>(E) ||
      llvm::isa<MoveExpr>(E) || llvm::isa<SafeNavExpr>(E) ||
      llvm::isa<CoalesceExpr>(E) || llvm::isa<PropagateExpr>(E))
    return true;
  if (auto *Call = llvm::dyn_cast<CallExpr>(E)) {
    if (Call->isMethodCast() || Call->getCalleeValue() || Call->getWith())
      return true;
    for (Expr *Arg : Call->getArgs())
      if (hasExternalAliasWritesExpr(Arg, AnsiWritten, DynAlias))
        return true;
    if (Call->isVarCast())
      return false;
    if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(Call->getDecl())) {
      BuiltinKind BK = BD->getBuiltinKind();
      if (BK == BuiltinKind::SetLength || BK == BuiltinKind::Inc ||
          BK == BuiltinKind::Dec) {
        if (!Call->getArgs().empty())
          hasExternalAliasWritesTarget(Call->getArgs()[0], AnsiWritten, DynAlias);
      }
      return aliasWriteUnsafeBuiltin(BK);
    }
    if (auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(Call->getDecl())) {
      auto Params = RD->getParams();
      auto Args = Call->getArgs();
      for (size_t I = 0; I < Args.size() && I < Params.size(); ++I)
        if (Params[I]->isVarParam() || Params[I]->isOutParam())
          hasExternalAliasWritesTarget(Args[I], AnsiWritten, DynAlias);
      return !CodeGenModule::routineWritesOnlyLocals(RD);
    }
    return true;
  }
  return false;
}

static bool hasExternalAliasWritesStmt(Stmt *S, VarSet *AnsiWritten,
                                       VarSet *DynAlias) {
  if (!S)
    return false;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *X : C->getBody())
      if (hasExternalAliasWritesStmt(X, AnsiWritten, DynAlias))
        return true;
    return false;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S))
    return hasExternalAliasWritesTarget(A->getTarget(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(A->getValue(), AnsiWritten, DynAlias);
  if (auto *I = llvm::dyn_cast<IfStmt>(S))
    return hasExternalAliasWritesExpr(I->getCond(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesStmt(I->getThen(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesStmt(I->getElse(), AnsiWritten, DynAlias);
  if (auto *W = llvm::dyn_cast<WhileStmt>(S))
    return hasExternalAliasWritesExpr(W->getCond(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesStmt(W->getBody(), AnsiWritten, DynAlias);
  if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
    for (Stmt *X : Rp->getBody())
      if (hasExternalAliasWritesStmt(X, AnsiWritten, DynAlias))
        return true;
    return hasExternalAliasWritesExpr(Rp->getCond(), AnsiWritten, DynAlias);
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
    hasExternalAliasWritesTarget(F->getVar(), AnsiWritten, DynAlias);
    return hasExternalAliasWritesExpr(F->getInit(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(F->getFinal(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesStmt(F->getBody(), AnsiWritten, DynAlias);
  }
  if (auto *Cs = llvm::dyn_cast<CaseStmt>(S)) {
    if (Cs->getLowered())
      return hasExternalAliasWritesStmt(Cs->getLowered(), AnsiWritten,
                                        DynAlias);
    if (hasExternalAliasWritesExpr(Cs->getSelector(), AnsiWritten, DynAlias))
      return true;
    for (CaseArm *A : Cs->getArms())
      if (hasExternalAliasWritesStmt(A->getBody(), AnsiWritten, DynAlias))
        return true;
    for (Stmt *X : Cs->getElseBody())
      if (hasExternalAliasWritesStmt(X, AnsiWritten, DynAlias))
        return true;
    return false;
  }
  if (auto *PC = llvm::dyn_cast<ProcCallStmt>(S)) {
    if (PC->getCalleeValue() || PC->getWith())
      return true;
    for (Expr *Arg : PC->getArgs())
      if (hasExternalAliasWritesExpr(Arg, AnsiWritten, DynAlias))
        return true;
    if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(PC->getDecl())) {
      BuiltinKind BK = BD->getBuiltinKind();
      if (BK == BuiltinKind::SetLength || BK == BuiltinKind::Inc ||
          BK == BuiltinKind::Dec) {
        if (!PC->getArgs().empty())
          hasExternalAliasWritesTarget(PC->getArgs()[0], AnsiWritten, DynAlias);
      }
      return aliasWriteUnsafeBuiltin(BK);
    }
    if (auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(PC->getDecl())) {
      auto Params = RD->getParams();
      auto Args = PC->getArgs();
      for (size_t I = 0; I < Args.size() && I < Params.size(); ++I)
        if (Params[I]->isVarParam() || Params[I]->isOutParam())
          hasExternalAliasWritesTarget(Args[I], AnsiWritten, DynAlias);
      return !CodeGenModule::routineWritesOnlyLocals(RD);
    }
    return true;
  }
  if (auto *VD = llvm::dyn_cast<VarDeclStmt>(S))
    return hasExternalAliasWritesStmt(VD->getInitAssign(), AnsiWritten, DynAlias) ||
           hasExternalAliasWritesExpr(VD->getInit(), AnsiWritten, DynAlias);
  if (auto *ES = llvm::dyn_cast<ExprStmt>(S))
    return hasExternalAliasWritesExpr(ES->getExpr(), AnsiWritten, DynAlias);
  if (llvm::isa<EmptyStmt>(S) || llvm::isa<GotoStmt>(S))
    return false;
  return true;
}

static bool hasExternalAliasWrites(RoutineDecl *R, VarSet &AnsiWritten,
                                   VarSet *DynAlias = nullptr) {
  if (!R || !R->getBody() || !R->getBody()->getBody())
    return true;
  for (VarDecl *P : R->getParams())
    if (P->isVarParam() || P->isOutParam())
      return true;
  return hasExternalAliasWritesStmt(R->getBody()->getBody(), &AnsiWritten,
                                    DynAlias);
}
} // namespace


/// Chooses RangeLocals for R, each starting at 0 (the value every scalar
/// local starts with, see emitZeroInit).
void CodeGenModule::initRangeLocals(RoutineDecl *R){
  RangeLocals.clear();
  LoopRanges.clear();
  ImmutableAnsiVars.clear();
  RealRangeLocals.clear();
  VarFloatBounds.clear();
  FloatBounds.clear();
  TrackableDynVars.clear();
  DynConstLen.clear();
  ActiveDynGrows.clear();
  VarLengthOf.clear();
  ActiveLengthBounds.clear();
  // (a label: a goto may arrive with any value)
  for (Decl *D : R->getBody()->getDecls())
    if (llvm::isa<LabelDecl>(D))
      return;
  VarSet Other = PinAnalysis(R).otherWrites(R->getBody()->getBody());
  VarSet AnsiWritten, DynAlias;
  bool AliasWrites = hasExternalAliasWrites(R, AnsiWritten, &DynAlias);
  for (Decl *D : R->getBody()->getDecls()) {
    auto *V = llvm::dyn_cast<VarDecl>(D);
    if (!V || (V->getVarKind() != VarDecl::Variable &&
               V->getVarKind() != VarDecl::Result) ||
        V->isTypedConst() || V->isInitializedVar() || V->isInline() ||
        V->getAbsolute() || V->getAbsoluteRoot() || V->isCaptured() ||
        V->isOwned())
      continue;
    if (!AnsiWritten.count(V) && !Other.count(V) &&
        V->getVarKind() == VarDecl::Variable &&
        V->getType() && V->getType()->isAnsiString())
      ImmutableAnsiVars.insert(V);
    if (!AliasWrites && !DynAlias.count(V) &&
        V->getType() && V->getType()->isDynArray()) {
      TrackableDynVars.insert(V);
      DynConstLen[V] = 0;
    }
    if (V->getVarKind() == VarDecl::Variable && !Other.count(V) &&
        V->getType() && V->getType()->isReal()) {
      RealRangeLocals.insert(V);
      VarFloatBounds[V] = {true, false, 0.0};
    }
    if (V->getVarKind() != VarDecl::Variable || Other.count(V) ||
        !V->getType() || !V->getType()->isOrdinal() ||
        !isSignedOrdinal(V->getType()))
      continue;
    RangeLocals.insert(V);
    VarRanges[V] = {true, 0, 0};
  }
  if (!AliasWrites) {
    if (R->isFunction()) {
      if (VarDecl *Res = R->getResultVar();
          Res && !Res->getAbsolute() && !Res->getAbsoluteRoot() &&
          !Res->isCaptured() && !Res->isOwned() && !DynAlias.count(Res) &&
          Res->getType() && Res->getType()->isDynArray()) {
        TrackableDynVars.insert(Res);
        DynConstLen[Res] = 0;
      }
    }
    for (VarDecl *P : R->getParams()) {
      if (P->isVarParam() || P->isOutParam() || isByRef(P) ||
          P->getAbsolute() || P->getAbsoluteRoot() || P->isCaptured() ||
          !P->getType())
        continue;
      if (!AnsiWritten.count(P) && P->getType()->isAnsiString())
        ImmutableAnsiVars.insert(P);
      if (!DynAlias.count(P) && P->getType()->isDynArray())
        TrackableDynVars.insert(P);
    }
  }
}


/// A dynamic array of R (a local, the result, a value or const parameter)
/// that only R's own code changes, in the ways after which refreshDynCopy is
/// called. Not in a routine that catches exceptions: what a register holds is
/// lost there. A const parameter's array keeps its length: a caller whose
/// variable may change during the call holds the array (ownerMayMove), and
/// SetLength of a held array makes another. The same for a value parameter,
/// which has its own reference or is of a routine that changes no array
/// (canBorrowAnsiParams). The parameters' copies are made by the caller of
/// this, once they are stored.
void CodeGenModule::initDynCopies(RoutineDecl *R,
                                  llvm::ArrayRef<VarDecl *> Locals){
  DynCopies.clear();
  if (CGOpts.OptLevel == 0 || PinTemps || R->isAsync() || R->isIterator())
    return;
  for (VarDecl *V : Locals)
    if (V->isOwned())
      return; // (freed in a protected part)
  std::optional<VarSet> Other;
  llvm::SmallVector<VarDecl *, 8> Vars(Locals);
  Vars.append(R->getParams().begin(), R->getParams().end());
  for (VarDecl *V : Vars) {
    if (!V->getType() || !V->getType()->isDynArray() ||
        V->getVarKind() == VarDecl::VarParam ||
        V->isInitializedVar() || V->isInline() || V->hasBlockLifetime() ||
        V->getAbsoluteRoot() || V->isAliased() || V->isCaptured() || isByRef(V))
      continue;
    if (!Other)
      Other = PinAnalysis(R).arrayOtherWrites(R->getBody()->getBody());
    if (Other->count(V))
      continue;
    DynCopy C;
    C.Data = B.CreateAlloca(B.getPtrTy(), nullptr, V->getName().Name + ".data");
    C.Len = B.CreateAlloca(B.getInt64Ty(), nullptr, V->getName().Name + ".len");
    if (!V->isParam()) {
      B.CreateStore(llvm::ConstantPointerNull::get(B.getPtrTy()), C.Data);
      B.CreateStore(B.getInt64(0), C.Len);
    }
    DynCopies[V] = C;
  }
}


const CodeGenModule::DynCopy *CodeGenModule::dynCopyOf(Expr *E) const {
  if (!E || DynCopies.empty())
    return nullptr;
  VarDecl *V = PinAnalysis::plainAssignTarget(skipParens(E));
  auto It = V ? DynCopies.find(V) : DynCopies.end();
  return It == DynCopies.end() ? nullptr : &It->second;
}


void CodeGenModule::refreshDynCopy(VarDecl *V){
  auto It = V ? DynCopies.find(V) : DynCopies.end();
  if (It == DynCopies.end())
    return;
  llvm::Value *Data = B.CreateLoad(B.getPtrTy(), varAddress(V), "data");
  B.CreateStore(Data, It->second.Data);
  B.CreateStore(dynLength(Data), It->second.Len);
}


void CodeGenModule::endRangeLocals(){
  for (VarDecl *V : RangeLocals)
    VarRanges.erase(V);
  RangeLocals.clear();
  LoopRanges.clear();
  ImmutableAnsiVars.clear();
  RealRangeLocals.clear();
  VarFloatBounds.clear();
  FloatBounds.clear();
  TrackableDynVars.clear();
  DynConstLen.clear();
  ActiveDynGrows.clear();
  VarLengthOf.clear();
  ActiveLengthBounds.clear();
}


void CodeGenModule::invalidateRangeLocalLength(VarDecl *V){
  if (!V)
    return;
  VarLengthOf.erase(V);
  llvm::erase_if(ActiveLengthBounds, [&](const LengthBound &B) {
    return B.Idx == V || B.BaseIdx == V;
  });
}


void CodeGenModule::invalidateDynBase(VarDecl *Base){
  if (!Base)
    return;
  DynConstLen.erase(Base);
  llvm::erase_if(ActiveLengthBounds, [&](const LengthBound &B) {
    return B.Base == Base || B.BaseIdx == Base;
  });
  llvm::SmallVector<VarDecl *, 4> Drop;
  for (auto &[K, V] : VarLengthOf)
    if (V == Base)
      Drop.push_back(K);
  for (VarDecl *K : Drop)
    VarLengthOf.erase(K);
}


VarDecl *CodeGenModule::plainAnsiVar(Expr *E){
  while (E) {
    E = unwrapConst(E);
    if (auto *P = llvm::dyn_cast<ParenExpr>(E)) {
      E = P->getInner();
      continue;
    }
    break;
  }
  auto *N = llvm::dyn_cast_or_null<NameRefExpr>(E);
  if (!N || N->getWith())
    return nullptr;
  auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
  if (!V || V->getAbsolute() || !V->getType() || !V->getType()->isAnsiString())
    return nullptr;
  return V;
}


bool CodeGenModule::matchDynKey(Expr *E, VarDecl *&Base,
                                VarDecl *&BaseIdx) const {
  while (E) {
    E = unwrapConst(E);
    if (auto *P = llvm::dyn_cast<ParenExpr>(E)) {
      E = P->getInner();
      continue;
    }
    break;
  }
  if (!E)
    return false;
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E); N && !N->getWith()) {
    auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
    if (V && !V->getAbsolute() && !V->getAbsoluteRoot() &&
        (ImmutableAnsiVars.count(V) || TrackableDynVars.count(V))) {
      Base = V;
      BaseIdx = nullptr;
      return true;
    }
    return false;
  }
  if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
    Expr *B = I->getBase(), *X = I->getIndex();
    while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(B))
      B = P->getInner();
    while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(X))
      X = P->getInner();
    auto *NB = llvm::dyn_cast_or_null<NameRefExpr>(B);
    auto *NX = llvm::dyn_cast_or_null<NameRefExpr>(X);
    if (!NB || NB->getWith() || !NX || NX->getWith())
      return false;
    auto *V = llvm::dyn_cast_or_null<VarDecl>(NB->getDecl());
    auto *Idx = llvm::dyn_cast_or_null<VarDecl>(NX->getDecl());
    if (V && Idx && TrackableDynVars.count(V) &&
        (RangeLocals.count(Idx) || VarRanges.count(Idx)) &&
        V->getType() && V->getType()->isDynArray()) {
      Base = V;
      BaseIdx = Idx;
      return true;
    }
  }
  return false;
}


bool CodeGenModule::dynKeyMutatedIn(const Stmt *S, VarDecl *Base,
                                    VarDecl *BaseIdx, const Stmt *Skip) const {
  if (!S || !Base)
    return false;
  if (ImmutableAnsiVars.count(Base) && !BaseIdx)
    return false;
  auto targetMutates = [&](const Expr *T) -> bool {
    while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(T))
      T = P->getInner();
    if (!T)
      return false;
    if (auto *V = PinAnalysis::plainAssignTarget(const_cast<Expr *>(T)))
      return V == Base || (BaseIdx && V == BaseIdx);
    if (BaseIdx) {
      if (auto *I = llvm::dyn_cast<IndexExpr>(T))
        if (PinAnalysis::plainAssignTarget(I->getBase()) == Base)
          return true;
    }
    return llvm::isa<DerefExpr>(T) || llvm::isa<SafeNavExpr>(T);
  };
  std::function<bool(const Expr *)> exprMutates = [&](const Expr *E) -> bool {
    if (!E)
      return false;
    if (auto *P = llvm::dyn_cast<ParenExpr>(E))
      return exprMutates(P->getInner());
    if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
      return U->getOperator() || exprMutates(U->getOperand());
    if (auto *B = llvm::dyn_cast<BinaryExpr>(E))
      return B->getOperator() || exprMutates(B->getLHS()) || exprMutates(B->getRHS());
    if (auto *I = llvm::dyn_cast<IndexExpr>(E))
      return I->getProperty() || exprMutates(I->getBase()) || exprMutates(I->getIndex());
    if (auto *Sl = llvm::dyn_cast<SliceExpr>(E))
      return exprMutates(Sl->getBase()) || exprMutates(Sl->getLo()) ||
             exprMutates(Sl->getHi());
    if (auto *F = llvm::dyn_cast<FieldExpr>(E))
      return exprMutates(F->getBase());
    if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
      for (CaseArm *A : C->getArms())
        if (exprMutates(A->getValue()))
          return true;
      return exprMutates(C->getSelector()) || exprMutates(C->getElseValue());
    }
    if (auto *C = llvm::dyn_cast<CondExpr>(E))
      return exprMutates(C->getCond()) || exprMutates(C->getThen()) || exprMutates(C->getElse());
    if (auto *SC = llvm::dyn_cast<SetCtorExpr>(E)) {
      for (const SetElement &El : SC->getElements())
        if (exprMutates(El.Lo) || exprMutates(El.Hi))
          return true;
      return false;
    }
    if (auto *AO = llvm::dyn_cast<AddrOfExpr>(E))
      return targetMutates(AO->getOperand());
    if (auto *WC = llvm::dyn_cast<WithCopyExpr>(E)) {
      if (exprMutates(WC->getBase()))
        return true;
      for (AggregateElement *El : WC->getElements())
        if (exprMutates(El->Value))
          return true;
      return false;
    }
    if (llvm::isa<IndirectCallExpr>(E) || llvm::isa<InheritedExpr>(E) ||
        llvm::isa<SpawnExpr>(E) || llvm::isa<AwaitExpr>(E) ||
        llvm::isa<MoveExpr>(E) || llvm::isa<SafeNavExpr>(E) ||
        llvm::isa<CoalesceExpr>(E) || llvm::isa<PropagateExpr>(E))
      return true;
    if (auto *Call = llvm::dyn_cast<CallExpr>(E)) {
      if (Call->isMethodCast() || Call->getCalleeValue() || Call->getWith())
        return true;
      for (Expr *A : Call->getArgs())
        if (exprMutates(A))
          return true;
      if (Call->isVarCast())
        return false;
      if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(Call->getDecl())) {
        BuiltinKind BK = BD->getBuiltinKind();
        if ((BK == BuiltinKind::SetLength || BK == BuiltinKind::Inc ||
             BK == BuiltinKind::Dec || BK == BuiltinKind::Delete ||
             BK == BuiltinKind::Insert || BK == BuiltinKind::FillChar ||
             BK == BuiltinKind::New || BK == BuiltinKind::Dispose) &&
            !Call->getArgs().empty() && targetMutates(Call->getArgs()[0]))
          return true;
        if (BK == BuiltinKind::Move && Call->getArgs().size() > 1 &&
            targetMutates(Call->getArgs()[1]))
          return true;
        return aliasWriteUnsafeBuiltin(BK);
      }
      if (auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(Call->getDecl())) {
        auto Params = RD->getParams();
        auto Args = Call->getArgs();
        for (size_t I = 0; I < Args.size() && I < Params.size(); ++I)
          if ((Params[I]->isVarParam() || Params[I]->isOutParam()) &&
              targetMutates(Args[I]))
            return true;
        return !routineWritesOnlyLocals(RD);
      }
      return true;
    }
    return false;
  };
  std::function<bool(const Stmt *)> stmtMutates = [&](const Stmt *St) -> bool {
    if (!St || St == Skip)
      return false;
    if (auto *C = llvm::dyn_cast<CompoundStmt>(St)) {
      for (Stmt *X : C->getBody())
        if (stmtMutates(X))
          return true;
      return false;
    }
    if (auto *A = llvm::dyn_cast<AssignStmt>(St))
      return targetMutates(A->getTarget()) || exprMutates(A->getValue());
    if (auto *I = llvm::dyn_cast<IfStmt>(St))
      return exprMutates(I->getCond()) || stmtMutates(I->getThen()) ||
             stmtMutates(I->getElse());
    if (auto *W = llvm::dyn_cast<WhileStmt>(St))
      return exprMutates(W->getCond()) || stmtMutates(W->getBody());
    if (auto *Rp = llvm::dyn_cast<RepeatStmt>(St)) {
      for (Stmt *X : Rp->getBody())
        if (stmtMutates(X))
          return true;
      return exprMutates(Rp->getCond());
    }
    if (auto *F = llvm::dyn_cast<ForStmt>(St))
      return targetMutates(F->getVar()) || exprMutates(F->getInit()) ||
             exprMutates(F->getFinal()) || stmtMutates(F->getBody());
    if (auto *Cs = llvm::dyn_cast<CaseStmt>(St)) {
      if (Cs->getLowered())
        return stmtMutates(Cs->getLowered());
      if (exprMutates(Cs->getSelector()))
        return true;
      for (CaseArm *A : Cs->getArms())
        if (stmtMutates(A->getBody()))
          return true;
      for (Stmt *X : Cs->getElseBody())
        if (stmtMutates(X))
          return true;
      return false;
    }
    if (auto *PC = llvm::dyn_cast<ProcCallStmt>(St)) {
      if (PC->getCalleeValue() || PC->getWith())
        return true;
      for (Expr *A : PC->getArgs())
        if (exprMutates(A))
          return true;
      if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(PC->getDecl())) {
        BuiltinKind BK = BD->getBuiltinKind();
        if ((BK == BuiltinKind::SetLength || BK == BuiltinKind::Inc ||
             BK == BuiltinKind::Dec || BK == BuiltinKind::Delete ||
             BK == BuiltinKind::Insert || BK == BuiltinKind::FillChar ||
             BK == BuiltinKind::New || BK == BuiltinKind::Dispose) &&
            !PC->getArgs().empty() && targetMutates(PC->getArgs()[0]))
          return true;
        if (BK == BuiltinKind::Move && PC->getArgs().size() > 1 &&
            targetMutates(PC->getArgs()[1]))
          return true;
        return aliasWriteUnsafeBuiltin(BK);
      }
      if (auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(PC->getDecl())) {
        auto Params = RD->getParams();
        auto Args = PC->getArgs();
        for (size_t I = 0; I < Args.size() && I < Params.size(); ++I)
          if ((Params[I]->isVarParam() || Params[I]->isOutParam()) &&
              targetMutates(Args[I]))
            return true;
        return !routineWritesOnlyLocals(RD);
      }
      return true;
    }
    if (auto *VD = llvm::dyn_cast<VarDeclStmt>(St))
      return stmtMutates(VD->getInitAssign()) || exprMutates(VD->getInit());
    if (auto *ES = llvm::dyn_cast<ExprStmt>(St))
      return exprMutates(ES->getExpr());
    if (llvm::isa<EmptyStmt>(St) || llvm::isa<GotoStmt>(St))
      return false;
    return true;
  };
  return stmtMutates(S);
}


bool CodeGenModule::matchHighOrLenExpr(Expr *E, VarDecl *&Base,
                                       VarDecl *&BaseIdx,
                                       int64_t &ExtraSlack) const {
  while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(E))
    E = P->getInner();
  if (!E)
    return false;
  if (VarDecl *V = PinAnalysis::plainAssignTarget(E)) {
    auto It = VarLengthOf.find(V);
    if (It != VarLengthOf.end() &&
        (ImmutableAnsiVars.count(It->second) || TrackableDynVars.count(It->second))) {
      Base = It->second;
      BaseIdx = nullptr;
      ExtraSlack = 0;
      return true;
    }
    return false;
  }
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E);
      B && B->getOp() == BinaryOp::Sub && !B->getOperator()) {
    int64_t C = 0;
    int64_t SubSlack = 0;
    if (constInt(B->getRHS(), C) && C >= 0 &&
        matchHighOrLenExpr(B->getLHS(), Base, BaseIdx, SubSlack) &&
        !__builtin_add_overflow(SubSlack, C, &ExtraSlack))
      return true;
    return false;
  }
  auto *C = llvm::dyn_cast<CallExpr>(E);
  if (!C || C->isMethodCast() || C->isVarCast() || C->getCalleeValue() ||
      C->getWith() || C->getArgs().size() != 1)
    return false;
  auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl());
  if (!BD)
    return false;
  if (BD->getBuiltinKind() == BuiltinKind::Length) {
    if (matchDynKey(C->getArgs()[0], Base, BaseIdx)) {
      ExtraSlack = 0;
      return true;
    }
    return false;
  }
  if (BD->getBuiltinKind() == BuiltinKind::High) {
    Type *AT = C->getArgs()[0]->getType();
    if (AT && (AT->isDynArray() || AT->isAnsiString()) &&
        matchDynKey(C->getArgs()[0], Base, BaseIdx)) {
      ExtraSlack = 1;
      return true;
    }
  }
  return false;
}


VarDecl *CodeGenModule::matchLengthExpr(Expr *E) const {
  VarDecl *Base = nullptr, *BaseIdx = nullptr;
  int64_t Extra = 0;
  if (matchHighOrLenExpr(E, Base, BaseIdx, Extra) && !BaseIdx && Extra == 0 &&
      ImmutableAnsiVars.count(Base))
    return Base;
  return nullptr;
}


bool CodeGenModule::matchVarPlusConst(Expr *E, VarDecl *&V, int64_t &Off) const {
  while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(E))
    E = P->getInner();
  if (!E)
    return false;
  if (VarDecl *PV = PinAnalysis::plainAssignTarget(E)) {
    if (!RangeLocals.count(PV) && !VarRanges.count(PV))
      return false;
    V = PV;
    Off = 0;
    return true;
  }
  auto *B = llvm::dyn_cast<BinaryExpr>(E);
  if (!B || B->getOperator() || !B->getType() ||
      !B->getType()->isIntegerLike() || !isSignedOrdinal(B->getType()) ||
      !B->getOperandType() || !isSignedOrdinal(B->getOperandType()))
    return false;
  int64_t C = 0;
  if (B->getOp() == BinaryOp::Add) {
    if (VarDecl *LV = PinAnalysis::plainAssignTarget(B->getLHS());
        LV && (RangeLocals.count(LV) || VarRanges.count(LV)) &&
        constInt(B->getRHS(), C)) {
      V = LV;
      Off = C;
      return true;
    }
    if (VarDecl *RV = PinAnalysis::plainAssignTarget(B->getRHS());
        RV && (RangeLocals.count(RV) || VarRanges.count(RV)) &&
        constInt(B->getLHS(), C)) {
      V = RV;
      Off = C;
      return true;
    }
  } else if (B->getOp() == BinaryOp::Sub) {
    if (VarDecl *LV = PinAnalysis::plainAssignTarget(B->getLHS());
        LV && (RangeLocals.count(LV) || VarRanges.count(LV)) &&
        constInt(B->getRHS(), C) && C != INT64_MIN) {
      V = LV;
      Off = -C;
      return true;
    }
  }
  return false;
}


void CodeGenModule::collectLengthBounds(
    Expr *E, llvm::SmallVectorImpl<LengthBound> &Out) const {
  while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(E))
    E = P->getInner();
  auto *B = llvm::dyn_cast_or_null<BinaryExpr>(E);
  if (!B)
    return;
  if (B->getOp() == BinaryOp::And && !B->getOperator()) {
    collectLengthBounds(B->getLHS(), Out);
    collectLengthBounds(B->getRHS(), Out);
    return;
  }
  if (B->getOperator() || !B->getOperandType() ||
      !isSignedOrdinal(B->getOperandType()))
    return;
  Expr *X = nullptr, *Len = nullptr;
  bool Strict = false;
  switch (B->getOp()) {
  case BinaryOp::Le: X = B->getLHS(); Len = B->getRHS(); Strict = false; break;
  case BinaryOp::Lt: X = B->getLHS(); Len = B->getRHS(); Strict = true;  break;
  case BinaryOp::Ge: X = B->getRHS(); Len = B->getLHS(); Strict = false; break;
  case BinaryOp::Gt: X = B->getRHS(); Len = B->getLHS(); Strict = true;  break;
  default: return;
  }
  while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(X))
    X = P->getInner();
  VarDecl *Idx = PinAnalysis::plainAssignTarget(X);
  VarDecl *Base = nullptr, *BaseIdx = nullptr;
  int64_t ExtraSlack = 0;
  if (!Idx || (!RangeLocals.count(Idx) && !VarRanges.count(Idx)) ||
      !matchHighOrLenExpr(Len, Base, BaseIdx, ExtraSlack))
    return;
  int64_t Slack = 0;
  if (__builtin_add_overflow(ExtraSlack, int64_t(Strict ? 1 : 0), &Slack))
    return;
  for (LengthBound &Existing : Out) {
    if (Existing.Idx == Idx && Existing.Base == Base &&
        Existing.BaseIdx == BaseIdx) {
      if (Slack > Existing.Slack)
        Existing.Slack = Slack;
      return;
    }
  }
  Out.push_back({Idx, Base, BaseIdx, Slack});
}


void CodeGenModule::applyLengthBounds(llvm::ArrayRef<LengthBound> Bounds) {
  for (const LengthBound &B : Bounds) {
    bool Merged = false;
    for (LengthBound &Act : ActiveLengthBounds) {
      if (Act.Idx == B.Idx && Act.Base == B.Base && Act.BaseIdx == B.BaseIdx) {
        if (B.Slack > Act.Slack)
          Act.Slack = B.Slack;
        Merged = true;
        break;
      }
    }
    if (!Merged)
      ActiveLengthBounds.push_back(B);
    if (!B.BaseIdx) {
      auto It = VarRanges.find(B.Idx);
      if (It != VarRanges.end()) {
        int64_t Adj = (B.Base && B.Base->getType() &&
                       B.Base->getType()->isDynArray())
                          ? (B.Slack - 1)
                          : B.Slack;
        if (Adj >= 0) {
          int64_t MaxV = int64_t(INT32_MAX) - Adj;
          if (It->second.Lo <= MaxV && MaxV < It->second.Hi)
            It->second.Hi = MaxV;
        }
      }
    }
  }
}


void CodeGenModule::collectConstBounds(
    Expr *E, llvm::SmallVectorImpl<ConstBound> &Out) const {
  while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(E))
    E = P->getInner();
  auto *B = llvm::dyn_cast_or_null<BinaryExpr>(E);
  if (!B)
    return;
  if (B->getOp() == BinaryOp::And && !B->getOperator()) {
    collectConstBounds(B->getLHS(), Out);
    collectConstBounds(B->getRHS(), Out);
    return;
  }
  if (B->getOperator() || !B->getOperandType() ||
      !isSignedOrdinal(B->getOperandType()))
    return;
  auto Extract = [&](Expr *VE, Expr *CE, bool IsLo, bool Strict) {
    while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(VE))
      VE = P->getInner();
    VarDecl *V = PinAnalysis::plainAssignTarget(VE);
    int64_t C = 0;
    if (!V || !RangeLocals.count(V) || !constInt(CE, C))
      return false;
    ConstBound CB;
    CB.V = V;
    if (IsLo) {
      if (Strict) {
        if (C == INT64_MAX)
          return true;
        C += 1;
      }
      CB.HasLo = true;
      CB.Lo = C;
    } else {
      if (Strict) {
        if (C == INT64_MIN)
          return true;
        C -= 1;
      }
      CB.HasHi = true;
      CB.Hi = C;
    }
    Out.push_back(CB);
    return true;
  };
  switch (B->getOp()) {
  case BinaryOp::Ge:
    if (!Extract(B->getLHS(), B->getRHS(), true, false))
      Extract(B->getRHS(), B->getLHS(), false, false);
    break;
  case BinaryOp::Gt:
    if (!Extract(B->getLHS(), B->getRHS(), true, true))
      Extract(B->getRHS(), B->getLHS(), false, true);
    break;
  case BinaryOp::Le:
    if (!Extract(B->getLHS(), B->getRHS(), false, false))
      Extract(B->getRHS(), B->getLHS(), true, false);
    break;
  case BinaryOp::Lt:
    if (!Extract(B->getLHS(), B->getRHS(), false, true))
      Extract(B->getRHS(), B->getLHS(), true, true);
    break;
  default:
    break;
  }
}


void CodeGenModule::applyConstBounds(llvm::ArrayRef<ConstBound> Bounds) {
  for (const ConstBound &B : Bounds) {
    if (!B.HasLo && !B.HasHi)
      continue;
    ValueRange R;
    auto It = VarRanges.find(B.V);
    if (It != VarRanges.end() && It->second.Known) {
      R = It->second;
    } else {
      if (!B.V->getType() || !signedRange(intBits(B.V->getType()), R))
        continue;
    }
    if (B.HasLo && B.Lo > R.Lo)
      R.Lo = B.Lo;
    if (B.HasHi && B.Hi < R.Hi)
      R.Hi = B.Hi;
    if (R.Lo <= R.Hi)
      VarRanges[B.V] = R;
  }
}


CodeGenModule::RangeState CodeGenModule::saveRangeState() const {
  return {VarRanges, VarFloatBounds, VarLengthOf, DynConstLen,
          ActiveLengthBounds};
}


void CodeGenModule::restoreRangeState(const RangeState &S) {
  VarRanges = S.VarRanges;
  VarFloatBounds = S.VarFloatBounds;
  VarLengthOf = S.VarLengthOf;
  DynConstLen = S.DynConstLen;
  ActiveLengthBounds = S.ActiveLengthBounds;
}


bool CodeGenModule::canElideAnsiBoundsCheck(Expr *Base, Expr *Idx) const {
  if (CGOpts.NoCheckElision || RangeLocals.empty())
    return false;
  VarDecl *BaseVar = plainAnsiVar(Base);
  if (!BaseVar || !ImmutableAnsiVars.count(BaseVar))
    return false;
  VarDecl *V = nullptr;
  int64_t Off = 0;
  if (!matchVarPlusConst(Idx, V, Off))
    return false;
  auto It = VarRanges.find(V);
  if (It == VarRanges.end() || !It->second.Known)
    return false;
  int64_t LoVal = 0, HiVal = 0;
  if (__builtin_add_overflow(It->second.Lo, Off, &LoVal) || LoVal < 1)
    return false;
  ValueRange ExprTyRange;
  if (!Idx->getType() || !Idx->getType()->isIntegerLike() ||
      !isSignedOrdinal(Idx->getType()) ||
      !signedRange(intBits(Idx->getType()), ExprTyRange))
    return false;
  if (__builtin_add_overflow(It->second.Hi, Off, &HiVal) ||
      HiVal > ExprTyRange.Hi || LoVal < ExprTyRange.Lo)
    return false;
  for (const LengthBound &B : ActiveLengthBounds)
    if (B.Idx == V && B.Base == BaseVar && !B.BaseIdx && B.Slack >= Off)
      return true;
  return false;
}


bool CodeGenModule::canElideDynBoundsCheck(Expr *Base, Expr *Idx) const {
  if (CGOpts.NoCheckElision)
    return false;
  if (!Base || !Base->getType() || !Base->getType()->isDynArray())
    return false;
  VarDecl *BaseVar = nullptr, *BaseIdx = nullptr;
  if (!matchDynKey(Base, BaseVar, BaseIdx))
    return false;
  int64_t C = 0;
  if (!BaseIdx && constInt(Idx, C) && C >= 0) {
    auto DIt = DynConstLen.find(BaseVar);
    if (DIt != DynConstLen.end() && C < DIt->second)
      return true;
  }
  VarDecl *V = nullptr;
  int64_t Off = 0;
  if (!matchVarPlusConst(Idx, V, Off))
    return false;
  auto It = VarRanges.find(V);
  if (It == VarRanges.end() || !It->second.Known)
    return false;
  int64_t LoVal = 0, HiVal = 0;
  if (__builtin_add_overflow(It->second.Lo, Off, &LoVal) || LoVal < 0)
    return false;
  ValueRange ExprTyRange;
  if (!Idx->getType() || !Idx->getType()->isIntegerLike() ||
      !isSignedOrdinal(Idx->getType()) ||
      !signedRange(intBits(Idx->getType()), ExprTyRange))
    return false;
  if (__builtin_add_overflow(It->second.Hi, Off, &HiVal) ||
      HiVal > ExprTyRange.Hi || LoVal < ExprTyRange.Lo)
    return false;
  if (!BaseIdx) {
    auto DIt = DynConstLen.find(BaseVar);
    if (DIt != DynConstLen.end() && HiVal < DIt->second)
      return true;
  }
  int64_t NeedSlack = 0;
  if (__builtin_add_overflow(Off, int64_t(1), &NeedSlack))
    return false;
  for (const LengthBound &B : ActiveLengthBounds)
    if (B.Idx == V && B.Base == BaseVar && B.BaseIdx == BaseIdx &&
        B.Slack >= NeedSlack)
      return true;
  return false;
}


bool CodeGenModule::exprWritesVar(Expr *E, VarDecl *V) {
  if (!E || !V)
    return false;
  // RangeLocals exclude variables written via calls or address-taking.
  (void)E;
  return false;
}


bool CodeGenModule::monotonicNonNegSteps(Stmt *S, VarDecl *V) const {
  if (!S)
    return true;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *X : C->getBody())
      if (!monotonicNonNegSteps(X, V))
        return false;
    return true;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (PinAnalysis::plainAssignTarget(A->getTarget()) != V)
      return true;
    int64_t Step = 0;
    if (!accumulatorStep(A, V, Step) || Step < 0)
      return false;
    if (Step > 0) {
      auto *BE = llvm::dyn_cast_or_null<BinaryExpr>(A->getValue());
      if (!BE || !overflowChecks(BE->getOpLoc()))
        return false;
    }
    return true;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S))
    return monotonicNonNegSteps(I->getThen(), V) &&
           monotonicNonNegSteps(I->getElse(), V);
  if (auto *W = llvm::dyn_cast<WhileStmt>(S))
    return !exprWritesVar(W->getCond(), V) &&
           monotonicNonNegSteps(W->getBody(), V);
  if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
    for (Stmt *X : Rp->getBody())
      if (!monotonicNonNegSteps(X, V))
        return false;
    return !exprWritesVar(Rp->getCond(), V);
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S))
    return PinAnalysis::plainAssignTarget(F->getVar()) != V &&
           monotonicNonNegSteps(F->getBody(), V);
  if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
    for (CaseArm *A : C->getArms())
      if (!monotonicNonNegSteps(A->getBody(), V))
        return false;
    for (Stmt *X : C->getElseBody())
      if (!monotonicNonNegSteps(X, V))
        return false;
    return true;
  }
  VarSet W;
  PinAnalysis(CurRoutine).writtenBy(S, W);
  return !W.count(V);
}


bool CodeGenModule::monotonicNonPosSteps(Stmt *S, VarDecl *V) const {
  if (!S)
    return true;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *X : C->getBody())
      if (!monotonicNonPosSteps(X, V))
        return false;
    return true;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (PinAnalysis::plainAssignTarget(A->getTarget()) != V)
      return true;
    int64_t Step = 0;
    if (!accumulatorStep(A, V, Step) || Step > 0)
      return false;
    if (Step < 0) {
      auto *BE = llvm::dyn_cast_or_null<BinaryExpr>(A->getValue());
      if (!BE || !overflowChecks(BE->getOpLoc()))
        return false;
    }
    return true;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S))
    return monotonicNonPosSteps(I->getThen(), V) &&
           monotonicNonPosSteps(I->getElse(), V);
  if (auto *W = llvm::dyn_cast<WhileStmt>(S))
    return !exprWritesVar(W->getCond(), V) &&
           monotonicNonPosSteps(W->getBody(), V);
  if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
    for (Stmt *X : Rp->getBody())
      if (!monotonicNonPosSteps(X, V))
        return false;
    return !exprWritesVar(Rp->getCond(), V);
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S))
    return PinAnalysis::plainAssignTarget(F->getVar()) != V &&
           monotonicNonPosSteps(F->getBody(), V);
  if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
    for (CaseArm *A : C->getArms())
      if (!monotonicNonPosSteps(A->getBody(), V))
        return false;
    for (Stmt *X : C->getElseBody())
      if (!monotonicNonPosSteps(X, V))
        return false;
    return true;
  }
  VarSet W;
  PinAnalysis(CurRoutine).writtenBy(S, W);
  return !W.count(V);
}


bool CodeGenModule::maxVarDrop(Stmt *S, VarDecl *V, int64_t &Drop) const {
  if (!S)
    return true;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *X : C->getBody())
      if (!maxVarDrop(X, V, Drop))
        return false;
    return true;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (PinAnalysis::plainAssignTarget(A->getTarget()) != V)
      return true;
    int64_t Step = 0;
    if (!accumulatorStep(A, V, Step) || Step > 0 || Step == INT64_MIN)
      return false;
    return !__builtin_add_overflow(Drop, -Step, &Drop);
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S)) {
    int64_t TD = 0, ED = 0;
    if (!maxVarDrop(I->getThen(), V, TD) || !maxVarDrop(I->getElse(), V, ED))
      return false;
    return !__builtin_add_overflow(Drop, std::max(TD, ED), &Drop);
  }
  if (auto *Cs = llvm::dyn_cast<CaseStmt>(S)) {
    int64_t MaxD = 0;
    for (CaseArm *A : Cs->getArms()) {
      int64_t D = 0;
      if (!maxVarDrop(A->getBody(), V, D))
        return false;
      MaxD = std::max(MaxD, D);
    }
    int64_t ED = 0;
    for (Stmt *X : Cs->getElseBody())
      if (!maxVarDrop(X, V, ED))
        return false;
    MaxD = std::max(MaxD, ED);
    return !__builtin_add_overflow(Drop, MaxD, &Drop);
  }
  VarSet W;
  PinAnalysis(CurRoutine).writtenBy(S, W);
  return !W.count(V);
}


bool CodeGenModule::findLoopAppendSetLength(Stmt *Body, VarDecl *&OutArr,
                                            const Stmt *&ResizeStmt) const {
  llvm::SmallVector<Stmt *, 4> Stmts;
  if (auto *C = llvm::dyn_cast_or_null<CompoundStmt>(Body))
    Stmts.assign(C->getBody().begin(), C->getBody().end());
  else if (Body)
    Stmts.push_back(Body);
  for (Stmt *S : Stmts) {
    if (llvm::isa<IfStmt>(S) || llvm::isa<WhileStmt>(S) ||
        llvm::isa<ForStmt>(S) || llvm::isa<RepeatStmt>(S) ||
        llvm::isa<CaseStmt>(S))
      return false;
    auto *PC = llvm::dyn_cast<ProcCallStmt>(S);
    if (!PC || PC->getCalleeValue() || PC->getWith())
      continue;
    auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(PC->getDecl());
    if (!BD || BD->getBuiltinKind() != BuiltinKind::SetLength ||
        PC->getArgs().size() != 2)
      continue;
    VarDecl *Arr = PinAnalysis::plainAssignTarget(PC->getArgs()[0]);
    if (!Arr || !TrackableDynVars.count(Arr))
      continue;
    auto *Add = llvm::dyn_cast<BinaryExpr>(skipParens(PC->getArgs()[1]));
    int64_t Step = 0;
    if (!Add || Add->getOp() != BinaryOp::Add || Add->getOperator() ||
        !constInt(Add->getRHS(), Step) || Step != 1)
      continue;
    auto *LenC = llvm::dyn_cast<CallExpr>(skipParens(Add->getLHS()));
    if (!LenC || LenC->isMethodCast() || LenC->isVarCast() ||
        LenC->getCalleeValue() || LenC->getWith() ||
        LenC->getArgs().size() != 1)
      continue;
    auto *LenBD = llvm::dyn_cast_or_null<BuiltinDecl>(LenC->getDecl());
    if (!LenBD || LenBD->getBuiltinKind() != BuiltinKind::Length ||
        PinAnalysis::plainAssignTarget(LenC->getArgs()[0]) != Arr)
      continue;
    if (!dynKeyMutatedIn(Body, Arr, nullptr, S)) {
      OutArr = Arr;
      ResizeStmt = S;
      return true;
    }
  }
  return false;
}


bool CodeGenModule::evalExprRange(Expr *E, VarDecl *V, ValueRange VR,
                                  const VarSet *Written,
                                  ValueRange &Out) const {
  if (!E)
    return false;
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  int64_t C = 0;
  if (constInt(E, C)) {
    Out = {true, C, C};
    return true;
  }
  if (VarDecl *PV = PinAnalysis::plainAssignTarget(E)) {
    if (PV == V) {
      Out = VR;
      return true;
    }
    if (!Written || !Written->count(PV)) {
      auto It = VarRanges.find(PV);
      if (It != VarRanges.end() && It->second.Known) {
        Out = It->second;
        return true;
      }
      if (PV->getType() && PV->getType()->isOrdinal() &&
          !isQWord(PV->getType()->getBase())) {
        OrdinalBounds FB = storageBounds(PV->getType());
        if (FB.Lo <= FB.Hi) {
          Out = {true, FB.Lo, FB.Hi};
          return true;
        }
      }
    }
    return false;
  }
  if (auto *Call = llvm::dyn_cast<CallExpr>(E)) {
    if (Call->isMethodCast() || Call->isVarCast() || Call->getCalleeValue() ||
        Call->getWith() || Call->getArgs().size() != 1)
      return false;
    auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(Call->getDecl());
    if (!BD)
      return false;
    Expr *Arg0 = Call->getArgs()[0];
    if (BD->getBuiltinKind() == BuiltinKind::Ord) {
      Type *AT = Arg0->getType();
      if (AT && AT->isOrdinal() && !isQWord(AT->getBase())) {
        OrdinalBounds FB = storageBounds(AT);
        if (FB.Lo <= FB.Hi) {
          Out = {true, FB.Lo, FB.Hi};
          return true;
        }
      }
      return false;
    }
    if (BD->getBuiltinKind() == BuiltinKind::Length && Arg0->getType() &&
        Arg0->getType()->isAnsiString()) {
      Out = {true, 0, INT32_MAX};
      return true;
    }
    return false;
  }
  auto *B = llvm::dyn_cast<BinaryExpr>(E);
  if (!B || B->getOperator() || !B->getType() || !B->getType()->isIntegerLike() ||
      !isSignedOrdinal(B->getType()) || !B->getOperandType() ||
      !isSignedOrdinal(B->getOperandType()))
    return false;
  ValueRange LR, RR, OpTR, TyR;
  if (!signedRange(intBits(B->getOperandType()), OpTR) ||
      !signedRange(intBits(B->getType()), TyR))
    return false;
  if (!evalExprRange(B->getLHS(), V, VR, Written, LR) ||
      !evalExprRange(B->getRHS(), V, VR, Written, RR))
    return false;
  switch (B->getOp()) {
  case BinaryOp::Add:
  case BinaryOp::Sub:
  case BinaryOp::Mul:
    if (!combineRange(B->getOp(), LR, RR, Out))
      return false;
    return Out.Lo >= OpTR.Lo && Out.Hi <= OpTR.Hi &&
           Out.Lo >= TyR.Lo && Out.Hi <= TyR.Hi;
  case BinaryOp::Mod:
    if (constInt(B->getRHS(), C) && C > 0) {
      if (LangOpts.Mode == LangMode::ISO) {
        Out = {true, 0, C - 1};
        return true;
      }
      if (LR.Known && LR.Lo >= 0) {
        Out = {true, 0, std::min(C - 1, LR.Hi)};
        return true;
      }
    }
    return false;
  case BinaryOp::And:
    Out = andRange(LR, RR);
    return Out.Known;
  default:
    return false;
  }
}


bool CodeGenModule::collectModUpperBound(Stmt *S, VarDecl *V, int64_t &OutM,
                                         bool &HasWrite) const {
  if (!S)
    return true;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *X : C->getBody())
      if (!collectModUpperBound(X, V, OutM, HasWrite))
        return false;
    return true;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (PinAnalysis::plainAssignTarget(A->getTarget()) != V)
      return true;
    Expr *Val = A->getValue();
    while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(Val))
      Val = P->getInner();
    auto *B = llvm::dyn_cast_or_null<BinaryExpr>(Val);
    int64_t C = 0;
    if (!B || B->getOp() != BinaryOp::Mod || B->getOperator() ||
        !B->getOperandType() || !isSignedOrdinal(B->getOperandType()) ||
        !constInt(B->getRHS(), C) || C <= 0)
      return false;
    if (C - 1 > OutM)
      OutM = C - 1;
    HasWrite = true;
    return true;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S))
    return collectModUpperBound(I->getThen(), V, OutM, HasWrite) &&
           collectModUpperBound(I->getElse(), V, OutM, HasWrite);
  if (auto *W = llvm::dyn_cast<WhileStmt>(S))
    return !exprWritesVar(W->getCond(), V) &&
           collectModUpperBound(W->getBody(), V, OutM, HasWrite);
  if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
    for (Stmt *X : Rp->getBody())
      if (!collectModUpperBound(X, V, OutM, HasWrite))
        return false;
    return !exprWritesVar(Rp->getCond(), V);
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S))
    return PinAnalysis::plainAssignTarget(F->getVar()) != V &&
           collectModUpperBound(F->getBody(), V, OutM, HasWrite);
  if (auto *Cs = llvm::dyn_cast<CaseStmt>(S)) {
    for (CaseArm *A : Cs->getArms())
      if (!collectModUpperBound(A->getBody(), V, OutM, HasWrite))
        return false;
    for (Stmt *X : Cs->getElseBody())
      if (!collectModUpperBound(X, V, OutM, HasWrite))
        return false;
    return true;
  }
  VarSet W;
  PinAnalysis(CurRoutine).writtenBy(S, W);
  return !W.count(V);
}


bool CodeGenModule::nonNegModStep(Stmt *S, VarDecl *V, int64_t M,
                                  const VarSet *Written,
                                  bool &HasWrite) const {
  if (!S)
    return true;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *X : C->getBody())
      if (!nonNegModStep(X, V, M, Written, HasWrite))
        return false;
    return true;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (PinAnalysis::plainAssignTarget(A->getTarget()) != V)
      return true;
    Expr *Val = A->getValue();
    while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(Val))
      Val = P->getInner();
    auto *B = llvm::dyn_cast_or_null<BinaryExpr>(Val);
    if (!B || B->getOp() != BinaryOp::Mod)
      return false;
    ValueRange LHS;
    if (!evalExprRange(B->getLHS(), V, {true, 0, M}, Written, LHS) ||
        !LHS.Known || LHS.Lo < 0)
      return false;
    HasWrite = true;
    return true;
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S))
    return nonNegModStep(I->getThen(), V, M, Written, HasWrite) &&
           nonNegModStep(I->getElse(), V, M, Written, HasWrite);
  if (auto *W = llvm::dyn_cast<WhileStmt>(S))
    return nonNegModStep(W->getBody(), V, M, Written, HasWrite);
  if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
    for (Stmt *X : Rp->getBody())
      if (!nonNegModStep(X, V, M, Written, HasWrite))
        return false;
    return true;
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S))
    return nonNegModStep(F->getBody(), V, M, Written, HasWrite);
  if (auto *Cs = llvm::dyn_cast<CaseStmt>(S)) {
    for (CaseArm *A : Cs->getArms())
      if (!nonNegModStep(A->getBody(), V, M, Written, HasWrite))
        return false;
    for (Stmt *X : Cs->getElseBody())
      if (!nonNegModStep(X, V, M, Written, HasWrite))
        return false;
    return true;
  }
  return true;
}


bool CodeGenModule::nonNegModLoop(Stmt *S, VarDecl *V, int64_t InitHi,
                                  const VarSet *Written,
                                  int64_t &OutM) const {
  ValueRange TR;
  if (!V || !V->getType() || !signedRange(intBits(V->getType()), TR))
    return false;
  int64_t M = InitHi;
  bool HasWrite = false;
  if (!collectModUpperBound(S, V, M, HasWrite) || !HasWrite ||
      M < 0 || M > TR.Hi)
    return false;
  bool Verified = false;
  if (!nonNegModStep(S, V, M, Written, Verified) || !Verified)
    return false;
  OutM = M;
  return true;
}


/// An integer constant written as a literal, a named constant or one of
/// those negated: its value.
bool CodeGenModule::constInt(Expr *E, int64_t &Out){
  if (auto *P = llvm::dyn_cast<ParenExpr>(E))
    return constInt(P->getInner(), Out);
  if (auto *L = llvm::dyn_cast<IntegerLiteralExpr>(E)) {
    if (L->getValue() > uint64_t(INT64_MAX))
      return false;
    Out = int64_t(L->getValue());
    return true;
  }
  if (auto *U = llvm::dyn_cast<UnaryExpr>(E)) {
    int64_t X;
    if (U->getOp() == UnaryOp::Not || !constInt(U->getOperand(), X) ||
        X == INT64_MIN)
      return false;
    Out = U->getOp() == UnaryOp::Minus ? -X : X;
    return true;
  }
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    if (auto *C = llvm::dyn_cast_or_null<ConstDecl>(N->getDecl()))
      if (C->getValue().K == ConstValue::Ordinal && C->getType() &&
          C->getType()->isIntegerLike()) {
        Out = C->getValue().Int;
        return true;
      }
  return false;
}


/// V := V + c, V := c + V or V := V - c, for a constant c: its step.
bool CodeGenModule::accumulatorStep(AssignStmt *A, VarDecl *V, int64_t &Step){
  auto *E = llvm::dyn_cast<BinaryExpr>(A->getValue());
  if (!E)
    return false;
  auto IsV = [&](Expr *X) { return PinAnalysis::plainAssignTarget(X) == V; };
  if (E->getOp() == BinaryOp::Add) {
    if (IsV(E->getLHS()) && constInt(E->getRHS(), Step))
      return true;
    return IsV(E->getRHS()) && constInt(E->getLHS(), Step);
  }
  if (E->getOp() == BinaryOp::Sub && IsV(E->getLHS()) &&
      constInt(E->getRHS(), Step) && Step != INT64_MIN) {
    Step = -Step;
    return true;
  }
  return false;
}


bool CodeGenModule::stepRange(Expr *E, const VarSet &Written,
                              ValueRange &Out) const {
  if (evalExprRange(E, nullptr, {}, &Written, Out))
    return true;
  Type *T = E->getType();
  if (!T || !T->isOrdinal() || isQWord(T->getBase()))
    return false;
  OrdinalBounds SB = storageBounds(T);
  if (SB.Lo > SB.Hi)
    return false;
  Out = {true, SB.Lo, SB.Hi};
  return true;
}


bool CodeGenModule::accumulatorChange(Expr *E, VarDecl *V,
                                      const VarSet &Written,
                                      ValueRange &Out) const {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  if (PinAnalysis::plainAssignTarget(E) == V) {
    Out = {true, 0, 0};
    return true;
  }
  auto *B = llvm::dyn_cast<BinaryExpr>(E);
  if (!B || B->getOperator() || !B->getType() ||
      !B->getType()->isIntegerLike() || !isSignedOrdinal(B->getType()) ||
      !B->getOperandType() || !isSignedOrdinal(B->getOperandType()) ||
      (B->getOp() != BinaryOp::Add && B->getOp() != BinaryOp::Sub))
    return false;
  ValueRange Rest, Step;
  if (accumulatorChange(B->getLHS(), V, Written, Rest))
    return stepRange(B->getRHS(), Written, Step) &&
           combineRange(B->getOp(), Rest, Step, Out);
  return B->getOp() == BinaryOp::Add &&
         accumulatorChange(B->getRHS(), V, Written, Rest) &&
         stepRange(B->getLHS(), Written, Step) &&
         combineRange(BinaryOp::Add, Rest, Step, Out);
}


/// Does every write of V in S (a for loop's body) add something of known
/// range to it, each at most once per iteration (not inside an inner loop)?
/// Adds the possible change per iteration to [DLo, DHi]; false if that
/// overflows int64 (as everywhere in this rule: the self-hosted compiler
/// has no wider integers, and must come to the same answer).
bool CodeGenModule::accumulatorSteps(Stmt *S, VarDecl *V, const VarSet &Written,
                                     int64_t &DLo, int64_t &DHi){
  if (!S)
    return true;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *X : C->getBody())
      if (!accumulatorSteps(X, V, Written, DLo, DHi))
        return false;
    return true;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (PinAnalysis::plainAssignTarget(A->getTarget()) != V)
      return true; // (V is only written by assignments to it)
    // Steps that may go either way count for both ends.
    ValueRange Change;
    return accumulatorChange(A->getValue(), V, Written, Change) &&
           !__builtin_add_overflow(DLo, std::min<int64_t>(Change.Lo, 0), &DLo) &&
           !__builtin_add_overflow(DHi, std::max<int64_t>(Change.Hi, 0), &DHi);
  }
  if (auto *I = llvm::dyn_cast<IfStmt>(S))
    return accumulatorSteps(I->getThen(), V, Written, DLo, DHi) &&
           accumulatorSteps(I->getElse(), V, Written, DLo, DHi);
  if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
    for (CaseArm *A : C->getArms())
      if (!accumulatorSteps(A->getBody(), V, Written, DLo, DHi))
        return false;
    for (Stmt *X : C->getElseBody())
      if (!accumulatorSteps(X, V, Written, DLo, DHi))
        return false;
    return true;
  }
  // Anything else (an inner loop, a try statement...): V not written.
  VarSet W;
  PinAnalysis(CurRoutine).writtenBy(S, W);
  return !W.count(V);
}


CodeGenModule::ValueRange
CodeGenModule::forBoundRange(llvm::Value *V, Expr *E, Type *VarTy) const {
  ValueRange R = rangeOfValue(V), TR;
  if (R.Known || CGOpts.NoCheckElision || !signedRange(intBits(VarTy), TR))
    return R; // (with -fno-check-elision, unknown)
  bool QWord = isQWord(E->getType()->getBase());
  OrdinalBounds SB = storageBounds(E->getType());
  // (checked: the bound was in the variable's type before the conversion)
  if (!rangeChecks(E->getBeginLoc()) &&
      (QWord || SB.Lo < TR.Lo || SB.Hi > TR.Hi))
    return {};
  if (!QWord) {
    TR.Lo = std::max(TR.Lo, SB.Lo);
    TR.Hi = std::min(TR.Hi, SB.Hi);
  }
  return TR;
}


/// The bounds of a signed integer type of Bits bits.
bool CodeGenModule::signedRange(unsigned Bits, ValueRange &R){
  if (Bits == 0 || Bits > 64)
    return false;
  if (Bits == 64) {
    R = {true, INT64_MIN, INT64_MAX};
    return true;
  }
  R = {true, -(int64_t(1) << (Bits - 1)), (int64_t(1) << (Bits - 1)) - 1};
  return true;
}


bool CodeGenModule::inInt64(__int128 V){
  return V >= INT64_MIN && V <= INT64_MAX;
}


/// The range of A op B (add, sub or mul), when it fits int64.
bool CodeGenModule::combineRange(BinaryOp Op, ValueRange A, ValueRange B,
                         ValueRange &R){
  if (!A.Known || !B.Known)
    return false;
  __int128 Lo, Hi;
  switch (Op) {
  case BinaryOp::Add:
    Lo = (__int128)A.Lo + B.Lo;
    Hi = (__int128)A.Hi + B.Hi;
    break;
  case BinaryOp::Sub:
    Lo = (__int128)A.Lo - B.Hi;
    Hi = (__int128)A.Hi - B.Lo;
    break;
  case BinaryOp::Mul: {
    __int128 P1 = (__int128)A.Lo * B.Lo, P2 = (__int128)A.Lo * B.Hi;
    __int128 P3 = (__int128)A.Hi * B.Lo, P4 = (__int128)A.Hi * B.Hi;
    Lo = std::min(std::min(P1, P2), std::min(P3, P4));
    Hi = std::max(std::max(P1, P2), std::max(P3, P4));
    break;
  }
  default: return false;
  }
  if (!inInt64(Lo) || !inInt64(Hi))
    return false;
  R = {true, (int64_t)Lo, (int64_t)Hi};
  return true;
}


/// X < Lo or X > Hi, for an i64 X.
///
/// Throughout this file, instructions are created one statement at a
/// time, never as two arguments of one call: C++ leaves the order of
/// argument evaluation unspecified, and the IR must not depend on the
/// compiler that built p3 (the self-hosted compiler writes the same IR,
/// SELFHOST.md S10).
llvm::Value *CodeGenModule::outsideRange(llvm::Value *X, int64_t Lo, int64_t Hi){
  // One unsigned comparison: (uint64)(X - Lo) > (uint64)(Hi - Lo). The
  // subtraction wraps, so X < Lo becomes a huge offset.
  llvm::Value *Off = B.CreateSub(X, B.getInt64(Lo));
  llvm::Value *Span = B.CreateSub(B.getInt64(Hi), B.getInt64(Lo));
  return B.CreateICmpUGT(Off, Span);
}


/// Checks that ordinal value V (of type From) lies within Target's bounds.
void CodeGenModule::emitRangeCheck(llvm::Value *V, Type *From, Type *Target,
                    SourceLocation L,
                    llvm::StringRef Msg){
  // An integer converted to an integer type (not a subrange): wraps in an
  // unchecked block, is checked (EIntOverflow) in a checked one whatever
  // {$R} says.
  bool IntConv = llvm::isa<IntegerType>(Target) && From->isIntegerLike();
  bool Checked = IntConv && checksConversions(L);
  if ((!rangeChecks(L) && !Checked) || !Target->isOrdinal())
    return;
  if (IntConv && wraps(L))
    return;
  auto Fail = [&](llvm::Value *Cond) {
    if (Checked)
      emitOverflowCheck(Cond, "integer overflow", L);
    else
      emitRuntimeCheck(Cond, Msg, L);
  };
  OrdinalBounds TB = getOrdinalBounds(Target);
  OrdinalBounds FB = getOrdinalBounds(From);
  if (isSignedOrdinal(From) && isSignedOrdinal(Target)) {
    ValueRange R = rangeOfValue(V);
    if (R.Known && R.Lo >= TB.Lo && R.Hi <= TB.Hi)
      return;
  }
  bool FromQWord = isQWord(From->getBase()), ToQWord = isQWord(Target);
  if (FromQWord) { // its values, unsigned: those above Target's
    if (ToQWord)
      return;
    llvm::Value *X = toI64(V, From);
    llvm::Value *Above = B.CreateICmpUGT(X, B.getInt64(TB.Hi));
    if (TB.Lo > 0) {
      llvm::Value *Below = B.CreateICmpULT(X, B.getInt64(TB.Lo));
      Above = B.CreateOr(Below, Above);
    }
    Fail(Above);
    return;
  }
  // (to qword, TB is 0..INT64_MAX: the negative values are caught)
  if (FB.Lo >= TB.Lo && FB.Hi <= TB.Hi)
    return; // every value of From fits
  llvm::Value *X = toI64(V, From);
  Fail(outsideRange(X, TB.Lo, TB.Hi));
}


/// Converts a value for assignment / parameter passing: integer -> real,
/// and range-checks ordinal values (and set members) against the target.
llvm::Value *CodeGenModule::convertForAssign(llvm::Value *V, Type *From, Type *To,
                              SourceLocation L){
  if (auto *I = llvm::dyn_cast<InterfaceType>(To)) {
    if (From->isNil())
      return llvm::Constant::getNullValue(memType(To));
    if (From->isClass())
      return toInterface(V, I);
    return V; // an interface (the same or a descendant)
  }
  if (To->isReal())
    return toReal(V, From, To);
  if (To->isOrdinal() && From->isOrdinal()) {
    if (From->getBase()->isWideChar() && To->getBase()->isChar()) {
      V = wideToChar(V); // then checked as a char
      From = To->getBase();
    }
    emitRangeCheck(V, From, To, L);
    return convertOrdinal(V, From, To);
  }
  if (auto *TS = llvm::dyn_cast<SetType>(To); TS && rangeChecks(L)) {
    OrdinalBounds TB = getOrdinalBounds(TS->getElementType());
    auto *FS = llvm::cast<SetType>(From);
    OrdinalBounds FB = FS->isEmptySet()
                           ? TB
                           : getOrdinalBounds(FS->getElementType()->getBase());
    if (FS->isEmptySet() || (FB.Lo >= TB.Lo && FB.Hi <= TB.Hi))
      return convertSet(V, From, To);
    // (in From's representation: a member beyond it cannot be there)
    unsigned Bits = setBits(From);
    llvm::Value *Outside =
        B.CreateAnd(V, B.CreateNot(constRangeMask(TB.Lo, TB.Hi, Bits)));
    emitRuntimeCheck(
        B.CreateICmpNE(Outside, llvm::ConstantInt::get(B.getIntNTy(Bits), 0)),
        "set member out of range", L);
  }
  if (To->isSet())
    return convertSet(V, From, To);
  return V;
}


/// L op R (Add, Sub or Mul) in a signed or unsigned integer type, with
/// an overflow check if enabled.
llvm::Value *CodeGenModule::emitCheckedArith(BinaryOp Op, bool Signed, llvm::Value *L,
                              llvm::Value *R, SourceLocation Loc,
                              const llvm::Twine &Name){
  llvm::Intrinsic::ID ID;
  switch (Op) {
  case BinaryOp::Add:
    ID = Signed ? llvm::Intrinsic::sadd_with_overflow
                : llvm::Intrinsic::uadd_with_overflow;
    break;
  case BinaryOp::Sub:
    ID = Signed ? llvm::Intrinsic::ssub_with_overflow
                : llvm::Intrinsic::usub_with_overflow;
    break;
  default:
    ID = Signed ? llvm::Intrinsic::smul_with_overflow
                : llvm::Intrinsic::umul_with_overflow;
    break;
  }
  return emitCheckedArith(ID, L, R, Loc, Name);
}


/// L op R with an overflow check (s/u add/sub/mul.with.overflow).
llvm::Value *CodeGenModule::emitCheckedArith(llvm::Intrinsic::ID ID, llvm::Value *L,
                              llvm::Value *R, SourceLocation Loc,
                              const llvm::Twine &Name){
  BinaryOp Op = ID == llvm::Intrinsic::sadd_with_overflow ||
                        ID == llvm::Intrinsic::uadd_with_overflow
                    ? BinaryOp::Add
                : ID == llvm::Intrinsic::ssub_with_overflow ||
                          ID == llvm::Intrinsic::usub_with_overflow
                    ? BinaryOp::Sub
                    : BinaryOp::Mul;
  bool Signed = ID == llvm::Intrinsic::sadd_with_overflow ||
                ID == llvm::Intrinsic::ssub_with_overflow ||
                ID == llvm::Intrinsic::smul_with_overflow;
  ValueRange LRange = rangeOfValue(L), RRange = rangeOfValue(R);
  ValueRange ResultRange;
  bool CombOk = Signed && combineRange(Op, LRange, RRange, ResultRange);
  bool Safe = CombOk;
  if (Safe) {
    auto *T = llvm::cast<llvm::IntegerType>(L->getType());
    ValueRange TypeRange;
    if (!signedRange(T->getBitWidth(), TypeRange) ||
        ResultRange.Lo < TypeRange.Lo || ResultRange.Hi > TypeRange.Hi)
      Safe = false;
  }
  if (!overflowChecks(Loc) || Safe) {
    // A proven result gets nsw (optimization3 item 4): LLVM may then use
    // it. An unchecked one wraps, as Pascal's unchecked arithmetic does.
    llvm::Value *Result =
        Op == BinaryOp::Add   ? B.CreateAdd(L, R, Name, false, Safe)
        : Op == BinaryOp::Sub ? B.CreateSub(L, R, Name, false, Safe)
                              : B.CreateMul(L, R, Name, false, Safe);
    if (Safe)
      noteRange(Result, ResultRange);
    return Result;
  }
  llvm::Value *Res = B.CreateBinaryIntrinsic(ID, L, R);
  emitOverflowCheck(B.CreateExtractValue(Res, 1), "integer overflow", Loc);
  llvm::Value *Result = B.CreateExtractValue(Res, 0, Name);
  if (Signed) {
    auto *T = llvm::cast<llvm::IntegerType>(L->getType());
    ValueRange TypeRange;
    if (signedRange(T->getBitWidth(), TypeRange)) {
      if (CombOk) {
        int64_t Lo = std::max(TypeRange.Lo, ResultRange.Lo);
        int64_t Hi = std::min(TypeRange.Hi, ResultRange.Hi);
        if (Lo <= Hi)
          noteRange(Result, {true, Lo, Hi});
        else
          noteRange(Result, TypeRange);
      } else if ((Op == BinaryOp::Add || Op == BinaryOp::Mul) &&
                 LRange.Known && LRange.Lo >= 0 && RRange.Known &&
                 RRange.Lo >= 0) {
        noteRange(Result, {true, 0, TypeRange.Hi});
      } else {
        noteRange(Result, TypeRange);
      }
    }
  }
  return Result;
}


/// assert(cond[, msg]): nothing unless assertions are on; else, if cond is
/// false, EAssertionFailed (objfpc) or a runtime error. The message is
/// evaluated only then.
void CodeGenModule::emitAssert(ProcCallStmt *S){
  SourceLocation L = S->getBeginLoc();
  bool On = !CGOpts.Directives
                ? CGOpts.Assertions
                : CGOpts.Directives->isEnabled(CheckDirectives::Assertions, L,
                                               CGOpts.Assertions);
  if (!On)
    return;
  auto Args = S->getArgs();
  llvm::Value *Cond = visitExpr(Args[0]);
  auto *FailBB = newBlock("assert.fail");
  auto *ContBB = newBlock("assert.ok");
  B.CreateCondBr(Cond, ContBB, FailBB); // (the call below is cold)
  B.SetInsertPoint(FailBB);
  llvm::Value *Msg = Args.size() > 1
                         ? emitAnsi(Args[1])
                         : llvm::ConstantPointerNull::get(B.getPtrTy());
  B.CreateCall(excRuntime(LangOpts.ObjKeywords ? "__pas_raise_assert"
                                               : "__pas_assert_failed"),
               {Msg, whereText(L)});
  B.CreateUnreachable();
  B.SetInsertPoint(ContBB);
}


bool CodeGenModule::contractsOn(SourceLocation L) const{
  return !CGOpts.Directives
             ? CGOpts.Contracts
             : CGOpts.Directives->isEnabled(CheckDirectives::Contracts, L,
                                            CGOpts.Contracts);
}


void CodeGenModule::emitClauseCheck(llvm::Value *Cond, llvm::StringRef Message,
                                    SourceLocation L){
  auto *FailBB = newBlock("contract.fail");
  auto *ContBB = newBlock("contract.ok");
  B.CreateCondBr(Cond, ContBB, FailBB);
  B.SetInsertPoint(FailBB);
  B.CreateCall(excRuntime(LangOpts.ObjKeywords ? "__pas_raise_assert"
                                               : "__pas_assert_failed"),
               {getAnsiConstant(Message), whereText(L)});
  B.CreateUnreachable();
  B.SetInsertPoint(ContBB);
}


void CodeGenModule::initLoopMeasures(Stmt *Body){
  if (auto *C = llvm::dyn_cast_or_null<CompoundStmt>(Body))
    initLoopMeasures(C->getBody());
}


void CodeGenModule::initLoopMeasures(llvm::ArrayRef<Stmt *> Body){
  for (Stmt *S : Body) { // (the clauses come first)
    auto *P = llvm::dyn_cast<ProcCallStmt>(S);
    auto *BD = P ? llvm::dyn_cast_or_null<BuiltinDecl>(P->getDecl()) : nullptr;
    if (!BD || (BD->getBuiltinKind() != BuiltinKind::LoopInvariant &&
                BD->getBuiltinKind() != BuiltinKind::LoopDecreases))
      return;
    if (BD->getBuiltinKind() != BuiltinKind::LoopDecreases ||
        !contractsOn(P->getBeginLoc()))
      continue;
    llvm::Value *Slot = createTemp(B.getInt64Ty(), "measure");
    B.CreateStore(B.getInt64(INT64_MAX), Slot);
    MeasureSlots[P] = Slot;
  }
}


/// forall i in Lo..Hi: P, in ordinary code: a loop that ends at the first i
/// for which P is false. The bounds are Integers.
llvm::Value *CodeGenModule::emitForAll(CallExpr *E){
  auto Args = E->getArgs();
  auto *V = llvm::cast<VarDecl>(
      llvm::cast<NameRefExpr>(Args[0])->getDecl());
  Type *T = V->getType();
  llvm::Value *Bounds[2];
  for (unsigned I = 0; I < 2; ++I) {
    Expr *Bound = Args[I + 1];
    llvm::Value *X = visitExpr(Bound);
    emitRangeCheck(X, Bound->getType(), T, Bound->getBeginLoc());
    Bounds[I] = toI64(convertOrdinal(X, Bound->getType(), T), T);
  }
  llvm::Value *Slot = createTemp(memType(T), "forall");
  HandlerVars[V] = Slot;
  auto *LoopBB = newBlock("forall.body");
  auto *NextBB = newBlock("forall.next");
  auto *EndBB = newBlock("forall.end");
  llvm::BasicBlock *PreBB = B.GetInsertBlock();
  B.CreateCondBr(B.CreateICmpSLE(Bounds[0], Bounds[1]), LoopBB, EndBB);
  B.SetInsertPoint(LoopBB);
  llvm::PHINode *I = B.CreatePHI(B.getInt64Ty(), 2, "forall.index");
  I->addIncoming(Bounds[0], PreBB);
  storeScalar(Slot, B.CreateTrunc(I, memType(T)), T);
  llvm::Value *Holds = visitExpr(Args[3]);
  llvm::BasicBlock *BodyEnd = B.GetInsertBlock();
  B.CreateCondBr(Holds, NextBB, EndBB);
  B.SetInsertPoint(NextBB);
  I->addIncoming(B.CreateAdd(I, B.getInt64(1), "forall.inc"), NextBB);
  B.CreateCondBr(B.CreateICmpEQ(I, Bounds[1], "forall.done"), EndBB, LoopBB);
  B.SetInsertPoint(EndBB);
  llvm::PHINode *Phi = B.CreatePHI(B.getInt1Ty(), 3, "forall.holds");
  Phi->addIncoming(B.getTrue(), PreBB);
  Phi->addIncoming(B.getFalse(), BodyEnd);
  Phi->addIncoming(B.getTrue(), NextBB);
  return Phi;
}

/// Whether E has a `forall` or a `permutation`: its clause is for a verifier, not checked at
/// run time (to take it for true would be wrong under `not`).
static bool quantified(Expr *E) {
  if (auto *P = llvm::dyn_cast<ParenExpr>(E))
    return quantified(P->getInner());
  if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
    return quantified(U->getOperand());
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E))
    return quantified(B->getLHS()) || quantified(B->getRHS());
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl());
    if (BD && (BD->getBuiltinKind() == BuiltinKind::ForAll ||
               BD->getBuiltinKind() == BuiltinKind::Permutation))
      return true;
    return llvm::any_of(C->getArgs(), quantified);
  }
  return false;
}

/// invariant E: E holds as each iteration starts. decreases E: E is not
/// negative then, and smaller than the time before.
void CodeGenModule::emitLoopClause(ProcCallStmt *S, bool Decreases){
  SourceLocation L = S->getBeginLoc();
  if (!contractsOn(L))
    return;
  Expr *E = S->getArgs()[0];
  if (quantified(E))
    return;
  if (!Decreases) {
    emitClauseCheck(visitExpr(E), "Loop invariant failed", L);
    return;
  }
  llvm::Value *V = toI64(visitExpr(E), E->getType());
  llvm::Value *Slot = MeasureSlots.lookup(S);
  llvm::Value *Before = B.CreateLoad(B.getInt64Ty(), Slot, "before");
  llvm::Value *Ok = B.CreateAnd(B.CreateICmpSGE(V, B.getInt64(0)),
                                B.CreateICmpSLT(V, Before));
  emitClauseCheck(Ok, "Loop measure did not decrease", L);
  B.CreateStore(V, Slot);
}


bool CodeGenModule::checkedAtRunTime(const RoutineDecl::Contract &C,
                                     bool Ensures) const{
  return C.Ensures == Ensures && !C.Modifies && !C.Decreases &&
         contractsOn(C.Loc) && !quantified(C.Cond);
}


/// The requires (or ensures) of R: where switched on, EAssertionFailed
/// (objfpc) or a runtime error when false, naming the routine and the line.
/// Always: all of them, switched on or not (the entry of a proved routine).
void CodeGenModule::emitContracts(RoutineDecl *R, bool Ensures, bool Always){
  for (const RoutineDecl::Contract &C : R->getContracts()) {
    if (Always ? C.Ensures != Ensures || C.Modifies || C.Decreases
               : !checkedAtRunTime(C, Ensures))
      continue;
    setDebugLoc(C.Loc);
    llvm::Value *Cond = visitExpr(C.Cond);
    std::string Name = R->getName().Spelling.str();
    if (R->getClassName().isValid())
      Name = R->getClassName().Spelling.str() + "." + Name;
    emitClauseCheck(Cond,
                    std::string(Ensures ? "Postcondition" : "Precondition") +
                        " of " + Name + " failed",
                    C.Loc);
  }
}


void CodeGenModule::emitOldValues(RoutineDecl *R){
  for (Expr *E : R->getOldValues()) {
    if (!contractsOn(llvm::cast<UnaryExpr>(E)->getClauseLoc()))
      continue;
    Expr *Operand = llvm::cast<UnaryExpr>(E)->getOperand();
    llvm::Value *V = visitExpr(Operand);
    llvm::Value *Slot = createTemp(V->getType(), "old");
    B.CreateStore(V, Slot);
    OldSlots[E] = Slot;
  }
}


/// Has T values that are not of its type, or parts that have? (A subrange or
/// an enumeration has: see partial() in src/verify/Encode.cpp. So has a
/// string[n], whose length can be above n.)
static bool canBeOutside(Type *T) {
  if (auto *R = llvm::dyn_cast<RecordType>(T))
    return llvm::any_of(R->getAllFields(), [](FieldDecl *F) {
      return canBeOutside(F->getType());
    });
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return canBeOutside(A->getElementType());
  if (auto *O = llvm::dyn_cast<OpenArrayType>(T))
    return canBeOutside(O->getElementType());
  if (auto *S = llvm::dyn_cast<ShortStringType>(T))
    return S->getMaxLength() < 255;
  return llvm::isa<SubrangeType>(T) ||
         (llvm::isa<EnumType>(T) && !T->isBoolean());
}


/// Checks that the variable of type T at Addr (an open array: the slot of its
/// descriptor) holds values of its type.
void CodeGenModule::emitWithinType(llvm::Value *Addr, Type *T,
                                   llvm::StringRef Msg, SourceLocation L){
  if (!canBeOutside(T))
    return;
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    for (FieldDecl *F : R->getAllFields())
      if (canBeOutside(F->getType()))
        emitWithinType(fieldAddress(Addr, R, F), F->getType(), Msg, L);
    return;
  }
  if (auto *A = llvm::dyn_cast<ArrayType>(T)) {
    forEachElement(
        Addr, A,
        [&](llvm::Value *Elem) {
          emitWithinType(Elem, A->getElementType(), Msg, L);
        },
        "within");
    return;
  }
  if (auto *O = llvm::dyn_cast<OpenArrayType>(T)) {
    forEachOpenElement(
        Addr, O,
        [&](llvm::Value *Elem) {
          emitWithinType(Elem, O->getElementType(), Msg, L);
        },
        "within");
    return;
  }
  if (auto *S = llvm::dyn_cast<ShortStringType>(T)) {
    emitRuntimeCheck(B.CreateICmpUGT(B.CreateLoad(B.getInt8Ty(), Addr, "len"),
                                     B.getInt8(S->getMaxLength())),
                     Msg, L);
    return;
  }
  OrdinalBounds Bd = getOrdinalBounds(T);
  emitRuntimeCheck(outsideRange(toI64(loadScalar(Addr, T, "within"), T), Bd.Lo,
                                Bd.Hi),
                   Msg, L);
}


/// R in the messages of its proof entry: M, or T.M.
static std::string entryName(RoutineDecl *R) {
  std::string Name = R->getName().Spelling.str();
  if (R->isMethod() && R->getClass())
    Name = R->getClass()->getName() + "." + Name;
  return Name;
}


/// Checks the requires of R at its proof entry. The strings and the like that
/// they make are released before the proved body is called, and when one fails
/// (an exception that can be caught): see emitRoutineBody, which does the same.
void CodeGenModule::emitEntryRequires(RoutineDecl *R) {
  if (R->getContracts().empty())
    return;
  size_t Mark = LiveTemps.size();
  RoutineTemps.clear();
  llvm::BasicBlock *Before = B.GetInsertBlock();
  llvm::BasicBlock *Body = newBlock("managed.body");
  B.SetInsertPoint(Body);
  emitContracts(R, /*Ensures=*/false, /*Always=*/true);
  llvm::BasicBlock *Leave = B.GetInsertBlock();
  B.SetInsertPoint(Before);
  llvm::Value *ExcFrame = nullptr;
  llvm::BasicBlock *Raised = nullptr;
  if (!RoutineTemps.empty() && mayRaise()) {
    for (llvm::Value *Slot : RoutineTemps) {
      pinInMemory(Slot);
      if (llvm::Value *Live = TempLive.lookup(Slot))
        pinInMemory(Live);
    }
    Raised = newBlock("managed.raise");
    ExcFrame = emitProtect(Raised, "", Body);
  } else {
    B.CreateBr(Body);
  }
  B.SetInsertPoint(Leave);
  if (ExcFrame)
    B.CreateCall(excRuntime("__pas_exc_pop"), {ExcFrame});
  for (llvm::Value *Slot : RoutineTemps)
    clearTemp(Slot);
  if (Raised) {
    llvm::BasicBlock *Ok = B.GetInsertBlock();
    B.SetInsertPoint(Raised);
    for (llvm::Value *Slot : RoutineTemps)
      clearTemp(Slot);
    B.CreateCall(excRuntime("__pas_reraise"), {ExcFrame});
    B.CreateUnreachable();
    B.SetInsertPoint(Ok);
  }
  RoutineTemps.clear();
  LiveTemps.resize(Mark);
}


/// What Get loads from the object Obj, or nil if that is nil: a method that is
/// called on nil goes on up to where it uses a field.
llvm::Value *
CodeGenModule::whenObject(llvm::Value *Obj,
                          llvm::function_ref<llvm::Value *()> Get) {
  llvm::BasicBlock *Before = B.GetInsertBlock();
  auto *Some = newBlock("object"), *Next = newBlock("object.end");
  B.CreateCondBr(B.CreateIsNull(Obj), Next, Some);
  B.SetInsertPoint(Some);
  llvm::Value *V = Get();
  llvm::BasicBlock *From = B.GetInsertBlock();
  B.CreateBr(Next);
  B.SetInsertPoint(Next);
  if (!V)
    return nullptr;
  llvm::PHINode *Phi = B.CreatePHI(B.getPtrTy(), 2);
  Phi->addIncoming(llvm::ConstantPointerNull::get(B.getPtrTy()), Before);
  Phi->addIncoming(V, From);
  return Phi;
}


/// The characters of the ansistrings that a proved routine is given, of those in
/// the fields that a method names, and of the typed constants that it reads, are
/// memory of their own. A const string is not
/// a copy: it must not change while the routine runs, so
/// - no var parameter may be in them (F(s, s[1]));
/// - no var string may be the only one to hold them (F(s, s)). A store to a
///   string that has other references makes a copy first, so two strings can
///   share characters as long as one that no var parameter is does too.
/// (The routine itself holds a string by value: the first is all that matters.)
/// A field that the method changes is as a var parameter here; one that it only
/// reads holds its characters, as a typed constant does.
void CodeGenModule::emitEntryTexts(RoutineDecl *R,
                                   llvm::ArrayRef<EntryMemory> Refs) {
  unsigned Vars = 0, VarTexts = 0;
  bool Given = false; // (something that a field can be)
  for (VarDecl *P : R->getParams()) {
    Given |= isByRef(P) || P->getType()->isOpenArray() ||
             (P->isConstParam() && P->getType()->isAnsiString());
    if (P->isVarParam()) {
      ++Vars;
      VarTexts += P->getType()->isAnsiString();
    }
  }
  const auto &Fields = CGOpts.Elide.find(R)->second.Fields;
  for (const auto &[F, Changes] : Fields)
    VarTexts += Given && Changes && F->getType()->isAnsiString();
  if (!Vars && !VarTexts)
    return;
  std::string Name = entryName(R);
  SourceLocation At = R->getLocation();
  const char *Why = ": its checks were removed for separate ones";
  llvm::SmallVector<EntryMemory, 4> Texts;
  auto AddChars = [&](VarDecl *V, const std::string &What, llvm::Value *Start,
                      bool Var) {
    llvm::Value *N = B.CreateSExt(
        astrCall("__pas_astr_length", B.getInt32Ty(), {Start}), B.getInt64Ty());
    Texts.push_back({V, What, Start,
                     B.CreateInBoundsGEP(B.getInt8Ty(), Start, N, "end"),
                     Var, true});
  };
  auto Add = [&](VarDecl *V, const std::string &What) {
    AddChars(V, What, B.CreateLoad(B.getPtrTy(), varAddress(V), "chars"),
             V->isVarParam());
  };
  for (VarDecl *P : R->getParams())
    if (P->getType()->isAnsiString())
      Add(P, "parameter '" + P->getName().Spelling.str() + "'");
  for (const VarDecl *C : CGOpts.Elide.find(R)->second.Constants)
    if (C->getType()->isAnsiString())
      Add(const_cast<VarDecl *>(C),
          "typed constant '" + C->getName().Spelling.str() + "'");
  for (const auto &[F, Changes] : Fields) {
    auto *Field = const_cast<FieldDecl *>(F);
    if (!Given || !F->getType()->isAnsiString())
      continue;
    llvm::Value *Self = varAddress(R->getSelfVar());
    Self = B.CreateLoad(B.getPtrTy(), Self, "self");
    llvm::Value *Start = whenObject(Self, [&]() -> llvm::Value * {
      return B.CreateLoad(B.getPtrTy(),
                          fieldAddress(Self, R->getClass(), Field), "chars");
    });
    AddChars(nullptr, "field '" + F->getName().Spelling.str() + "'", Start,
             Changes);
  }

  // Stops if Near, and the characters at Start have at most Limit references.
  auto Few = [&](llvm::Value *Near, llvm::Value *Start, llvm::Value *Limit,
                 const std::string &Msg) {
    auto *Shared = newBlock("shared"), *Next = newBlock("shared.end");
    B.CreateCondBr(Near, Shared, Next);
    B.SetInsertPoint(Shared);
    // (a constant's are -1: always copied)
    llvm::Value *Count = B.CreateLoad(
        B.getInt64Ty(),
        B.CreateInBoundsGEP(B.getInt8Ty(), Start, B.getInt64(-16)), "refs");
    emitRuntimeCheck(B.CreateICmpULE(Count, Limit), Msg, At);
    B.CreateBr(Next);
    B.SetInsertPoint(Next);
  };
  for (const EntryMemory &T : Texts)
    for (const EntryMemory &X : Refs) {
      // (a field is in the object, which is in no string)
      if (!X.Of || X.Of->getType()->isAnsiString() || (!X.Var && !T.Var))
        continue;
      llvm::Value *Before = B.CreateICmpULT(X.Start, T.End);
      llvm::Value *After = B.CreateICmpULT(T.Start, X.End);
      llvm::Value *Both = B.CreateAnd(Before, After);
      Both = B.CreateAnd(Both, B.CreateICmpULT(T.Start, T.End));
      if (X.MayBeEmpty)
        Both = B.CreateAnd(Both, B.CreateICmpULT(X.Start, X.End));
      std::string Msg = X.What + " of " + Name + " overlaps " + T.What + Why;
      if (X.Var)
        emitRuntimeCheck(Both, Msg, At);
      else // (part of a string that T can share)
        Few(Both, T.Start, B.getInt64(VarTexts), Msg);
    }
  if (!VarTexts)
    return;
  for (const EntryMemory &S : Texts) {
    if (!S.Of || !S.Of->isConstParam())
      continue; // (a typed constant or a field holds its characters itself)
    llvm::Value *Same = nullptr; // how many var strings have them
    for (const EntryMemory &T : Texts)
      if (T.Var) {
        llvm::Value *One =
            B.CreateZExt(B.CreateICmpEQ(S.Start, T.Start), B.getInt64Ty());
        Same = Same ? B.CreateAdd(Same, One) : One;
      }
    llvm::Value *Near = B.CreateICmpNE(Same, B.getInt64(0));
    Near = B.CreateAnd(Near, B.CreateICmpULT(S.Start, S.End));
    Few(Near, S.Start, Same,
        S.What + " of " + Name + " overlaps a " +
            (Vars ? "var parameter" : "field that it changes") + Why);
  }
}


/// The entry of a proved routine, for code that is not proved: checks what the
/// proof takes for granted (Encoder::elidability in src/verify/Encode.cpp says
/// of which routines all of it can be), then calls the proved body:
/// - parameters, and the typed constants read, hold values of their types;
/// - the requires hold;
/// - a var parameter overlaps no other by reference, nor a typed constant;
/// - nor the characters of a string (emitEntryTexts);
/// - the fields that a method names hold values of their types too, and are none
///   of its parameters, nor are the elements of a dynamic array.
void CodeGenModule::emitProofEntry(RoutineDecl *R){
  llvm::Function *F = Functions[R];
  CurFn = F;
  NoRaiseCalls.clear();
  AddrAligns.clear();
  CurRoutine = R;
  CurSP = nullptr;
  CurFrame = nullptr;
  CurPin = nullptr;
  PinTemps = false;
  LocalAddrs.clear();
  SliceLocals.clear();
  SliceParams.clear();
  B.SetCurrentDebugLocation(llvm::DebugLoc());
  B.SetInsertPoint(llvm::BasicBlock::Create(M.getContext(), "entry", F));
  std::string Name = entryName(R);
  SourceLocation At = R->getLocation();

  // The slots that the parameters have in the frame of the body (a string by
  // value has one) are not here.
  llvm::SmallVector<std::pair<VarDecl *, unsigned>, 4> InBody;
  for (VarDecl *P : R->getParams())
    if (auto It = FrameSlots.find(P); It != FrameSlots.end()) {
      InBody.push_back({P, It->second});
      FrameSlots.erase(It);
    }
  llvm::SmallVector<EntryMemory, 8> Refs;
  const unsigned ResultArg = needsLink(R) ? 1 : 0;
  unsigned ArgNo =
      ResultArg + (R->isFunction() && returnsByPointer(R->getResultType()));
  llvm::Value *Self = nullptr;
  if (R->hasSelf()) {
    Self = F->getArg(ArgNo++);
    llvm::Value *Slot = B.CreateAlloca(B.getPtrTy(), nullptr, "self.addr");
    LocalAddrs[R->getSelfVar()] = Slot;
    B.CreateStore(Self, Slot);
  }
  for (VarDecl *P : R->getParams()) {
    llvm::Value *Arg = F->getArg(ArgNo++);
    if (!isByRef(P) && P->getType()->isStructured() &&
        !P->getType()->isOpenArray()) {
      LocalAddrs[P] = Arg; // (only read here: the body makes its copy)
      if (auto *S = llvm::dyn_cast<ShortStringType>(P->getType());
          S && canBeOutside(S)) { // (cut to fit, as that is)
        llvm::Value *Cut = B.CreateAlloca(memType(S), nullptr,
                                          P->getName().Name + ".addr");
        B.CreateCall(RT.StrAssign, {Cut, B.getInt32(S->getMaxLength()), Arg});
        LocalAddrs[P] = Cut;
      }
      continue;
    }
    llvm::Value *Slot = B.CreateAlloca(
        isByRef(P) ? B.getPtrTy() : memType(P->getType()), nullptr,
        P->getName().Name + ".addr");
    LocalAddrs[P] = Slot;
    if (isByRef(P) || P->getType()->isOpenArray())
      B.CreateStore(Arg, Slot);
    else
      storeScalar(Slot, Arg, P->getType());
  }
  for (VarDecl *P : R->getParams()) {
    std::string What = "parameter '" + P->getName().Spelling.str() + "'";
    emitWithinType(varAddress(P), P->getType(),
                   What + " of " + Name + " is outside its type", At);
    if (auto *O = llvm::dyn_cast<OpenArrayType>(P->getType())) {
      if (!P->isVarParam() && !P->isConstParam())
        continue; // (copied)
      llvm::Value *Desc = B.CreateLoad(B.getPtrTy(), varSlot(P), "open");
      llvm::Value *Data = B.CreateLoad(B.getPtrTy(), Desc, "data");
      llvm::Value *N = openCount(Desc);
      Refs.push_back({P, What, Data,
                      B.CreateInBoundsGEP(memType(O->getElementType()), Data, N,
                                          "end"),
                      P->isVarParam(), true});
    } else if (isByRef(P)) {
      llvm::Value *Start = varAddress(P), *End;
      if (P->isConstParam() && P->getType()->isShortString()) {
        // (the variable that was passed can be a shorter one: up to its length)
        llvm::Value *N = B.CreateZExt(
            B.CreateLoad(B.getInt8Ty(), Start, "len"), B.getInt64Ty());
        End = B.CreateInBoundsGEP(B.getInt8Ty(), Start,
                                  B.CreateAdd(N, B.getInt64(1)), "end");
      } else {
        End = B.CreateConstInBoundsGEP1_64(memType(P->getType()), Start, 1,
                                           "end");
      }
      Refs.push_back({P, What, Start, End, P->isVarParam(), false});
    }
  }
  size_t Params = Refs.size();
  for (const VarDecl *C : CGOpts.Elide.find(R)->second.Constants) {
    std::string What = "typed constant '" + C->getName().Spelling.str() + "'";
    llvm::Value *Start = varAddress(const_cast<VarDecl *>(C));
    emitWithinType(Start, C->getType(),
                   What + ", which " + Name + " reads, is outside its type", At);
    Refs.push_back({const_cast<VarDecl *>(C), What, Start,
                    B.CreateConstInBoundsGEP1_64(memType(C->getType()), Start, 1,
                                                 "end"),
                    false, false});
  }
  const auto &Fields = CGOpts.Elide.find(R)->second.Fields;
  if (llvm::any_of(Fields, [](const auto &X) {
        return canBeOutside(X.first->getType());
      }))
    whenObject(Self, [&]() -> llvm::Value * {
      for (const auto &[X, Changes] : Fields)
        emitWithinType(fieldAddress(Self, R->getClass(),
                                    const_cast<FieldDecl *>(X)),
                       X->getType(),
                       "field '" + X->getName().Spelling.str() + "' of " + Name +
                           " is outside its type",
                       At);
      return nullptr;
    });
  for (const auto &[X, Changes] : Fields) {
    if (!Params)
      break;
    auto *Field = const_cast<FieldDecl *>(X);
    Type *T = X->getType();
    std::string What = "field '" + X->getName().Spelling.str() + "'";
    llvm::Value *Start = fieldAddress(Self, R->getClass(), Field);
    Refs.push_back({nullptr, What, Start,
                    B.CreateConstInBoundsGEP1_64(memType(T), Start, 1, "end"),
                    Changes, false});
    if (!T->isDynArray())
      continue;
    llvm::Value *Data = whenObject(Self, [&]() -> llvm::Value * {
      return B.CreateLoad(B.getPtrTy(), Start, "data");
    });
    llvm::Value *N = astrCall("__pas_dyn_length", B.getInt64Ty(), {Data});
    Refs.push_back(
        {nullptr, What, Data,
         B.CreateInBoundsGEP(
             memType(llvm::cast<DynArrayType>(T)->getElementType()), Data, N,
             "end"),
         false, true});
  }
  for (size_t I = 0; I < Params; ++I)
    for (size_t J = I + 1; J < Refs.size(); ++J) {
      const EntryMemory &X = Refs[I], &Y = Refs[J];
      if (!X.Var && !Y.Var)
        continue;
      llvm::Value *Before = B.CreateICmpULT(X.Start, Y.End);
      llvm::Value *After = B.CreateICmpULT(Y.Start, X.End);
      llvm::Value *Both = B.CreateAnd(Before, After);
      for (const EntryMemory *E : {&X, &Y})
        if (E->MayBeEmpty)
          Both = B.CreateAnd(Both, B.CreateICmpULT(E->Start, E->End));
      emitRuntimeCheck(Both,
                       X.What + " of " + Name + " overlaps " + Y.What +
                           ": its checks were removed for separate ones",
                       At);
    }
  emitEntryTexts(R, Refs);
  emitEntryRequires(R);
  llvm::SmallVector<llvm::Value *, 8> Args;
  for (llvm::Argument &A : F->args())
    Args.push_back(&A);
  for (auto &[P, Slot] : InBody)
    FrameSlots[P] = Slot;
  llvm::CallInst *Call = B.CreateCall(ProvedFns[R], Args);
  if (R->isFunction() && returnsByPointer(R->getResultType()))
    addResultCallAttrs(Call, ResultArg, R->getResultType());
  if (F->getReturnType()->isVoidTy())
    B.CreateRetVoid();
  else
    B.CreateRet(Call);
}


/// if (Cond) integer overflow (What): a runtime error, or (objfpc) an
/// EIntOverflow exception, as in Free Pascal with SysUtils.
void CodeGenModule::emitOverflowCheck(llvm::Value *Cond, const std::string &What,
                       SourceLocation L){
  if (!LangOpts.ObjKeywords || provedHere(What, L)) {
    emitRuntimeCheck(Cond, What, L);
    return;
  }
  if (elidedHere(What, L))
    return;
  auto *ErrBB = newBlock("rt.error");
  auto *ContBB = newBlock("rt.ok");
  llvm::MDBuilder MDB(M.getContext());
  B.CreateCondBr(Cond, ErrBB, ContBB, MDB.createUnlikelyBranchWeights());
  B.SetInsertPoint(ErrBB);
  B.CreateCall(excRuntime("__pas_raise_overflow"), {whereText(L)});
  B.CreateUnreachable();
  B.SetInsertPoint(ContBB);
}


/// The range of the signed x and y: with a non-negative operand, 0 up to
/// it (the other operand's bits can only clear its bits).
CodeGenModule::ValueRange CodeGenModule::andRange(ValueRange X, ValueRange Y) {
  if (X.Known && X.Lo >= 0 && Y.Known && Y.Lo >= 0)
    return {true, 0, std::min(X.Hi, Y.Hi)};
  if (X.Known && X.Lo >= 0)
    return {true, 0, X.Hi};
  if (Y.Known && Y.Lo >= 0)
    return {true, 0, Y.Hi};
  return {};
}


/// The range of the signed l div c, for a constant c > 0: l's range (or
/// its type's) divided by c; division truncates, which is monotonic.
CodeGenModule::ValueRange CodeGenModule::divRange(llvm::Value *L, llvm::Value *R) const {
  auto *C = llvm::dyn_cast<llvm::ConstantInt>(R);
  if (!C || C->getBitWidth() > 64 || C->getSExtValue() <= 0)
    return {};
  int64_t D = C->getSExtValue();
  ValueRange X = rangeOfValue(L);
  if (!X.Known && !signedRange(L->getType()->getIntegerBitWidth(), X))
    return {};
  return {true, X.Lo / D, X.Hi / D};
}


/// The range of the signed l mod c, for a constant c > 0: 0 .. c-1 for a
/// non-negative l (and in ISO mode, where the result is never negative),
/// else -(c-1) .. c-1 (Turbo/FPC: the sign of l). Within l's own range
/// when that is smaller.
CodeGenModule::ValueRange CodeGenModule::modRange(llvm::Value *L, llvm::Value *R) const {
  auto *C = llvm::dyn_cast<llvm::ConstantInt>(R);
  if (!C || C->getBitWidth() > 64 || C->getSExtValue() <= 0)
    return {};
  int64_t M = C->getSExtValue() - 1;
  ValueRange X = rangeOfValue(L);
  if (LangOpts.Mode == LangMode::ISO)
    return {true, 0, M};
  if (X.Known && X.Lo >= 0)
    return {true, 0, std::min(M, X.Hi)};
  if (X.Known)
    return {true, std::max(-M, std::min(X.Lo, int64_t(0))),
            std::min(M, std::max(X.Hi, int64_t(0)))};
  return {true, -M, M};
}


namespace {
class BorrowCheck {
  RoutineDecl *R;
  VarSet SafeLocals;

  bool isSafeLocalOrResult(Decl *D) const {
    auto *V = llvm::dyn_cast_or_null<VarDecl>(D);
    if (!V)
      return false;
    return (R->isFunction() && V == R->getResultVar()) || SafeLocals.count(V);
  }

  bool safeTarget(Expr *E) const {
    if (!E)
      return false;
    while (auto *P = llvm::dyn_cast<ParenExpr>(E))
      E = P->getInner();
    auto *N = llvm::dyn_cast<NameRefExpr>(E);
    return N && !N->getWith() && isSafeLocalOrResult(N->getDecl());
  }

public:
  explicit BorrowCheck(RoutineDecl *R) : R(R) {
    for (Decl *D : R->getBody()->getDecls())
      if (auto *V = llvm::dyn_cast<VarDecl>(D);
          V && !V->isTypedConst() && !V->getAbsolute() && !V->isOwned() &&
          !V->isCaptured())
        SafeLocals.insert(V);
  }

  bool safeExpr(Expr *E) const {
    if (!E)
      return true;
    if (E->getConversion())
      return false;
    if (llvm::isa<IntegerLiteralExpr>(E) || llvm::isa<RealLiteralExpr>(E) ||
        llvm::isa<StringLiteralExpr>(E) || llvm::isa<NilExpr>(E))
      return true;
    if (auto *P = llvm::dyn_cast<ParenExpr>(E))
      return safeExpr(P->getInner());
    if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
      if (N->getWith())
        return false;
      Decl *D = N->getDecl();
      return D && !llvm::isa<RoutineDecl>(D) && !llvm::isa<PropertyDecl>(D);
    }
    if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
      return !U->getOperator() && safeExpr(U->getOperand());
    if (auto *B = llvm::dyn_cast<BinaryExpr>(E))
      return !B->getOperator() && safeExpr(B->getLHS()) &&
             safeExpr(B->getRHS());
    if (auto *I = llvm::dyn_cast<IndexExpr>(E))
      return !I->getProperty() && safeExpr(I->getBase()) &&
             safeExpr(I->getIndex());
    if (auto *Sl = llvm::dyn_cast<SliceExpr>(E))
      return safeExpr(Sl->getBase()) && safeExpr(Sl->getLo()) &&
             safeExpr(Sl->getHi());
    if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
      Decl *M = F->getMember();
      if (!F->getConstRef() && !llvm::isa_and_nonnull<FieldDecl>(M))
        return false;
      return safeExpr(F->getBase());
    }
    if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
      for (CaseArm *A : C->getArms())
        if (!safeExpr(A->getValue()))
          return false;
      return safeExpr(C->getSelector()) &&
             (!C->getElseValue() || safeExpr(C->getElseValue()));
    }
    if (auto *C = llvm::dyn_cast<CondExpr>(E))
      return safeExpr(C->getCond()) && safeExpr(C->getThen()) &&
             safeExpr(C->getElse());
    if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
      if (C->isVarCast() || C->isMethodCast() || C->getCalleeValue() ||
          C->getWith())
        return false;
      auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl());
      if (!BD)
        return false;
      switch (BD->getBuiltinKind()) {
      case BuiltinKind::Length:
      case BuiltinKind::Copy:
      case BuiltinKind::Pos:
      case BuiltinKind::Concat:
      case BuiltinKind::Ord:
      case BuiltinKind::Chr:
      case BuiltinKind::High:
      case BuiltinKind::Low:
      case BuiltinKind::SizeOf:
      case BuiltinKind::OffsetOf:
      case BuiltinKind::Assigned:
      case BuiltinKind::Succ:
      case BuiltinKind::Pred:
      case BuiltinKind::Abs:
      case BuiltinKind::Sqr:
      case BuiltinKind::Odd:
        break;
      default:
        return false;
      }
      for (Expr *A : C->getArgs())
        if (!safeExpr(A))
          return false;
      return true;
    }
    return false;
  }

  bool safeStmt(Stmt *S) const {
    if (!S || llvm::isa<EmptyStmt>(S))
      return true;
    if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
      for (Stmt *X : C->getBody())
        if (!safeStmt(X))
          return false;
      return true;
    }
    if (auto *A = llvm::dyn_cast<AssignStmt>(S))
      return !A->isCompound() && safeTarget(A->getTarget()) &&
             safeExpr(A->getValue());
    if (auto *I = llvm::dyn_cast<IfStmt>(S))
      return safeExpr(I->getCond()) && safeStmt(I->getThen()) &&
             safeStmt(I->getElse());
    if (auto *W = llvm::dyn_cast<WhileStmt>(S))
      return safeExpr(W->getCond()) && safeStmt(W->getBody());
    if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
      if (!safeExpr(Rp->getCond()))
        return false;
      for (Stmt *X : Rp->getBody())
        if (!safeStmt(X))
          return false;
      return true;
    }
    if (auto *F = llvm::dyn_cast<ForStmt>(S))
      return safeTarget(F->getVar()) && safeExpr(F->getInit()) &&
             safeExpr(F->getFinal()) && safeStmt(F->getBody());
    if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
      if (C->getLowered())
        return safeStmt(C->getLowered());
      if (!safeExpr(C->getSelector()))
        return false;
      for (CaseArm *A : C->getArms()) {
        for (CaseLabel *L : A->getLabels())
          if (!safeExpr(L->Lo) || !safeExpr(L->Hi))
            return false;
        if (!safeStmt(A->getBody()))
          return false;
      }
      for (Stmt *X : C->getElseBody())
        if (!safeStmt(X))
          return false;
      return true;
    }
    if (auto *V = llvm::dyn_cast<VarDeclStmt>(S)) {
      for (VarDecl *VD : V->getVars())
        if (VD->isOwned())
          return false;
      if (V->getInitAssign())
        return safeStmt(V->getInitAssign());
      return safeExpr(V->getInit());
    }
    if (auto *P = llvm::dyn_cast<ProcCallStmt>(S)) {
      if (P->getWith() || P->getCalleeValue())
        return false;
      auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(P->getDecl());
      if (!BD)
        return false;
      switch (BD->getBuiltinKind()) {
      case BuiltinKind::Break:
      case BuiltinKind::Continue:
        return true;
      case BuiltinKind::Exit:
        return P->getArgs().empty() || safeExpr(P->getArgs()[0]);
      case BuiltinKind::Inc:
      case BuiltinKind::Dec:
        return !P->getArgs().empty() && safeTarget(P->getArgs()[0]) &&
               P->getArgs()[0]->getType()->isOrdinal() &&
               (P->getArgs().size() < 2 || safeExpr(P->getArgs()[1]));
      default:
        return false;
      }
    }
    return false;
  }
};


/// What a routine may change that a held owner could be: bit 1 a string, bit 2
/// a dynamic array, bit 4 anything else counted or unknown. G1b skips a hold
/// when the callee cannot change the kind of owner. Memoized in Memo; a
/// routine being summarized meets itself as "anything".
class OwnerEffects {
  RoutineDecl *R;
  llvm::DenseMap<RoutineDecl *, unsigned> &Memo;
  VarSet Safe;

  static constexpr unsigned All = 7;

  static bool hasBody(RoutineDecl *D) {
    return D->getBody() && D->getBody()->getBody();
  }

  static Expr *noParens(Expr *E) {
    while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(E))
      E = P->getInner();
    return E;
  }

  static unsigned writeOf(Type *T) {
    if (!T || !isManaged(T))
      return 0;
    if (T->isAnsiString())
      return 1;
    if (T->isDynArray())
      return 2;
    return All;
  }

  bool safeRoot(Expr *E) const {
    E = noParens(E);
    for (;;) {
      if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
        if (!F->getBase()->getType()->isRecord() ||
            !llvm::isa_and_nonnull<FieldDecl>(F->getMember()))
          return false;
        E = noParens(F->getBase());
        continue;
      }
      if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
        if (I->getProperty() || !I->getBase()->getType()->isArray())
          return false;
        E = noParens(I->getBase());
        continue;
      }
      break;
    }
    auto *N = llvm::dyn_cast<NameRefExpr>(E);
    if (!N)
      return false;
    if (N->getWith()) // (a constructor's fields: the new object's own)
      return R->isConstructor();
    auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
    return V && (Safe.count(V) || (R->isFunction() && V == R->getResultVar()));
  }

  /// A write to the target T: its sub-expressions are read, the target
  /// itself changes (unless it is part of a local).
  unsigned target(Expr *T) const {
    if (!T)
      return All;
    unsigned E = expr(T);
    if (safeRoot(T))
      return E;
    return E | writeOf(T->getType());
  }

  unsigned args(llvm::ArrayRef<Expr *> A) const {
    unsigned E = 0;
    for (Expr *X : A)
      E |= expr(X);
    return E;
  }

  unsigned callee(RoutineDecl *D) const {
    if (D == R)
      return All;
    switch (D ? D->getBuiltin() : TObjectMethod::None) {
    case TObjectMethod::Create:
    case TObjectMethod::ExceptionCreate:
    case TObjectMethod::ExceptionCreateFmt:
    case TObjectMethod::ClassName:
    case TObjectMethod::ClassType:
    case TObjectMethod::ClassParent:
    case TObjectMethod::InheritsFrom:
    case TObjectMethod::InstanceSize:
      return 0; // (the message of a new exception, or a read)
    case TObjectMethod::Destroy:
    case TObjectMethod::Free:
      return All;
    case TObjectMethod::None:
      break;
    }
    if (D && D->isExternal() && D->hasAttribute("noownereffects"))
      return 0; // (the declaration's word: it never frees or sets a counted value)
    if (D && !hasBody(D) && D->getEffectsHint() >= 0)
      return D->getEffectsHint(); // (the unit's .p3i says)
    if (!D || !D->getBody() || !D->getBody()->getBody() || D->isExternal() ||
        D->isAsync() || D->isIterator() || D->isDispatched() ||
        D->isDestructor() || D->hasTry())
      return All;
    auto It = Memo.find(D);
    if (It != Memo.end())
      return It->second;
    Memo[D] = All; // while being summarized
    unsigned M = OwnerEffects(D, Memo).body();
    Memo[D] = M;
    return M;
  }

  unsigned builtin(BuiltinKind K, llvm::ArrayRef<Expr *> A) const {
    switch (K) {
    case BuiltinKind::Length:
    case BuiltinKind::Copy:
    case BuiltinKind::Pos:
    case BuiltinKind::Concat:
    case BuiltinKind::Ord:
    case BuiltinKind::Chr:
    case BuiltinKind::High:
    case BuiltinKind::Low:
    case BuiltinKind::SizeOf:
    case BuiltinKind::OffsetOf:
    case BuiltinKind::Assigned:
    case BuiltinKind::Succ:
    case BuiltinKind::Pred:
    case BuiltinKind::Abs:
    case BuiltinKind::Sqr:
    case BuiltinKind::Odd:
    case BuiltinKind::UpCase:
    case BuiltinKind::Break:
    case BuiltinKind::Continue:
    case BuiltinKind::Exit:
    case BuiltinKind::Write:
    case BuiltinKind::Writeln:
    case BuiltinKind::Move:
    case BuiltinKind::FillChar:
      return args(A);
    case BuiltinKind::SpanToString:
    case BuiltinKind::Sin:
    case BuiltinKind::Cos:
    case BuiltinKind::Exp:
    case BuiltinKind::Ln:
    case BuiltinKind::Sqrt:
    case BuiltinKind::Arctan:
    case BuiltinKind::Trunc:
    case BuiltinKind::Round:
    case BuiltinKind::AddChecked:
    case BuiltinKind::SubChecked:
    case BuiltinKind::MulChecked:
    case BuiltinKind::BEtoN:
    case BuiltinKind::NtoBE:
    case BuiltinKind::LEtoN:
    case BuiltinKind::NtoLE:
    case BuiltinKind::SwapEndian:
    case BuiltinKind::PopCnt:
    case BuiltinKind::CountTrailingZeros:
    case BuiltinKind::CountLeadingZeros:
    case BuiltinKind::VectorMask:
    case BuiltinKind::VectorLoad:
    case BuiltinKind::VectorStore:
    case BuiltinKind::VectorSelect:
    case BuiltinKind::VectorMin:
    case BuiltinKind::VectorMax:
    case BuiltinKind::VectorAbs:
    case BuiltinKind::VectorSum:
    case BuiltinKind::VectorAny:
    case BuiltinKind::VectorAll:
    case BuiltinKind::VectorSqrt:
    case BuiltinKind::VectorFma:
    case BuiltinKind::VectorShuffle:
    case BuiltinKind::VectorLookup16:
    case BuiltinKind::VectorDot:
    case BuiltinKind::VectorLen:
    case BuiltinKind::DoubleToBits:
    case BuiltinKind::BitsToDouble:
      return args(A);
    case BuiltinKind::SpanCopy:
    case BuiltinKind::SpanFill: { // (elements that are not counted)
      for (Expr *X : A)
        if (X->getType() && X->getType()->isSpan() &&
            isManaged(llvm::cast<SpanType>(X->getType())->getElementType()))
          return All;
      return args(A);
    }
    case BuiltinKind::Inc:
    case BuiltinKind::Dec:
      if (A.empty() || isManaged(A[0]->getType()))
        return All;
      return args(A);
    case BuiltinKind::SetLength:
      if (A.empty())
        return All;
      return target(A[0]) | args(A.drop_front());
    default:
      return All;
    }
  }

  unsigned call(Decl *D, llvm::ArrayRef<Expr *> A, WithContext *W,
                Expr *Value, bool Cast) const {
    if (Value)
      return All;
    if (Cast)
      return args(A);
    if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(D))
      return W ? All : builtin(BD->getBuiltinKind(), A);
    auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(D);
    if (!RD)
      return All;
    unsigned E = callee(RD) | args(A);
    if (W)
      E |= W->Record ? expr(W->Record) : All;
    return E;
  }

public:
  OwnerEffects(RoutineDecl *R, llvm::DenseMap<RoutineDecl *, unsigned> &Memo)
      : R(R), Memo(Memo) {
    for (VarDecl *P : R->getParams())
      if (!P->isVarParam() && !P->isOutParam() && !P->isConstParam() &&
          !P->isCaptured())
        Safe.insert(P);
    if (R->getBody())
      for (Decl *D : R->getBody()->getDecls())
        if (auto *V = llvm::dyn_cast<VarDecl>(D);
            V && !V->isTypedConst() && !V->getAbsolute() && !V->isOwned() &&
            !V->isCaptured() && !V->isClassVar())
          Safe.insert(V);
  }

  unsigned body() const {
    if (R->isExternal() && R->hasAttribute("noownereffects"))
      return 0;
    if (!hasBody(R) && R->getEffectsHint() >= 0)
      return R->getEffectsHint();
    if (!R->getBody() || !R->getBody()->getBody())
      return All;
    for (Decl *D : R->getBody()->getDecls())
      if (llvm::isa<RoutineDecl>(D))
        return All;
    return stmt(R->getBody()->getBody());
  }

  unsigned expr(Expr *E) const {
    if (!E)
      return 0;
    if (E->getConversion())
      return All;
    if (llvm::isa<IntegerLiteralExpr>(E) || llvm::isa<RealLiteralExpr>(E) ||
        llvm::isa<StringLiteralExpr>(E) || llvm::isa<NilExpr>(E))
      return 0;
    if (auto *P = llvm::dyn_cast<ParenExpr>(E))
      return expr(P->getInner());
    if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
      Decl *D = N->getDecl();
      if (auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(D))
        return callee(RD); // (a call written without parentheses, or a read)
      if (!D || llvm::isa<PropertyDecl>(D))
        return All;
      return 0;
    }
    if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
      return U->getOperator() ? All : expr(U->getOperand());
    if (auto *B = llvm::dyn_cast<BinaryExpr>(E))
      return B->getOperator() ? All : expr(B->getLHS()) | expr(B->getRHS());
    if (auto *I = llvm::dyn_cast<IndexExpr>(E))
      return I->getProperty() ? All : expr(I->getBase()) | expr(I->getIndex());
    if (auto *Sl = llvm::dyn_cast<SliceExpr>(E))
      return expr(Sl->getBase()) | expr(Sl->getLo()) | expr(Sl->getHi());
    if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
      if (!F->getConstRef() && !llvm::isa_and_nonnull<FieldDecl>(F->getMember()))
        return All;
      return expr(F->getBase());
    }
    if (auto *D = llvm::dyn_cast<DerefExpr>(E))
      return expr(D->getBase());
    if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
      unsigned M = expr(C->getSelector()) | expr(C->getElseValue());
      for (CaseArm *A : C->getArms())
        M |= expr(A->getValue());
      return M;
    }
    if (auto *C = llvm::dyn_cast<CondExpr>(E))
      return expr(C->getCond()) | expr(C->getThen()) | expr(C->getElse());
    if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
      if (llvm::isa_and_nonnull<TypeDecl>(C->getDecl()) &&
          !C->getCalleeValue() && C->getType() && !isManaged(C->getType()))
        return args(C->getArgs()); // (a typecast to a plain type)
      return call(C->getDecl(), C->getArgs(), C->getWith(),
                  C->getCalleeValue(), C->isVarCast());
    }
    if (auto *IC = llvm::dyn_cast<IndirectCallExpr>(E)) {
      // obj.Method(args): a direct method; any other callee is unknown
      auto *F = llvm::dyn_cast<FieldExpr>(IC->getCallee());
      auto *M = F ? llvm::dyn_cast_or_null<RoutineDecl>(F->getMember()) : nullptr;
      if (!M)
        return All;
      return callee(M) | expr(F->getBase()) | args(IC->getArgs());
    }
    return All;
  }

  unsigned stmt(Stmt *S) const {
    if (!S || llvm::isa<EmptyStmt>(S))
      return 0;
    if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
      unsigned M = 0;
      for (Stmt *X : C->getBody())
        M |= stmt(X);
      return M;
    }
    if (auto *A = llvm::dyn_cast<AssignStmt>(S))
      return target(A->getTarget()) | expr(A->getValue());
    if (auto *I = llvm::dyn_cast<IfStmt>(S))
      return expr(I->getCond()) | stmt(I->getThen()) | stmt(I->getElse());
    if (auto *W = llvm::dyn_cast<WhileStmt>(S))
      return expr(W->getCond()) | stmt(W->getBody());
    if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
      unsigned M = expr(Rp->getCond());
      for (Stmt *X : Rp->getBody())
        M |= stmt(X);
      return M;
    }
    if (auto *F = llvm::dyn_cast<ForStmt>(S))
      return target(F->getVar()) | expr(F->getInit()) | expr(F->getFinal()) |
             stmt(F->getBody());
    if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
      if (C->getLowered())
        return stmt(C->getLowered());
      unsigned M = expr(C->getSelector());
      for (CaseArm *A : C->getArms()) {
        for (CaseLabel *L : A->getLabels())
          M |= expr(L->Lo) | expr(L->Hi);
        M |= stmt(A->getBody());
      }
      for (Stmt *X : C->getElseBody())
        M |= stmt(X);
      return M;
    }
    if (auto *V = llvm::dyn_cast<VarDeclStmt>(S)) {
      for (VarDecl *VD : V->getVars())
        if (VD->isOwned() || VD->isCaptured() || VD->getAbsolute())
          return All;
      unsigned M = V->getInitAssign() ? stmt(V->getInitAssign())
                                      : expr(V->getInit());
      for (VarDecl *VD : V->getVars())
        const_cast<OwnerEffects *>(this)->Safe.insert(VD);
      return M;
    }
    if (auto *P = llvm::dyn_cast<ProcCallStmt>(S))
      return call(P->getDecl(), P->getArgs(), P->getWith(),
                  P->getCalleeValue(), false);
    if (auto *IC = llvm::dyn_cast<IndirectCallStmt>(S))
      return expr(IC->getCall());
    if (auto *Rs = llvm::dyn_cast<RaiseStmt>(S))
      return expr(Rs->getObject()) | expr(Rs->getAddress()) |
             expr(Rs->getFrame());
    return All;
  }
};

static Expr *unwrapParens(Expr *E) {
  while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(E))
    E = P->getInner();
  return E;
}

static bool isCompareBinaryOp(BinaryOp Op) {
  return Op == BinaryOp::Eq || Op == BinaryOp::Ne || Op == BinaryOp::Lt ||
         Op == BinaryOp::Le || Op == BinaryOp::Gt || Op == BinaryOp::Ge;
}

static bool isAnsiSliceCompareExpr(const BinaryExpr *B) {
  if (!B || B->getOperator() || !isCompareBinaryOp(B->getOp()))
    return false;
  Type *LT = B->getLHS()->getType(), *RT = B->getRHS()->getType();
  return (LT->isAnsiString() || RT->isAnsiString()) &&
         (LT->isStringType() || LT->isStringLiteral() || LT->isCharLike() ||
          LT->isAnsiString()) &&
         (RT->isStringType() || RT->isStringLiteral() || RT->isCharLike() ||
          RT->isAnsiString());
}

class SliceParamCheck {
  VarDecl *Param;

public:
  explicit SliceParamCheck(VarDecl *Param) : Param(Param) {}

  bool checkExprNoRef(Expr *E) const {
    if (!E)
      return true;
    if (E->getConversion())
      return false;
    if (llvm::isa<IntegerLiteralExpr>(E) || llvm::isa<RealLiteralExpr>(E) ||
        llvm::isa<StringLiteralExpr>(E) || llvm::isa<NilExpr>(E))
      return true;
    if (auto *P = llvm::dyn_cast<ParenExpr>(E))
      return checkExprNoRef(P->getInner());
    if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
      return !N->getWith() && N->getDecl() != Param;
    if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
      return !U->getOperator() && checkExprNoRef(U->getOperand());
    if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
      if (isAnsiSliceCompareExpr(B)) {
        auto *L = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(B->getLHS()));
        auto *R = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(B->getRHS()));
        bool LHSIsParam = L && !L->getWith() && L->getDecl() == Param;
        bool RHSIsParam = R && !R->getWith() && R->getDecl() == Param;
        return (LHSIsParam || checkExprNoRef(B->getLHS())) &&
               (RHSIsParam || checkExprNoRef(B->getRHS()));
      }
      return !B->getOperator() && checkExprNoRef(B->getLHS()) &&
             checkExprNoRef(B->getRHS());
    }
    if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
      if (I->getProperty())
        return false;
      auto *Base = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(I->getBase()));
      bool BaseIsParam = Base && !Base->getWith() && Base->getDecl() == Param;
      return (BaseIsParam || checkExprNoRef(I->getBase())) &&
             checkExprNoRef(I->getIndex());
    }
    if (auto *Sl = llvm::dyn_cast<SliceExpr>(E)) {
      auto *Base = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(Sl->getBase()));
      bool BaseIsParam = Base && !Base->getWith() && Base->getDecl() == Param;
      return (BaseIsParam || checkExprNoRef(Sl->getBase())) &&
             checkExprNoRef(Sl->getLo()) && checkExprNoRef(Sl->getHi());
    }
    if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
      Decl *M = F->getMember();
      if (!F->getConstRef() && !llvm::isa_and_nonnull<FieldDecl>(M))
        return false;
      return checkExprNoRef(F->getBase());
    }
    if (auto *S = llvm::dyn_cast<SetCtorExpr>(E)) {
      for (const SetElement &El : S->getElements())
        if (!checkExprNoRef(El.Lo) || !checkExprNoRef(El.Hi))
          return false;
      return true;
    }
    if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
      for (CaseArm *A : C->getArms())
        if (!checkExprNoRef(A->getValue()))
          return false;
      return checkExprNoRef(C->getSelector()) &&
             (!C->getElseValue() || checkExprNoRef(C->getElseValue()));
    }
    if (auto *C = llvm::dyn_cast<CondExpr>(E))
      return checkExprNoRef(C->getCond()) && checkExprNoRef(C->getThen()) &&
             checkExprNoRef(C->getElse());
    if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
      if (C->isVarCast() || C->isMethodCast() || C->getCalleeValue() ||
          C->getWith())
        return false;
      if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl());
          BD && BD->getBuiltinKind() == BuiltinKind::Length &&
          C->getArgs().size() == 1) {
        auto *Arg = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(C->getArgs()[0]));
        if (Arg && !Arg->getWith() && Arg->getDecl() == Param)
          return true;
      }
      for (Expr *A : C->getArgs())
        if (!checkExprNoRef(A))
          return false;
      return true;
    }
    return false;
  }

  bool checkStmt(Stmt *S) const {
    if (!S || llvm::isa<EmptyStmt>(S))
      return true;
    if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
      for (Stmt *X : C->getBody())
        if (!checkStmt(X))
          return false;
      return true;
    }
    if (auto *A = llvm::dyn_cast<AssignStmt>(S))
      return checkExprNoRef(A->getTarget()) && checkExprNoRef(A->getValue());
    if (auto *I = llvm::dyn_cast<IfStmt>(S))
      return checkExprNoRef(I->getCond()) && checkStmt(I->getThen()) &&
             checkStmt(I->getElse());
    if (auto *W = llvm::dyn_cast<WhileStmt>(S))
      return checkExprNoRef(W->getCond()) && checkStmt(W->getBody());
    if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
      if (!checkExprNoRef(Rp->getCond()))
        return false;
      for (Stmt *X : Rp->getBody())
        if (!checkStmt(X))
          return false;
      return true;
    }
    if (auto *F = llvm::dyn_cast<ForStmt>(S))
      return checkExprNoRef(F->getVar()) && checkExprNoRef(F->getInit()) &&
             checkExprNoRef(F->getFinal()) && checkStmt(F->getBody());
    if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
      if (C->getLowered())
        return checkStmt(C->getLowered());
      if (!checkExprNoRef(C->getSelector()))
        return false;
      for (CaseArm *A : C->getArms()) {
        for (CaseLabel *L : A->getLabels())
          if (!checkExprNoRef(L->Lo) || !checkExprNoRef(L->Hi))
            return false;
        if (!checkStmt(A->getBody()))
          return false;
      }
      for (Stmt *X : C->getElseBody())
        if (!checkStmt(X))
          return false;
      return true;
    }
    if (auto *V = llvm::dyn_cast<VarDeclStmt>(S)) {
      if (V->getInitAssign())
        return checkStmt(V->getInitAssign());
      return checkExprNoRef(V->getInit());
    }
    if (auto *P = llvm::dyn_cast<ProcCallStmt>(S)) {
      if (P->getCalleeValue())
        return false;
      if (P->getWith() && !checkExprNoRef(P->getWith()->Record))
        return false;
      for (Expr *A : P->getArgs())
        if (!checkExprNoRef(A))
          return false;
      return true;
    }
    if (auto *E = llvm::dyn_cast<ExprStmt>(S))
      return checkExprNoRef(E->getExpr());
    return false;
  }
};

class SliceLocalCheck {
  CodeGenModule &CGM;
  const VarSet &Written;
  VarSet OwnDecls;

public:
  VarSet Candidates;
  VarSet Bad;
  VarSet NeedsPureCaller;
  bool HasImpureCall = false;

  SliceLocalCheck(CodeGenModule &CGM, RoutineDecl *R, const VarSet &Written,
                  llvm::ArrayRef<VarDecl *> Cands)
      : CGM(CGM), Written(Written) {
    for (VarDecl *P : R->getParams())
      OwnDecls.insert(P);
    for (Decl *D : R->getBody()->getDecls())
      if (auto *V = llvm::dyn_cast<VarDecl>(D))
        OwnDecls.insert(V);
    for (VarDecl *C : Cands)
      Candidates.insert(C);
  }

  bool isReadOnlyQueryBuiltin(BuiltinKind K) const {
    switch (K) {
    case BuiltinKind::Length:
    case BuiltinKind::Copy:
    case BuiltinKind::Pos:
    case BuiltinKind::Concat:
    case BuiltinKind::Ord:
    case BuiltinKind::Chr:
    case BuiltinKind::High:
    case BuiltinKind::Low:
    case BuiltinKind::SizeOf:
    case BuiltinKind::OffsetOf:
    case BuiltinKind::Assigned:
    case BuiltinKind::Succ:
    case BuiltinKind::Pred:
    case BuiltinKind::Abs:
    case BuiltinKind::Sqr:
    case BuiltinKind::Odd:
    case BuiltinKind::UpCase:
      return true;
    default:
      return false;
    }
  }

  void collectWrittenVars(Expr *E, VarSet &Out) const {
    if (!E)
      return;
    if (auto *P = llvm::dyn_cast<ParenExpr>(E)) {
      collectWrittenVars(P->getInner(), Out);
      return;
    }
    if (auto *U = llvm::dyn_cast<UnaryExpr>(E)) {
      collectWrittenVars(U->getOperand(), Out);
      return;
    }
    if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
      collectWrittenVars(B->getLHS(), Out);
      collectWrittenVars(B->getRHS(), Out);
      return;
    }
    if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
      collectWrittenVars(I->getBase(), Out);
      collectWrittenVars(I->getIndex(), Out);
      return;
    }
    if (auto *Sl = llvm::dyn_cast<SliceExpr>(E)) {
      collectWrittenVars(Sl->getBase(), Out);
      collectWrittenVars(Sl->getLo(), Out);
      collectWrittenVars(Sl->getHi(), Out);
      return;
    }
    if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
      collectWrittenVars(F->getBase(), Out);
      return;
    }
    if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
      collectWrittenVars(C->getSelector(), Out);
      for (CaseArm *A : C->getArms())
        collectWrittenVars(A->getValue(), Out);
      collectWrittenVars(C->getElseValue(), Out);
      return;
    }
    if (auto *C = llvm::dyn_cast<CondExpr>(E)) {
      collectWrittenVars(C->getCond(), Out);
      collectWrittenVars(C->getThen(), Out);
      collectWrittenVars(C->getElse(), Out);
      return;
    }
    if (auto *WC = llvm::dyn_cast<WithCopyExpr>(E)) {
      collectWrittenVars(WC->getBase(), Out);
      for (AggregateElement *El : WC->getElements())
        collectWrittenVars(El->Value, Out);
      return;
    }
    if (auto *S = llvm::dyn_cast<SetCtorExpr>(E)) {
      for (const SetElement &El : S->getElements()) {
        collectWrittenVars(El.Lo, Out);
        collectWrittenVars(El.Hi, Out);
      }
      return;
    }
    if (auto *A = llvm::dyn_cast<AddrOfExpr>(E)) {
      PinAnalysis::usedBy(A->getOperand(), Out);
      return;
    }
    if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
      if (C->getWith())
        collectWrittenVars(C->getWith()->Record, Out);
      if (C->getCalleeValue())
        collectWrittenVars(C->getCalleeValue(), Out);
      auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl());
      auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(C->getDecl());
      bool SafeBuiltin = !C->isVarCast() && !C->isMethodCast() &&
                         !C->getCalleeValue() && !C->getWith() && BD &&
                         isReadOnlyQueryBuiltin(BD->getBuiltinKind());
      for (size_t I = 0; I < C->getArgs().size(); ++I) {
        Expr *Arg = C->getArgs()[I];
        collectWrittenVars(Arg, Out);
        if (SafeBuiltin)
          continue;
        if (RD && !C->isVarCast() && !C->isMethodCast() && !C->getCalleeValue() &&
            !C->getWith()) {
          if (I < RD->getParams().size() &&
              (RD->getParams()[I]->isVarParam() || RD->getParams()[I]->isOutParam()))
            PinAnalysis::usedBy(Arg, Out);
          continue;
        }
        PinAnalysis::usedBy(Arg, Out);
      }
    }
  }

  void collectWrittenVarsStmt(Stmt *S, VarSet &Out) const {
    if (!S || llvm::isa<EmptyStmt>(S))
      return;
    if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
      for (Stmt *X : C->getBody())
        collectWrittenVarsStmt(X, Out);
      return;
    }
    if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
      PinAnalysis::usedBy(A->getTarget(), Out);
      collectWrittenVars(A->getValue(), Out);
      return;
    }
    if (auto *I = llvm::dyn_cast<IfStmt>(S)) {
      collectWrittenVars(I->getCond(), Out);
      collectWrittenVarsStmt(I->getThen(), Out);
      collectWrittenVarsStmt(I->getElse(), Out);
      return;
    }
    if (auto *W = llvm::dyn_cast<WhileStmt>(S)) {
      collectWrittenVars(W->getCond(), Out);
      collectWrittenVarsStmt(W->getBody(), Out);
      return;
    }
    if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
      for (Stmt *X : Rp->getBody())
        collectWrittenVarsStmt(X, Out);
      collectWrittenVars(Rp->getCond(), Out);
      return;
    }
    if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
      PinAnalysis::usedBy(F->getVar(), Out);
      collectWrittenVars(F->getInit(), Out);
      collectWrittenVars(F->getFinal(), Out);
      collectWrittenVarsStmt(F->getBody(), Out);
      return;
    }
    if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
      if (C->getLowered()) {
        collectWrittenVarsStmt(C->getLowered(), Out);
        return;
      }
      collectWrittenVars(C->getSelector(), Out);
      for (CaseArm *A : C->getArms()) {
        for (CaseLabel *L : A->getLabels()) {
          collectWrittenVars(L->Lo, Out);
          collectWrittenVars(L->Hi, Out);
        }
        collectWrittenVarsStmt(A->getBody(), Out);
      }
      for (Stmt *X : C->getElseBody())
        collectWrittenVarsStmt(X, Out);
      return;
    }
    if (auto *V = llvm::dyn_cast<VarDeclStmt>(S)) {
      if (V->getInitAssign())
        collectWrittenVarsStmt(V->getInitAssign(), Out);
      else
        collectWrittenVars(V->getInit(), Out);
      return;
    }
    if (auto *P = llvm::dyn_cast<ProcCallStmt>(S)) {
      if (P->getWith())
        collectWrittenVars(P->getWith()->Record, Out);
      if (P->getCalleeValue())
        collectWrittenVars(P->getCalleeValue(), Out);
      auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(P->getDecl());
      auto *RD = llvm::dyn_cast_or_null<RoutineDecl>(P->getDecl());
      for (size_t I = 0; I < P->getArgs().size(); ++I) {
        Expr *Arg = P->getArgs()[I];
        collectWrittenVars(Arg, Out);
        if (BD && isReadOnlyQueryBuiltin(BD->getBuiltinKind()))
          continue;
        if (RD && !P->getCalleeValue() && !P->getWith()) {
          if (I < RD->getParams().size() &&
              (RD->getParams()[I]->isVarParam() || RD->getParams()[I]->isOutParam()))
            PinAnalysis::usedBy(Arg, Out);
          continue;
        }
        PinAnalysis::usedBy(Arg, Out);
      }
      return;
    }
    if (auto *E = llvm::dyn_cast<ExprStmt>(S)) {
      collectWrittenVars(E->getExpr(), Out);
      return;
    }
    Out.insert(OwnDecls.begin(), OwnDecls.end());
  }

  bool isImmutableCopySource(Expr *E, VarDecl *Target,
                             bool &UsedConstParam) const {
    auto *N = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(E));
    if (!N || N->getWith())
      return false;
    auto *Src = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
    if (!Src || Src == Target || !OwnDecls.count(Src) || Written.count(Src) ||
        Src->isCaptured() || Src->isAliased() || Src->isTypedConst() ||
        Src->getAbsolute() || Src->isVarParam() || Src->isOutParam() ||
        !Src->getType()->isAnsiString())
      return false;
    UsedConstParam = Src->isConstParam();
    return true;
  }

  void markExprBad(Expr *E) {
    VarSet U;
    PinAnalysis::usedBy(E, U);
    for (VarDecl *V : U)
      if (Candidates.count(V))
        Bad.insert(V);
  }

  bool walkExpr(Expr *E) {
    if (!E)
      return true;
    if (E->getConversion()) {
      markExprBad(E);
      return true;
    }
    if (llvm::isa<IntegerLiteralExpr>(E) || llvm::isa<RealLiteralExpr>(E) ||
        llvm::isa<StringLiteralExpr>(E) || llvm::isa<NilExpr>(E))
      return true;
    if (auto *P = llvm::dyn_cast<ParenExpr>(E))
      return walkExpr(P->getInner());
    if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
      if (auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
          V && Candidates.count(V))
        Bad.insert(V); // bare read outside an allowed slice consumer
      return true;
    }
    if (auto *U = llvm::dyn_cast<UnaryExpr>(E)) {
      if (U->getOperator())
        HasImpureCall = true;
      return walkExpr(U->getOperand());
    }
    if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
      if (B->getOperator()) {
        HasImpureCall = true;
        markExprBad(E);
        return true;
      }
      if (isAnsiSliceCompareExpr(B)) {
        auto *L = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(B->getLHS()));
        auto *Rhs = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(B->getRHS()));
        bool LIsCand = L && !L->getWith() &&
                       llvm::isa_and_nonnull<VarDecl>(L->getDecl()) &&
                       Candidates.count(llvm::cast<VarDecl>(L->getDecl()));
        bool RIsCand = Rhs && !Rhs->getWith() &&
                       llvm::isa_and_nonnull<VarDecl>(Rhs->getDecl()) &&
                       Candidates.count(llvm::cast<VarDecl>(Rhs->getDecl()));
        return (LIsCand || walkExpr(B->getLHS())) &&
               (RIsCand || walkExpr(B->getRHS()));
      }
      return walkExpr(B->getLHS()) && walkExpr(B->getRHS());
    }
    if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
      if (I->getProperty()) {
        HasImpureCall = true;
        markExprBad(E);
        return true;
      }
      auto *Base = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(I->getBase()));
      bool BaseIsCand = Base && !Base->getWith() &&
                          llvm::isa_and_nonnull<VarDecl>(Base->getDecl()) &&
                          Candidates.count(llvm::cast<VarDecl>(Base->getDecl()));
      return (BaseIsCand || walkExpr(I->getBase())) && walkExpr(I->getIndex());
    }
    if (auto *Sl = llvm::dyn_cast<SliceExpr>(E)) {
      auto *Base = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(Sl->getBase()));
      bool BaseIsCand = Base && !Base->getWith() &&
                          llvm::isa_and_nonnull<VarDecl>(Base->getDecl()) &&
                          Candidates.count(llvm::cast<VarDecl>(Base->getDecl()));
      return (BaseIsCand || walkExpr(Sl->getBase())) &&
             walkExpr(Sl->getLo()) && walkExpr(Sl->getHi());
    }
    if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
      return walkExpr(F->getBase());
    }
    if (auto *S = llvm::dyn_cast<SetCtorExpr>(E)) {
      for (const SetElement &El : S->getElements())
        if (!walkExpr(El.Lo) || !walkExpr(El.Hi))
          return false;
      return true;
    }
    if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
      for (CaseArm *A : C->getArms())
        if (!walkExpr(A->getValue()))
          return false;
      return walkExpr(C->getSelector()) &&
             (!C->getElseValue() || walkExpr(C->getElseValue()));
    }
    if (auto *C = llvm::dyn_cast<CondExpr>(E))
      return walkExpr(C->getCond()) && walkExpr(C->getThen()) &&
             walkExpr(C->getElse());
    if (auto *A = llvm::dyn_cast<AddrOfExpr>(E)) {
      markExprBad(A);
      return true;
    }
    if (auto *C = llvm::dyn_cast<CallExpr>(E))
      return walkCallArgs(C->getDecl(), C->getArgs(), C->getWith(),
                          C->getCalleeValue(),
                          C->isVarCast() || C->isMethodCast());
    return false;
  }

  bool walkCallArgs(Decl *D, llvm::ArrayRef<Expr *> Args, WithContext *With,
                    Expr *CalleeVal, bool IsCast) {
    if (With)
      HasImpureCall = true;
    if (CalleeVal)
      HasImpureCall = true;
    if (With && !walkExpr(With->Record))
      return false;
    if (CalleeVal && !walkExpr(CalleeVal))
      return false;
    if (IsCast) {
      for (Expr *A : Args)
        if (!walkExpr(A))
          return false;
      return true;
    }
    if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(D)) {
      if (BD->getBuiltinKind() == BuiltinKind::Length && Args.size() == 1) {
        auto *Arg = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(Args[0]));
        if (Arg && !Arg->getWith() &&
            llvm::isa_and_nonnull<VarDecl>(Arg->getDecl()) &&
            Candidates.count(llvm::cast<VarDecl>(Arg->getDecl())))
          return true;
      }
      for (Expr *A : Args)
        if (!walkExpr(A))
          return false;
      return true;
    }
    auto *Callee = llvm::dyn_cast_or_null<RoutineDecl>(D);
    bool PureCallee = Callee && !With && !CalleeVal &&
                      CodeGenModule::routineWritesOnlyLocals(Callee);
    if (!PureCallee)
      HasImpureCall = true;
    for (size_t I = 0; I < Args.size(); ++I) {
      Expr *A = Args[I];
      auto *ArgRef = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(A));
      if (ArgRef && !ArgRef->getWith() &&
          llvm::isa_and_nonnull<VarDecl>(ArgRef->getDecl())) {
        auto *V = llvm::cast<VarDecl>(ArgRef->getDecl());
        if (Candidates.count(V)) {
          if (PureCallee && Callee && !Callee->isMethod() &&
              !Callee->isStatic() && !Callee->isExternal() &&
              I < Callee->getParams().size() &&
              CGM.isSliceSafeParam(Callee, Callee->getParams()[I]))
            continue;
          Bad.insert(V);
          continue;
        }
      }
      if (!walkExpr(A))
        return false;
    }
    return true;
  }

  bool walkStmt(Stmt *S) {
    if (!S || llvm::isa<EmptyStmt>(S))
      return true;
    if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
      for (Stmt *X : C->getBody())
        if (!walkStmt(X))
          return false;
      return true;
    }
    if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
      auto *TN = llvm::dyn_cast_or_null<NameRefExpr>(unwrapParens(A->getTarget()));
      auto *TV = (TN && !TN->getWith()) ? llvm::dyn_cast_or_null<VarDecl>(TN->getDecl())
                                        : nullptr;
      if (TV && Candidates.count(TV)) {
        auto *CopyCall = llvm::dyn_cast_or_null<CallExpr>(unwrapParens(A->getValue()));
        auto *BD = CopyCall
                       ? llvm::dyn_cast_or_null<BuiltinDecl>(CopyCall->getDecl())
                       : nullptr;
        bool ConstSrc = false;
        if (!A->isCompound() && CopyCall && !CopyCall->isVarCast() &&
            !CopyCall->isMethodCast() && !CopyCall->getCalleeValue() &&
            !CopyCall->getWith() && BD &&
            BD->getBuiltinKind() == BuiltinKind::Copy &&
            CopyCall->getArgs().size() == 3 &&
            CopyCall->getArgs()[0]->getType()->isAnsiString() &&
            isImmutableCopySource(CopyCall->getArgs()[0], TV, ConstSrc)) {
          if (ConstSrc)
            NeedsPureCaller.insert(TV);
          return walkExpr(CopyCall->getArgs()[1]) &&
                 walkExpr(CopyCall->getArgs()[2]);
        }
        Bad.insert(TV);
        return walkExpr(A->getValue());
      }
      markExprBad(A->getTarget());
      return walkExpr(A->getValue());
    }
    if (auto *I = llvm::dyn_cast<IfStmt>(S))
      return walkExpr(I->getCond()) && walkStmt(I->getThen()) &&
             walkStmt(I->getElse());
    if (auto *W = llvm::dyn_cast<WhileStmt>(S))
      return walkExpr(W->getCond()) && walkStmt(W->getBody());
    if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
      if (!walkExpr(Rp->getCond()))
        return false;
      for (Stmt *X : Rp->getBody())
        if (!walkStmt(X))
          return false;
      return true;
    }
    if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
      markExprBad(F->getVar());
      return walkExpr(F->getInit()) && walkExpr(F->getFinal()) &&
             walkStmt(F->getBody());
    }
    if (auto *C = llvm::dyn_cast<CaseStmt>(S)) {
      if (C->getLowered())
        return walkStmt(C->getLowered());
      if (!walkExpr(C->getSelector()))
        return false;
      for (CaseArm *A : C->getArms()) {
        for (CaseLabel *L : A->getLabels())
          if (!walkExpr(L->Lo) || !walkExpr(L->Hi))
            return false;
        if (!walkStmt(A->getBody()))
          return false;
      }
      for (Stmt *X : C->getElseBody())
        if (!walkStmt(X))
          return false;
      return true;
    }
    if (auto *V = llvm::dyn_cast<VarDeclStmt>(S)) {
      if (V->getInitAssign())
        return walkStmt(V->getInitAssign());
      return walkExpr(V->getInit());
    }
    if (auto *P = llvm::dyn_cast<ProcCallStmt>(S))
      return walkCallArgs(P->getDecl(), P->getArgs(), P->getWith(),
                          P->getCalleeValue(), false);
    if (auto *E = llvm::dyn_cast<ExprStmt>(S))
      return walkExpr(E->getExpr());
    return false;
  }
};
} // namespace

bool CodeGenModule::routineWritesOnlyLocals(RoutineDecl *R) {
  if (!R || !R->getBody() || !R->getBody()->getBody() || R->isExternal() ||
      R->isAsync() || R->isIterator() || R->hasTry() ||
      hasNonLocalLabels(*R->getBody()))
    return false;
  for (Decl *D : R->getBody()->getDecls()) {
    if (auto *N = llvm::dyn_cast<RoutineDecl>(D); N && !N->isExternal())
      return false;
    if (auto *V = llvm::dyn_cast<VarDecl>(D); V && V->isOwned())
      return false;
  }
  return BorrowCheck(R).safeStmt(R->getBody()->getBody());
}

/// True if R has at least one plain ansistring value parameter and its body
/// only reads its parameters and writes R's own local variables / Result
/// without user calls or external mutations (so caller references stay alive
/// and prologue addref + epilogue release on those value parameters can be
/// skipped).
bool CodeGenModule::canBorrowAnsiParams(RoutineDecl *R) {
  if (!R)
    return false;
  bool HasBorrowedVal = false;
  for (VarDecl *P : R->getParams())
    if (!P->isConstParam() && !P->isVarParam() && !P->isOutParam() &&
        !P->isCaptured() &&
        (P->getType()->isAnsiString() || P->getType()->isDynArray()))
      HasBorrowedVal = true;
  return HasBorrowedVal && routineWritesOnlyLocals(R);
}

bool CodeGenModule::isSliceSafeParam(RoutineDecl *R, VarDecl *P) {
  if (!R || !P || R->isExternal() || !R->getBody() || !R->getBody()->getBody() ||
      R->isAsync() || R->isIterator() || R->hasTry() ||
      hasNonLocalLabels(*R->getBody()) || R->isMethod() || R->hasStaticLink() ||
      R->hasHeapFrame() || R->getParams().size() > 32)
    return false;
  if (!P->isConstParam() || isByRef(P) || !P->getType()->isAnsiString() ||
      P->isCaptured() || P->isAliased() || P->getDefault())
    return false;
  SliceParamCheck Check(P);
  for (VarDecl *Param : R->getParams())
    if (!Check.checkExprNoRef(Param->getDefault()))
      return false;
  return Check.checkStmt(R->getBody()->getBody());
}

llvm::SmallVector<VarDecl *, 4> CodeGenModule::findSliceLocals(RoutineDecl *R) {
  llvm::SmallVector<VarDecl *, 4> Result;
  if (!R || R->isExternal() || !R->getBody() || !R->getBody()->getBody() ||
      R->isAsync() || R->isIterator() || R->hasTry() ||
      hasNonLocalLabels(*R->getBody()) || R->hasHeapFrame())
    return Result;
  llvm::SmallVector<VarDecl *, 4> Cands;
  VarDecl *ResVar = R->isFunction() ? R->getResultVar() : nullptr;
  for (Decl *D : R->getBody()->getDecls())
    if (auto *V = llvm::dyn_cast<VarDecl>(D);
        V && V != ResVar && !V->isTypedConst() && !V->getAbsolute() &&
        !V->isInitializedVar() && !V->isInline() && !V->isCaptured() &&
        !V->isAliased() && !V->isOwned() && V->getType()->isAnsiString())
      Cands.push_back(V);
  if (Cands.empty())
    return Result;
  VarSet Written;
  SliceLocalCheck Check(*this, R, Written, Cands);
  Check.collectWrittenVarsStmt(R->getBody()->getBody(), Written);
  if (!Check.walkStmt(R->getBody()->getBody()))
    return Result;
  for (VarDecl *C : Cands)
    if (!Check.Bad.count(C) &&
        (!Check.HasImpureCall || !Check.NeedsPureCaller.count(C)))
      Result.push_back(C);
  return Result;
}



/// G1b: what the routine R may change of the owners a hold is for (bit 1 a
/// string, bit 2 a dynamic array, bit 4 anything else): see OwnerEffects.
unsigned CodeGenModule::ownerEffects(RoutineDecl *R) {
  if (!R)
    return 7;
  auto It = OwnerEffectsMemo.find(R);
  if (It != OwnerEffectsMemo.end())
    return It->second;
  OwnerEffectsMemo[R] = 7;
  unsigned M = OwnerEffects(R, OwnerEffectsMemo).body();
  OwnerEffectsMemo[R] = M;
  return M;
}

/// The owner effects of R for a unit's .p3i (see Driver.cpp): what
/// CodeGenModule::ownerEffects will say of it, without a code generator.
unsigned p3::unitOwnerEffects(RoutineDecl *R) {
  llvm::DenseMap<RoutineDecl *, unsigned> Memo;
  return OwnerEffects(R, Memo).body();
}

