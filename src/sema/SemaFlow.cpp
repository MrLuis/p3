// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- SemaFlow.cpp - Semantic analysis -------------------------------------===//

#include "Checker.h"

using namespace p3;
using namespace p3::detail;


/// E, if it is an owned variable (in parentheses or not).
VarDecl *Checker::ownedVarOf(Expr *E){
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  auto *N = llvm::dyn_cast<NameRefExpr>(E);
  auto *V = N ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl()) : nullptr;
  // (an autofree variable is not followed: no move, no escape)
  return V && V->isOwned() && !V->isAutoFree() ? V : nullptr;
}


/// `borrowed P: T` and `const scope F: reference to ...`: what a
/// parameter may be.
void Checker::checkBorrowedDecl(VarDecl *P){
  if (!P->isBorrowed())
    return;
  Type *T = P->getType();
  if (!T || T->isError())
    return;
  const Identifier &Id = P->getName();
  if (P->isScoped()) {
    auto *RT = llvm::dyn_cast<RoutineType>(T);
    if (!RT || !RT->isReference() || !P->isConstParam()) {
      Diags.error(Id.Loc,
                  "'scope' applies to a 'const' parameter of a 'reference to' "
                  "type, not '" + Id.Spelling + "' of type " + quoted(T),
                  {Id.getRange()});
      return;
    }
    return;
  }
  if (P->isVarParam()) {
    Diags.error(Id.Loc,
                "'borrowed' applies to a value or 'const' parameter, not to "
                "the 'var' parameter '" + Id.Spelling + "'",
                {Id.getRange()});
    return;
  }
  if (!T->isClass() && !T->isInterface() && !T->isPointer() && !T->isSpan() &&
      !T->isDynArray() && !T->isClosureType())
    Diags.error(Id.Loc,
                "'borrowed' applies to a reference (a class, interface, "
                "pointer, span, dynamic array or closure), not to '" +
                    Id.Spelling + "' of type " + quoted(T),
                {Id.getRange()});
}


/// E, if it is a borrowed parameter (in parentheses or not).
VarDecl *Checker::borrowedParamOf(Expr *E){
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  auto *N = llvm::dyn_cast<NameRefExpr>(E);
  auto *V = N && !N->getWith()
                ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl())
                : nullptr;
  return V && V->isParam() && V->isBorrowed() ? V : nullptr;
}


void Checker::diagBorrowedEscape(VarDecl *BV, Expr *E, const char *Why){
  Diags.error(E->getBeginLoc(),
              std::string(BV->isScoped() ? "scope" : "borrowed") +
                  " parameter '" + BV->getName().Spelling.str() +
                  "' can only be used during the call, so it cannot be " +
                  Why,
              {E->getRange()});
}


namespace {
/// A local variable that can hold on to a reference.
bool holdsReference(VarDecl *V) {
  Type *T = V ? V->getType() : nullptr;
  return T && (T->isClass() || T->isInterface() || T->isPointer() ||
               T->isSpan() || T->isDynArray() || T->isClosureType());
}
} // namespace


const RoutineDecl *Checker::borrowRoot() const{
  const RoutineDecl *R = CurRoutine;
  while (R && R->getParent())
    R = R->getParent();
  return R;
}


void Checker::borrowSources(Expr *E, llvm::SmallVectorImpl<VarDecl *> &Out){
  if (!E)
    return;
  if (auto *P = llvm::dyn_cast<ParenExpr>(E))
    return borrowSources(P->getInner(), Out);
  if (auto *C = llvm::dyn_cast<CondExpr>(E)) {
    borrowSources(C->getThen(), Out);
    return borrowSources(C->getElse(), Out);
  }
  if (auto *C = llvm::dyn_cast<CaseExpr>(E)) {
    for (CaseArm *A : C->getArms())
      borrowSources(A->getValue(), Out);
    return borrowSources(C->getElseValue(), Out);
  }
  if (auto *C = llvm::dyn_cast<CoalesceExpr>(E)) {
    borrowSources(C->getLeft(), Out);
    return borrowSources(C->getRight(), Out);
  }
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
    if (B->getOp() == BinaryOp::As)
      borrowSources(B->getLHS(), Out);
    return;
  }
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) { // a typecast, T(x)
    if (llvm::isa_and_nonnull<TypeDecl>(C->getDecl()) &&
        C->getArgs().size() == 1 && C->getType() &&
        (C->getType()->isClass() || C->getType()->isInterface() ||
         C->getType()->isPointer() || C->getType()->isDynArray()))
      borrowSources(C->getArgs()[0], Out);
    return;
  }
  auto *N = llvm::dyn_cast<NameRefExpr>(E);
  auto *V = N && !N->getWith()
                ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl())
                : nullptr;
  if (!V)
    return;
  if (V->isParam() ? V->isBorrowed()
                   : V->getOwner() && V->getVarKind() == VarDecl::Variable &&
                         !V->isTypedConst() && !V->isClassVar() &&
                         holdsReference(V))
    Out.push_back(V);
}


void Checker::noteBorrowedValue(Expr *E, VarDecl *Into, const char *Why){
  llvm::SmallVector<VarDecl *, 2> Sources;
  borrowSources(E, Sources);
  for (VarDecl *V : Sources) {
    if (Into) {
      BorrowFlows[borrowRoot()].Edges.push_back({Into, V});
    } else if (V->isParam()) {
      diagBorrowedEscape(V, E, Why);
    } else {
      BorrowFlows[borrowRoot()].Uses.push_back(
          {V, E->getBeginLoc(), E->getRange(), Why});
    }
  }
}


void Checker::noteBorrowedCapture(VarDecl *V, SourceLocation Loc,
                                  SourceRange Range){
  if (V && !V->isParam() && V->getOwner() &&
      V->getVarKind() == VarDecl::Variable && holdsReference(V))
    BorrowFlows[borrowRoot()].Uses.push_back(
        {V, Loc, Range, "kept by a closure"});
}


void Checker::checkBorrowFlow(const RoutineDecl *Root){
  auto It = BorrowFlows.find(Root);
  if (It == BorrowFlows.end())
    return;
  // The borrowed parameter that each local holds.
  llvm::DenseMap<VarDecl *, VarDecl *> Holds;
  for (bool Changed = true; Changed;) {
    Changed = false;
    for (const BorrowEdge &Edge : It->second.Edges) {
      VarDecl *From = Edge.From->isParam() ? Edge.From : Holds.lookup(Edge.From);
      if (From && Holds.try_emplace(Edge.To, From).second)
        Changed = true;
    }
  }
  for (const BorrowUse &U : It->second.Uses)
    if (VarDecl *P = Holds.lookup(U.Var))
      Diags.error(U.Loc,
                  "'" + U.Var->getName().Spelling.str() + "' holds " +
                      (P->isScoped() ? "scope" : "borrowed") + " parameter '" +
                      P->getName().Spelling.str() +
                      "', which can only be used during the call, so it "
                      "cannot be " +
                      U.Why,
                  {U.Range});
  BorrowFlows.erase(It);
}


void Checker::checkSameBorrowing(RoutineDecl *Declared, RoutineDecl *Impl,
                                 const Identifier &At){
  auto A = Declared->getParams(), B = Impl->getParams();
  if (Impl->hasParamList() && viewsMask(Declared) != viewsMask(Impl)) {
    Diags.error(At.Loc,
                "'views' of '" + At.Spelling.str() +
                    "' must be as in the declaration",
                {At.getRange()});
    noteDeclaredHere(Declared);
    return;
  }
  for (size_t I = 0; I < A.size() && I < B.size(); ++I)
    if (A[I]->isBorrowed() != B[I]->isBorrowed() ||
        A[I]->isScoped() != B[I]->isScoped()) {
      Diags.error(At.Loc,
                  "'borrowed' and 'scope' of parameter '" +
                      B[I]->getName().Spelling.str() +
                      "' must be as in the declaration of '" +
                      At.Spelling.str() + "'",
                  {At.getRange()});
      noteDeclaredHere(Declared);
      return;
    }
}


void Checker::checkKeepsBorrowing(RoutineDecl *Base, RoutineDecl *R,
                                  SourceLocation Loc, SourceRange Range,
                                  llvm::StringRef From){
  auto A = Base->getParams(), B = R->getParams();
  if (viewsMask(R) & ~viewsMask(Base)) {
    Diags.error(Loc,
                "the result of '" + R->getName().Spelling.str() +
                    "' may view only what 'views' of " + From.str() +
                    " lists",
                {Range});
    noteDeclaredHere(Base);
    return;
  }
  for (size_t I = 0; I < A.size() && I < B.size(); ++I) {
    const char *Need = A[I]->isScoped() && !B[I]->isScoped() ? "scope"
                       : A[I]->isBorrowed() && !B[I]->isBorrowed() ? "borrowed"
                                                                   : nullptr;
    if (!Need)
      continue;
    Diags.error(Loc,
                "parameter '" + B[I]->getName().Spelling.str() + "' of '" +
                    R->getName().Spelling.str() + "' must be '" + Need +
                    "', as in " + From.str(),
                {Range});
    noteDeclaredHere(Base);
    return;
  }
}


VarDecl *Checker::droppedBorrowing(llvm::ArrayRef<VarDecl *> T,
                                   llvm::ArrayRef<VarDecl *> V,
                                   const char *&Need){
  for (size_t I = 0; I < T.size() && I < V.size(); ++I) {
    if (T[I]->isScoped() && !V[I]->isScoped()) {
      Need = "scope";
      return V[I];
    }
    if (T[I]->isBorrowed() && !V[I]->isBorrowed()) {
      Need = "borrowed";
      return V[I];
    }
    auto *TR = llvm::dyn_cast_or_null<RoutineType>(T[I]->getType());
    auto *VR = llvm::dyn_cast_or_null<RoutineType>(V[I]->getType());
    if (TR && VR)
      if (VarDecl *P =
              droppedBorrowing(VR->getParams(), TR->getParams(), Need))
        return P;
  }
  return nullptr;
}


bool Checker::diagDroppedBorrowing(SourceLocation Loc, SourceRange Range,
                                   Type *Target,
                                   llvm::ArrayRef<VarDecl *> V, Type *VResult){
  auto *TR = llvm::dyn_cast_or_null<RoutineType>(Target);
  if (!TR || !congruent(TR->getParams(), TR->getResult(), V, VResult))
    return false;
  const char *Need = nullptr;
  VarDecl *P = droppedBorrowing(TR->getParams(), V, Need);
  if (!P)
    return false;
  Diags.error(Loc,
              "parameter '" + P->getName().Spelling.str() + "' must be '" +
                  Need + "', as in " + quoted(Target),
              {Range});
  return true;
}


bool Checker::diagDroppedBorrowing(SourceLocation Loc, SourceRange Range,
                                   Type *Target, Type *Value){
  auto *TR = llvm::dyn_cast_or_null<RoutineType>(Target);
  auto *VR = llvm::dyn_cast_or_null<RoutineType>(Value);
  if (!TR || !VR || VR->isCDecl() != TR->isCDecl() ||
      VR->isOfObject() != TR->isOfObject() ||
      VR->isReference() != TR->isReference())
    return false;
  return diagDroppedBorrowing(Loc, Range, Target, VR->getParams(),
                              VR->getResult());
}


Checker::SpanOrigin Checker::joinOrigin(SpanOrigin A, SpanOrigin B){
  SpanOrigin R = B.K > A.K ? B : A;
  R.Srcs = A.Srcs | B.Srcs;
  return R;
}


unsigned long long Checker::viewsMask(const RoutineDecl *R){
  if (!R->hasViewsClause())
    return ~0ull;
  unsigned long long M = 0;
  auto Params = R->getParams();
  for (const Identifier &Id : R->getViewsNames()) {
    if (Id.Name == "self") {
      M |= SelfBit;
      continue;
    }
    for (size_t I = 0; I < Params.size(); ++I)
      if (Params[I]->getName().Name == Id.Name)
        M |= 1ull << std::min<size_t>(I, 62);
  }
  return M;
}


unsigned long long Checker::srcBit(const VarDecl *V) const {
  if (!CurRoutine)
    return 0;
  if (V == CurRoutine->getSelfVar())
    return SelfBit;
  auto Params = CurRoutine->getParams();
  for (size_t I = 0; I < Params.size(); ++I)
    if (Params[I] == V)
      return 1ull << std::min<size_t>(I, 62);
  return 0;
}


void Checker::checkViewsClause(RoutineDecl *R){
  if (!R->hasViewsClause())
    return;
  Type *T = R->getResultType();
  const Identifier &Fn = R->getName();
  if (!T || !T->isSpan()) {
    Diags.error(Fn.Loc,
                "'views' is only for a function that returns a span",
                {Fn.getRange()});
    return;
  }
  for (const Identifier &Id : R->getViewsNames()) {
    if (Id.Name == "self") {
      if (!R->hasSelf())
        Diags.error(Id.Loc, "'Self' is not a parameter of '" +
                                Fn.Spelling.str() + "'",
                    {Id.getRange()});
      continue;
    }
    VarDecl *P = nullptr;
    for (VarDecl *Q : R->getParams())
      if (Q->getName().Name == Id.Name)
        P = Q;
    if (!P)
      Diags.error(Id.Loc, "'" + Id.Spelling.str() +
                              "' is not a parameter of '" +
                              Fn.Spelling.str() + "'",
                  {Id.getRange()});
    else if (!isSpanSource(P))
      Diags.error(Id.Loc,
                  "a span cannot view parameter '" + Id.Spelling.str() +
                      "': it must be a span, an object, or a 'const' or "
                      "'var' string, array or record",
                  {Id.getRange()});
  }
}


/// Can a span returned by a routine view P's storage? A span (a view of
/// what the caller passed), or a const or var parameter that holds the data
/// itself (a string, an array, a record) or an object that does.
bool Checker::isSpanSource(VarDecl *P){
  Type *T = P->getType();
  if (!T || T->isError() || P->isOutParam())
    return false;
  if (T->isSpan() || T->isClass())
    return true;
  if (!P->isVarParam() && !P->isConstParam())
    return false;
  return T->isAnsiString() || T->isShortString() || T->isArray() ||
         T->isDynArray() || T->isOpenArray() || T->isRecord();
}


/// What the storage of E (a span, or what a span views: a string, an
/// array, a record) belongs to.
Checker::SpanOrigin Checker::originOf(Expr *E){
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  SpanOrigin Static, Temp;
  Temp.K = SpanOrigin::Temp;
  auto selfOrigin = [&]() {
    SpanOrigin O;
    if (CurRoutine && CurRoutine->hasSelf() && CurRoutine->getSelfVar()) {
      O.K = SpanOrigin::Param;
      O.D = CurRoutine->getSelfVar();
      O.Srcs = SelfBit;
    }
    return O;
  };
  // The origin of the parameter or variable V used as a name.
  auto ofVar = [&](VarDecl *V) {
    SpanOrigin O;
    Type *T = V->getType();
    if (!T || V->getOwner() != CurRoutine || V->isTypedConst() ||
        V->isClassVar())
      return O; // (a global, or a routine around: no lifetime to follow)
    if (T->isSpan()) {
      if (auto It = SpanVarOrigin.find(V); It != SpanVarOrigin.end())
        return It->second;
      if (V->isParam() && !V->isOutParam())
        O.K = SpanOrigin::Param, O.D = V, O.Srcs = srcBit(V);
      return O;
    }
    if (T->isClass() || T->isClassRef() || T->isPointer())
      return O; // (what it refers to is not the variable's)
    O.D = V;
    if (V->getVarKind() == VarDecl::Result)
      O.K = SpanOrigin::Local;
    else if (V->isParam() && (V->isVarParam() || V->isConstParam()))
      O.K = SpanOrigin::Param, O.Srcs = srcBit(V);
    else
      O.K = SpanOrigin::Local; // (a local, or a parameter passed by value)
    return O;
  };
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
    Decl *D = N->getDecl();
    if (auto *V = llvm::dyn_cast_or_null<VarDecl>(D); V && !N->getWith())
      return ofVar(V);
    if (llvm::isa_and_nonnull<FieldDecl>(D)) // a field of Self
      return selfOrigin();
    return Static;
  }
  if (auto *SL = llvm::dyn_cast<SliceExpr>(E))
    return originOf(SL->getBase());
  if (auto *I = llvm::dyn_cast<IndexExpr>(E)) {
    if (I->getProperty())
      return Temp;
    return originOf(I->getBase());
  }
  if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
    Expr *B = F->getBase();
    if (llvm::isa_and_nonnull<RoutineDecl>(F->getMember())) // a method call
      return F->getType() && F->getType()->isSpan() ? originOf(B) : Temp;
    if (B->getType() && (B->getType()->isClass() || B->getType()->isClassRef())) {
      // The data of an object: as long as the object is, which a
      // parameter or Self refers to.
      Expr *Root = B;
      while (auto *P = llvm::dyn_cast<ParenExpr>(Root))
        Root = P->getInner();
      if (auto *RN = llvm::dyn_cast<NameRefExpr>(Root))
        if (auto *V = llvm::dyn_cast_or_null<VarDecl>(RN->getDecl());
            V && V->isParam() && V->getOwner() == CurRoutine) {
          SpanOrigin O;
          O.K = SpanOrigin::Param;
          O.D = V;
          O.Srcs = srcBit(V);
          return O;
        }
      // A local object that its routine frees (owned): its data ends with
      // the routine.
      if (auto *RN = llvm::dyn_cast<NameRefExpr>(Root))
        if (auto *V = llvm::dyn_cast_or_null<VarDecl>(RN->getDecl());
            V && !V->isParam() && V->getOwner() == CurRoutine && V->isOwned()) {
          SpanOrigin O;
          O.K = SpanOrigin::Local;
          O.D = V;
          return O;
        }
      return Static;
    }
    return originOf(B);
  }
  if (llvm::isa<DerefExpr>(E) || llvm::isa<StringLiteralExpr>(E))
    return Static;
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    auto *R = llvm::dyn_cast_or_null<RoutineDecl>(C->getDecl());
    if (!R || !R->isFunction() || !R->getResultType() ||
        !R->getResultType()->isSpan())
      return Temp;
    // Its span views what its source parameters were given.
    // (a `views` clause: only those)
    unsigned long long Views = viewsMask(R);
    SpanOrigin O = C->getWith() && (Views & SelfBit) ? selfOrigin() : SpanOrigin();
    for (size_t I = 0; I < C->getArgs().size() && I < R->getParams().size(); ++I)
      if (isSpanSource(R->getParams()[I]) &&
          (Views & (1ull << std::min<size_t>(I, 62))))
        O = joinOrigin(O, originOf(C->getArgs()[I]));
    return O;
  }
  if (auto *IC = llvm::dyn_cast<IndirectCallExpr>(E)) {
    auto *F = llvm::dyn_cast<FieldExpr>(IC->getCallee());
    auto *R = F ? llvm::dyn_cast_or_null<RoutineDecl>(F->getMember()) : nullptr;
    if (!R || !R->getResultType() || !R->getResultType()->isSpan())
      return Temp;
    unsigned long long Views = viewsMask(R);
    SpanOrigin O = (Views & SelfBit) ? originOf(F->getBase()) : SpanOrigin();
    for (size_t I = 0; I < IC->getArgs().size() && I < R->getParams().size(); ++I)
      if (isSpanSource(R->getParams()[I]) &&
          (Views & (1ull << std::min<size_t>(I, 62))))
        O = joinOrigin(O, originOf(IC->getArgs()[I]));
    return O;
  }
  Type *T = E->getType();
  if (T && (T->isAnsiString() || T->isDynArray() || T->isArray() ||
            T->isShortString() || T->isRecord()) &&
      !isVariableReference(E))
    return Temp; // (a concatenation, a conversion, a call's result)
  return Static;
}


/// A routine that returns a span needs something to take it from.
void Checker::checkSpanResultDecl(RoutineDecl *R){
  checkViewsClause(R);
  Type *T = R->getResultType();
  if (!T || !T->isSpan())
    return;
  const Identifier &Id = R->getName();
  if (R->isExternal() || R->isLambda() || R->isAsync() || R->isIterator()) {
    Diags.error(Id.Loc,
                "an external, async, iterator or lambda routine cannot "
                "return a span",
                {Id.getRange()});
    return;
  }
  if (R->hasSelf())
    return;
  for (VarDecl *P : R->getParams())
    if (isSpanSource(P))
      return;
  Diags.error(Id.Loc,
              "function '" + Id.Spelling +
                  "' returns a span, so it needs a span parameter, or a "
                  "'const' or 'var' string, array or record parameter, for "
                  "the span to view",
              {Id.getRange()});
}


/// The span Value is stored in Target (null: returned from the routine).
/// A returned span, or one kept by a var parameter, must view what the
/// caller keeps (a parameter's storage); a span kept in a local variable
/// must not view a temporary, which ends with the statement.
void Checker::checkSpanStore(Expr *Value, Expr *Target){
  SpanOrigin O = originOf(Value);
  if (O.K == SpanOrigin::Static)
    return;
  VarDecl *TV = nullptr;
  if (Target) {
    while (auto *P = llvm::dyn_cast<ParenExpr>(Target))
      Target = P->getInner();
    if (auto *TN = llvm::dyn_cast<NameRefExpr>(Target); TN && !TN->getWith())
      TV = llvm::dyn_cast_or_null<VarDecl>(TN->getDecl());
    if (!TV)
      return;
  }
  bool Returned = !TV || TV->getVarKind() == VarDecl::Result;
  // A `views` clause: the result may view only what it lists.
  if (Returned && CurRoutine && CurRoutine->hasViewsClause() &&
      O.K != SpanOrigin::Temp) {
    if (unsigned long long Bad = O.Srcs & ~viewsMask(CurRoutine)) {
      std::string Name = "Self";
      if (!(Bad & SelfBit))
        for (size_t I = 0; I < CurRoutine->getParams().size(); ++I)
          if (Bad & (1ull << std::min<size_t>(I, 62))) {
            Name = CurRoutine->getParams()[I]->getName().Spelling.str();
            break;
          }
      Diags.error(Value->getBeginLoc(),
                  "this span views '" + Name + "', which the 'views' clause of '" +
                      CurRoutine->getName().Spelling.str() + "' does not list",
                  {Value->getRange()});
      return;
    }
  }
  bool Kept = TV && !Returned && TV->isVarParam(); // (var, out)
  bool Local = TV && !Returned && !Kept && TV->getOwner() == CurRoutine &&
               !TV->isTypedConst() && !TV->isClassVar();
  if (Local) {
    if (O.K != SpanOrigin::Temp) {
      auto &Slot = SpanVarOrigin[TV];
      Slot = joinOrigin(Slot, O);
      noteSpanHold(TV, O);
      return;
    }
  } else if (O.K <= SpanOrigin::Param) {
    return;
  }
  diagSpanOrigin(Value, O,
                 Returned ? "it cannot be returned"
                 : Kept   ? "a var parameter cannot keep it"
                 : Local  ? "it cannot be kept in a variable"
                          : "the variable it is stored in would outlive it");
}


/// The span variable Span was given a view of O, in the current sequence.
void Checker::noteSpanHold(VarDecl *Span, const SpanOrigin &O){
  SpanHolds.erase(Span);
  if (!AssignSeq || O.K != SpanOrigin::Local || !O.D || !O.D->getType() ||
      O.D->isParam() || !(O.D->getType()->isDynArray() ||
                          O.D->getType()->isAnsiString()))
    return;
  SpanHold H;
  H.Owner = O.D;
  H.Seq = AssignSeq;
  SpanHolds[Span] = H;
}


void Checker::noteOwnerWrite(VarDecl *Owner, const void *Seq, SourceLocation Loc){
  if (!Seq)
    return;
  for (auto &KV : SpanHolds)
    if (KV.second.Owner == Owner && KV.second.Seq == Seq && !KV.second.Stale) {
      KV.second.Stale = true;
      KV.second.Write = Loc;
    }
}


/// S, a direct member of the sequence Seq, assigns a local dynamic array or
/// string, or resizes it.
void Checker::noteOwnerWriteStmt(Stmt *S, const void *Seq){
  if (!Seq || SpanHolds.empty())
    return;
  Expr *T = nullptr;
  if (auto *A = llvm::dyn_cast<AssignStmt>(S))
    T = A->getTarget();
  else if (auto *P = llvm::dyn_cast<ProcCallStmt>(S)) {
    auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(P->getDecl());
    if (!BD || P->getArgs().empty())
      return;
    switch (BD->getBuiltinKind()) {
    case BuiltinKind::SetLength:
    case BuiltinKind::Delete:
    case BuiltinKind::Insert:
      break;
    default:
      return;
    }
    T = P->getArgs()[0];
  }
  while (auto *P = llvm::dyn_cast_or_null<ParenExpr>(T))
    T = P->getInner();
  auto *N = llvm::dyn_cast_or_null<NameRefExpr>(T);
  auto *V = N && !N->getWith() ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl())
                               : nullptr;
  if (V)
    noteOwnerWrite(V, Seq, S->getBeginLoc());
}


/// The name of the span variable V is used: after its owner changed?
void Checker::checkStaleSpanUse(VarDecl *V, const Identifier &Id){
  auto It = SpanHolds.find(V);
  if (It == SpanHolds.end() || !It->second.Stale)
    return;
  SpanHold H = It->second;
  SpanHolds.erase(It);
  std::string Msg = "the span '" + Id.Spelling.str() + "' views '" +
                    H.Owner->getName().Spelling.str() +
                    "', which was assigned or resized before; it still shows "
                    "the old contents (take the span again to see the new)";
  if (LangOpts.Safe == SafeLevel::Verified)
    Diags.error(Id.Loc, Msg, {Id.getRange()});
  else
    Diags.warning(Id.Loc, Msg, {Id.getRange()});
  Diags.note(H.Write, "'" + H.Owner->getName().Spelling.str() +
                          "' changes here");
}


void Checker::diagSpanOrigin(Expr *Value, SpanOrigin O, const char *Then){
  std::string Why;
  if (O.K == SpanOrigin::Temp)
    Why = "a temporary value that ends with the statement";
  else if (O.D && O.D->isParam())
    Why = "'" + O.D->getName().Spelling.str() +
          "', a parameter passed by value that ends with the routine "
          "(declare it 'const' to view it)";
  else
    Why = "'" + (O.D ? O.D->getName().Spelling.str() : std::string("a local")) +
          "', a local variable that ends with the routine";
  Diags.error(Value->getBeginLoc(),
              "this span views " + Why + ", so " + Then,
              {Value->getRange()});
}


/// E, if it is a variable freed when its routine ends: owned or autofree.
VarDecl *Checker::scopeFreedVarOf(Expr *E){
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  auto *N = llvm::dyn_cast<NameRefExpr>(E);
  auto *V = N ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl()) : nullptr;
  return V && V->isOwned() ? V : nullptr;
}


/// The element type of an array type, static or dynamic; null otherwise.
static Type *elementTypeOf(Type *T){
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return A->getElementType();
  if (auto *D = llvm::dyn_cast<DynArrayType>(T))
    return D->getElementType();
  return nullptr;
}


/// The owned field of a class that E names, F in a method or obj.F, and
/// how many indexes follow it (a field `F: array[..] of TFoo owned` is
/// indexed down to an element): null if E is not one.
static FieldDecl *ownedFieldPath(Expr *E, unsigned &Depth){
  Depth = 0;
  for (;;) {
    if (auto *P = llvm::dyn_cast<ParenExpr>(E))
      E = P->getInner();
    else if (auto *I = llvm::dyn_cast<IndexExpr>(E); I && !I->getProperty()) {
      E = I->getBase();
      ++Depth;
    } else
      break;
  }
  FieldDecl *F = nullptr;
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    F = llvm::dyn_cast_or_null<FieldDecl>(N->getDecl());
  else if (auto *FE = llvm::dyn_cast<FieldExpr>(E))
    F = llvm::dyn_cast_or_null<FieldDecl>(FE->getMember());
  return F && F->isOwned() ? F : nullptr;
}


/// E, if it is an owned object: an owned field of a class (F in a method,
/// or obj.F), or an element of an owned array field (F[i], obj.F[i, j]).
FieldDecl *Checker::ownedFieldOf(Expr *E){
  unsigned Depth;
  FieldDecl *F = ownedFieldPath(E, Depth);
  if (!F)
    return nullptr;
  Type *T = F->getType();
  for (unsigned I = 0; I < Depth && T; ++I)
    T = elementTypeOf(T);
  return T && T->isClass() ? F : nullptr;
}


/// E, if it is an owned array field of a class (static or dynamic), or some
/// of its rows (F, obj.F, F[i] of a two-dimensional one): not an element.
FieldDecl *Checker::ownedArrayOf(Expr *E){
  unsigned Depth;
  FieldDecl *F = ownedFieldPath(E, Depth);
  if (!F)
    return nullptr;
  Type *T = F->getType();
  for (unsigned I = 0; I < Depth && T; ++I)
    T = elementTypeOf(T);
  return T && (llvm::isa<ArrayType>(T) || llvm::isa<DynArrayType>(T)) ? F
                                                                      : nullptr;
}


int Checker::ownedIndex(VarDecl *V){
  if (!Flow || !V->isOwned())
    return -1;
  for (unsigned I = 0; I < Flow->N; ++I)
    if (Flow->Vars[I] == V && !Flow->Null[I])
      return static_cast<int>(I);
  return -1; // an enclosing routine's: not followed
}

void Checker::ownedSet(const OwnedState &S){
  if (Flow)
    Flow->S = S;
}

void Checker::ownedJoin(const OwnedState &S){
  if (Flow)
    Flow->S.join(S);
}

/// What follows is not reached (after exit, break, continue, raise).
void Checker::ownedDead(){
  if (Flow)
    Flow->S = OwnedState();
}


/// A use of the owned variable V: an error if it may have been moved.
void Checker::ownedUse(VarDecl *V, SourceRange R){
  int I = ownedIndex(V);
  if (I < 0 || !Flow->S.isLive())
    return;
  uint64_t Bit = uint64_t(1) << I;
  OwnedState &S = Flow->S;
  if (S.Moved & Bit) {
    Diags.error(R.getBegin(),
                "owned variable '" + V->getName().Spelling +
                    ((S.Valid & Bit) ? "' may have been moved"
                                     : "' was moved"),
                {R});
    Diags.note(Flow->MoveLoc[I], "moved here");
    S.Moved &= ~Bit; // reported once
    S.Valid |= Bit;
    return;
  }
  unsigned D = Flow->Depth;
  for (OwnedLoop *L = Flow->Loop; L && D >= S.Entry[I]; L = L->Prev, --D)
    if (!(L->Used & Bit)) {
      L->Used |= Bit;
      L->EntryUse[I] = R.getBegin();
    }
}


void Checker::ownedChanged(int I){
  Flow->S.Entry[I] = NoLoop;
  Flow->Changed[I] = ++Flow->Tick;
  for (OwnedTry *T = Flow->Try; T; T = T->Prev)
    T->Seen.join(Flow->S);
}


/// V := object.
void Checker::ownedAssign(VarDecl *V){
  int I = ownedIndex(V);
  if (I < 0 || !Flow->S.isLive())
    return;
  Flow->S.Valid |= uint64_t(1) << I;
  Flow->S.Moved &= ~(uint64_t(1) << I);
  ownedChanged(I);
}


/// move V.
void Checker::ownedMove(VarDecl *V, SourceLocation Loc){
  int I = ownedIndex(V);
  if (I < 0 || !Flow->S.isLive())
    return;
  Flow->S.Valid &= ~(uint64_t(1) << I);
  Flow->S.Moved |= uint64_t(1) << I;
  Flow->MoveLoc[I] = Loc;
  ownedChanged(I);
}


/// V, an owned variable of the block being checked, is declared.
void Checker::ownedDeclare(VarDecl *V){
  if (!Flow)
    return;
  if (Flow->N == MaxOwned) {
    Diags.error(V->getLocation(),
                "too many owned variables in one routine (at most " +
                    std::to_string(unsigned(MaxOwned)) + ")",
                {V->getName().getRange()});
    return;
  }
  Flow->Vars[Flow->N++] = V;
  ownedAssign(V); // nil: nothing to free, not moved
}


void Checker::ownedLoopBegin(OwnedLoop &L){
  if (!Flow)
    return;
  L.Prev = Flow->Loop;
  Flow->Loop = &L;
  ++Flow->Depth;
  if (Flow->S.isLive())
    for (unsigned I = 0; I < Flow->N; ++I)
      if (Flow->S.Entry[I] > Flow->Depth)
        Flow->S.Entry[I] = static_cast<uint8_t>(Flow->Depth);
}


/// The loop L ends: Before is the state in which it runs no (more)
/// iterations. A variable that an iteration may leave moved, and that an
/// iteration uses as it finds it, is used after a move.
void Checker::ownedLoopEnd(OwnedLoop &L, const OwnedState &Before){
  if (!Flow)
    return;
  OwnedState Back = Flow->S;
  Back.join(L.Continues);
  for (unsigned I = 0; I < Flow->N; ++I)
    if ((Back.Moved & L.Used) & (uint64_t(1) << I)) {
      if (Flow->Null[I]) {
        Diags.error(L.EntryUse[I],
                    "'" + Flow->Vars[I]->getName().Spelling +
                        "' may be nil here: the loop may set it to nil "
                        "before its next iteration; check it in the loop");
        continue;
      }
      Diags.error(L.EntryUse[I],
                  "owned variable '" + Flow->Vars[I]->getName().Spelling +
                      "' may have been moved by an earlier iteration of "
                      "the loop");
      Diags.note(Flow->MoveLoc[I], "moved here");
    }
  Back.join(Before);
  Back.join(L.Breaks);
  for (unsigned I = 0; I < Flow->N; ++I)
    if (Back.Entry[I] != NoLoop && Back.Entry[I] >= Flow->Depth)
      Back.Entry[I] = NoLoop;
  Flow->Loop = L.Prev;
  --Flow->Depth;
  Flow->S = Back;
}


void Checker::ownedBreak(bool IsContinue){
  if (!Flow || !Flow->Loop)
    return;
  (IsContinue ? Flow->Loop->Continues : Flow->Loop->Breaks).join(Flow->S);
  ownedDead();
}


void Checker::ownedTryBegin(OwnedTry &T){
  if (!Flow)
    return;
  T.Seen = Flow->S;
  T.Prev = Flow->Try;
  Flow->Try = &T;
}

void Checker::ownedTryEnd(OwnedTry &T){
  if (Flow)
    Flow->Try = T.Prev;
}


bool Checker::isNullRef(Type *T){
  return T && (T->isClass() || T->isInterface() || T->isClassRef());
}


bool Checker::isNullTrackedType(Type *T) const {
  return (NullSafeHere && isNullRef(T)) ||
         (NilPointersHere && T && T->isPointer());
}


/// The type written for D (a variable, field, property or function's
/// result), if any.
TypeSpec *Checker::nullSpec(Decl *D){
  if (auto *V = llvm::dyn_cast<VarDecl>(D))
    return V->getTypeSpec();
  if (auto *F = llvm::dyn_cast<FieldDecl>(D))
    return F->getTypeSpec();
  if (auto *P = llvm::dyn_cast<PropertyDecl>(D))
    return P->getTypeSpec();
  if (auto *R = llvm::dyn_cast<RoutineDecl>(D))
    return R->getResultTypeSpec();
  return nullptr;
}

/// Is D declared T? (its value may be nil)?
bool Checker::declNullable(Decl *D){
  TypeSpec *TS = nullSpec(D);
  return TS && TS->isNullable();
}

/// Is D a reference that must not be given nil (written without `?` in
/// null-safe code; not a lambda's result, whose type is not written)?
bool Checker::declNonNull(Decl *D){
  TypeSpec *TS = nullSpec(D);
  Type *T = nullTypeOf(D);
  if (!TS || TS->isNullable())
    return false;
  if (isNullRef(T))
    return TS->isNullSafe();
  if (T && T->isPointer())
    return TS->isNilPointers();
  return false;
}


int Checker::nullIndex(Decl *D){
  if (!Flow || !D)
    return -1;
  for (unsigned I = 0; I < Flow->N; ++I)
    if (Flow->Vars[I] == D && Flow->Null[I])
      return static_cast<int>(I);
  return -1;
}


/// D is followed from here (if there is room: the owned variables keep
/// some), with these states.
void Checker::nullTrack(Decl *D, bool MayNil, bool MayNonNil){
  if (!Flow || Flow->N >= MaxOwned - 8 || nullIndex(D) >= 0)
    return;
  unsigned I = Flow->N++;
  Flow->Vars[I] = D;
  Flow->Null[I] = true;
  nullSet(I, MayNil, MayNonNil);
}


void Checker::nullSet(unsigned I, bool MayNil, bool MayNonNil){
  if (!Flow->S.isLive())
    return;
  uint64_t Bit = uint64_t(1) << I;
  Flow->S.Moved = MayNil ? Flow->S.Moved | Bit : Flow->S.Moved & ~Bit;
  Flow->S.Valid = MayNonNil ? Flow->S.Valid | Bit : Flow->S.Valid & ~Bit;
  Flow->MoveLoc[I] = SourceLocation();
  ownedChanged(I);
}


/// D is not nil here (a condition said so).
void Checker::nullNarrow(Decl *D){
  int I = nullIndex(D);
  if (I < 0 || !Flow->S.isLive())
    return;
  uint64_t Bit = uint64_t(1) << I;
  Flow->S.Moved &= ~Bit;
  Flow->S.Valid |= Bit;
  Flow->S.Entry[I] = NoLoop;
}


/// A use of followed D that needs it not nil: may it be nil? (Once
/// reported, a non-null variable not assigned yet counts as assigned.)
bool Checker::nullUse(unsigned I, SourceLocation Loc, bool Once){
  OwnedState &S = Flow->S;
  if (!S.isLive())
    return false;
  uint64_t Bit = uint64_t(1) << I;
  if (S.Moved & Bit) {
    if (Once) {
      S.Moved &= ~Bit;
      S.Valid |= Bit;
    }
    return true;
  }
  unsigned D = Flow->Depth;
  for (OwnedLoop *L = Flow->Loop; L && D >= S.Entry[I]; L = L->Prev, --D)
    if (!(L->Used & Bit)) {
      L->Used |= Bit;
      L->EntryUse[I] = Loc;
    }
  return false;
}


/// The declaration a reference to a followed or declared value is to:
/// a variable or routine (x), a field of Self (F, Self.F), another
/// member (o.F); null otherwise.
Decl *Checker::nullDeclOf(Expr *E){
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    return N->getDecl();
  if (auto *F = llvm::dyn_cast<FieldExpr>(E))
    return F->getMember();
  return nullptr;
}

/// E is F or Self.F (in a method).
bool Checker::isSelfMember(Expr *E){
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    return llvm::isa_and_nonnull<FieldDecl>(N->getDecl()) &&
           (!N->getWith() || N->getWith()->IsSelf);
  if (auto *F = llvm::dyn_cast<FieldExpr>(E))
    if (auto *B = llvm::dyn_cast<NameRefExpr>(F->getBase()))
      return B->getName().Name == "self" &&
             llvm::isa_and_nonnull<FieldDecl>(F->getMember());
  return false;
}


/// The followed declaration E refers to, or -1.
int Checker::nullIndexOf(Expr *E){
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  Decl *D = nullDeclOf(E);
  if (!D)
    return -1;
  if (llvm::isa<FieldDecl>(D) && !isSelfMember(E))
    return -1;
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E);
      N && N->getWith() && !N->getWith()->IsSelf)
    return -1;
  return nullIndex(D);
}


/// May E (checked) be nil here? (A followed reference: as the flow has
/// it, without reporting.)
Checker::Nilness Checker::nilness(Expr *E) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  Type *T = E->getType();
  if (T && T->isNil())
    return Nilness::IsNil;
  if (llvm::isa<AddrOfExpr>(E))
    return Nilness::NotNil;
  if (!isNullTrackedType(T))
    return Nilness::NotNil;
  if (int I = nullIndexOf(E); I >= 0) {
    uint64_t Bit = uint64_t(1) << I;
    if (!Flow->S.isLive() || !(Flow->S.Moved & Bit))
      return Nilness::NotNil;
    return (Flow->S.Valid & Bit) ? Nilness::MaybeNil : Nilness::IsNil;
  }
  if (llvm::isa<SafeNavExpr>(E))
    return Nilness::MaybeNil;
  if (auto *C = llvm::dyn_cast<CoalesceExpr>(E))
    return nilness(C->getRight());
  if (auto *C = llvm::dyn_cast<CondExpr>(E)) {
    Nilness A = nilness(C->getThen()), B = nilness(C->getElse());
    return A == B ? A : Nilness::MaybeNil;
  }
  if (llvm::isa<CaseExpr>(E))
    return Nilness::MaybeNil;
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E); B && B->getOp() == BinaryOp::As)
    return nilness(B->getLHS());
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    if (C->getDecl() && llvm::isa<TypeDecl>(C->getDecl()) &&
        C->getArgs().size() == 1)
      return nilness(C->getArgs()[0]);
    Decl *D = C->getDecl();
    return D && declNullable(D) ? Nilness::MaybeNil : Nilness::NotNil;
  }
  Decl *D = nullDeclOf(E);
  if (auto *IC = llvm::dyn_cast<IndirectCallExpr>(E))
    if (auto *F = llvm::dyn_cast<FieldExpr>(IC->getCallee()))
      D = F->getMember();
  return D && declNullable(D) ? Nilness::MaybeNil : Nilness::NotNil;
}


/// How E is named in a diagnostic.
std::string Checker::nullDesc(Expr *E){
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    return "'" + N->getName().Spelling.str() + "'";
  if (auto *F = llvm::dyn_cast<FieldExpr>(E))
    return "'" + F->getField().Spelling.str() + "'";
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    if (C->getDecl() && llvm::isa<TypeDecl>(C->getDecl()) &&
        C->getArgs().size() == 1)
      return nullDesc(C->getArgs()[0]);
    return "the result of '" + C->getCallee().Spelling.str() + "'";
  }
  if (auto *IC = llvm::dyn_cast<IndirectCallExpr>(E))
    if (auto *F = llvm::dyn_cast<FieldExpr>(IC->getCallee()))
      return "the result of '" + F->getField().Spelling.str() + "'";
  if (llvm::isa<SafeNavExpr>(E))
    return "the value of '?.'";
  if (E->getType() && E->getType()->isNil())
    return "nil";
  return "this value";
}


/// Where E must not be nil (Why: what needs it, "but ..."; Alt: another
/// way out, ", or ..."): an error if it may be.
void Checker::requireNotNil(Expr *E, const std::string &Why,
                   const std::string &Alt){
  if (!anyNullSafety() || !E->getType() || E->getType()->isError())
    return;
  Expr *X = E;
  while (auto *P = llvm::dyn_cast<ParenExpr>(X))
    X = P->getInner();
  if (isUnsafe(X->getBeginLoc()) &&
      (!NullSafeHere || X->getType()->isPointer()))
    return;
  if (X->getType()->isNil()) {
    llvm::StringRef W(Why), A(Alt);
    W.consume_front("but ");
    A.consume_front(", or ");
    Diags.error(X->getBeginLoc(),
                "nil cannot be used here: " + W.str() +
                    (A.empty() ? "" : " (" + A.str() + " if it may be nil)"),
                {X->getRange()});
    return;
  }
  if (!isNullTrackedType(X->getType()))
    return;
  std::string What = nullDesc(X);
  if (int I = nullIndexOf(X); I >= 0) {
    Decl *D = Flow->Vars[I];
    auto *V = llvm::dyn_cast<VarDecl>(D);
    bool Freed = Flow->MoveLoc[I].isValid();
    bool Unassigned = !declNullable(D) && !Freed &&
                      !(V && V->isParam() && !V->getTypeSpec());
    bool IsNil = !(Flow->S.Valid & (uint64_t(1) << I));
    if (!nullUse(static_cast<unsigned>(I), X->getBeginLoc(), Unassigned))
      return;
    if (Unassigned && (!V || V->getTypeSpec()))
      Diags.error(X->getBeginLoc(),
                  What + " may not have been assigned yet (a reference of a "
                         "non-null type must be assigned before it is used)",
                  {X->getRange()});
    else if (IsNil)
      Diags.error(X->getBeginLoc(), What + " is nil here, " + Why,
                  {X->getRange()});
    else
      Diags.error(X->getBeginLoc(),
                  What + " may be nil here, " + Why +
                      "; check it first (if " + What.substr(1, What.size() - 2) +
                      " <> nil then ...)" + Alt,
                  {X->getRange()});
    return;
  }
  Nilness N = nilness(X);
  if (N == Nilness::NotNil)
    return;
  if (N == Nilness::IsNil) {
    llvm::StringRef W(Why), A(Alt);
    W.consume_front("but ");
    A.consume_front(", or ");
    Diags.error(X->getBeginLoc(),
                "nil cannot be used here: " + W.str() +
                    (A.empty() ? "" : " (" + A.str() + " if it may be nil)"),
                {X->getRange()});
    return;
  }
  Diags.error(X->getBeginLoc(),
              What + " may be nil here, " + Why +
                  "; check it first in a local variable" + Alt,
              {X->getRange()});
}


/// Target := Value (or the initialization of a variable): Value must not
/// be nil if Target is a non-null reference; a followed Target gets its
/// nil-ness.
void Checker::nullAssign(Expr *Target, Decl *TD, Expr *Value){
  if (!anyNullSafety() || !TD)
    return;
  Type *T = Value->getType();
  if (!T || T->isError())
    return;
  Type *TT = nullTypeOf(TD);
  if (!isNullTrackedType(TT))
    return;
  if (declNonNull(TD) && !(TT->isPointer() && isUnsafe(Value->getBeginLoc())))
    requireNotNil(Value,
                  "but '" + TD->getName().Spelling.str() +
                      "' is of the non-null type " + quoted(TT),
                  ", or declare '" + TD->getName().Spelling.str() + "' as " +
                      ("'" + TT->getName() + "?'"));
  int I = Target ? nullIndexOf(Target) : nullIndex(TD);
  if (I < 0)
    return;
  Nilness N = nilness(Value);
  nullSet(static_cast<unsigned>(I), N != Nilness::NotNil, N != Nilness::IsNil);
}


Type *Checker::nullTypeOf(Decl *D){
  if (auto *V = llvm::dyn_cast<VarDecl>(D))
    return V->getType();
  if (auto *F = llvm::dyn_cast<FieldDecl>(D))
    return F->getType();
  if (auto *P = llvm::dyn_cast<PropertyDecl>(D))
    return P->getType();
  return nullptr;
}


/// The followed declarations a condition shows to be non-nil when it is
/// true (WhenTrue) or false.
void Checker::nullFacts(Expr *C, bool WhenTrue, llvm::SmallVectorImpl<Decl *> &Out){
  while (auto *P = llvm::dyn_cast<ParenExpr>(C))
    C = P->getInner();
  auto Var = [&](Expr *E) -> Decl * {
    int I = nullIndexOf(E);
    return I >= 0 ? Flow->Vars[I] : nullptr;
  };
  auto IsNil = [](Expr *E) {
    while (auto *P = llvm::dyn_cast<ParenExpr>(E))
      E = P->getInner();
    return E->getType() && E->getType()->isNil();
  };
  if (auto *U = llvm::dyn_cast<UnaryExpr>(C); U && U->getOp() == UnaryOp::Not) {
    nullFacts(U->getOperand(), !WhenTrue, Out);
    return;
  }
  if (auto *B = llvm::dyn_cast<BinaryExpr>(C)) {
    BinaryOp Op = B->getOp();
    if (Op == BinaryOp::Ne || Op == BinaryOp::Eq) {
      if (WhenTrue != (Op == BinaryOp::Ne))
        return;
      Decl *D = IsNil(B->getRHS()) ? Var(B->getLHS())
                : IsNil(B->getLHS()) ? Var(B->getRHS()) : nullptr;
      if (D)
        Out.push_back(D);
      return;
    }
    if (Op == BinaryOp::Is) {
      if (Decl *D = Var(B->getLHS()); D && WhenTrue)
        Out.push_back(D);
      return;
    }
    if (Op == BinaryOp::And || Op == BinaryOp::Or) {
      bool Both = (Op == BinaryOp::And) == WhenTrue; // each side holds
      llvm::SmallVector<Decl *, 4> L, R;
      nullFacts(B->getLHS(), WhenTrue, L);
      nullFacts(B->getRHS(), WhenTrue, R);
      if (Both) {
        Out.append(L.begin(), L.end());
        Out.append(R.begin(), R.end());
      } else {
        for (Decl *D : L)
          if (llvm::is_contained(R, D))
            Out.push_back(D);
      }
      return;
    }
    return;
  }
  if (auto *Call = llvm::dyn_cast<CallExpr>(C); Call && WhenTrue &&
                                                  Call->getArgs().size() == 1)
    if (auto *BD = llvm::dyn_cast_or_null<BuiltinDecl>(Call->getDecl());
        BD && BD->getBuiltinKind() == BuiltinKind::Assigned)
      if (Decl *D = Var(Call->getArgs()[0]))
        Out.push_back(D);
}


void Checker::nullNarrowBy(Expr *C, bool WhenTrue){
  if (!anyNullSafety() || !Flow)
    return;
  llvm::SmallVector<Decl *, 4> Facts;
  nullFacts(C, WhenTrue, Facts);
  for (Decl *D : Facts)
    nullNarrow(D);
}


/// Where the routine being checked ends (its end, or exit): its non-null
/// result, and a constructor's non-null fields, must be set.
void Checker::nullCheckEnd(SourceLocation Loc, bool AtExit){
  if (!anyNullSafety() || !Flow || !Flow->S.isLive() || !CurRoutine)
    return;
  for (unsigned I = 0; I < Flow->N; ++I) {
    if (!Flow->Null[I] || !(Flow->S.Moved & (uint64_t(1) << I)))
      continue;
    Decl *D = Flow->Vars[I];
    auto *V = llvm::dyn_cast<VarDecl>(D);
    bool IsResult = V && V->getVarKind() == VarDecl::Result;
    if (!IsResult && !llvm::isa<FieldDecl>(D))
      continue;
    if (!declNonNull(D))
      continue;
    Type *T = nullTypeOf(D);
    std::string Fix = " (assign it on every path, or declare it " +
                      ("'" + T->getName() + "?'") + ")";
    if (IsResult)
      Diags.error(Loc,
                  "function '" + CurRoutine->getName().Spelling +
                      "' may return nil" + (AtExit ? " here" : "") +
                      ": its result of the non-null type " + quoted(T) +
                      " may not be assigned" + Fix);
    else
      Diags.error(Loc,
                  "constructor '" + CurRoutine->getName().Spelling +
                      "' may leave field '" + D->getName().Spelling +
                      "' of the non-null type " + quoted(T) + " nil" +
                      (AtExit ? " here" : "") + Fix);
    Flow->S.Moved &= ~(uint64_t(1) << I); // reported once
  }
}


/// The block's references that are followed from its start: its
/// variables, its routine's T? parameters, non-null result and (a
/// constructor) own non-null fields.
void Checker::nullTrackBlock(Block &B){
  if (RoutineDecl *R = CurRoutine; R && R->getBody() == &B) {
    for (VarDecl *P : R->getParams())
      if (isNullTrackedType(P->getType()) && declNullable(P))
        nullTrack(P, true, true);
    if (VarDecl *Res = R->getResultVar();
        Res && isNullTrackedType(Res->getType()) && !R->isLambda() &&
        (declNonNull(Res) || declNullable(Res)))
      nullTrack(Res, true, false); // (nil until assigned)
    if (R->isConstructor())
      if (ClassType *C = R->getClass())
        for (Decl *M : C->getMembers())
          if (auto *F = llvm::dyn_cast<FieldDecl>(M);
              F && isNullTrackedType(F->getType()) && declNonNull(F))
            nullTrack(F, true, false);
  }
  for (Decl *D : B.getDecls())
    if (auto *V = llvm::dyn_cast<VarDecl>(D);
        V && V->getVarKind() == VarDecl::Variable &&
        isNullTrackedType(V->getType()) &&
        !V->isTypedConst() && !V->isClassVar() && !V->getAbsolute() &&
        !V->isExternal() && V->getTypeSpec() &&
        (isNullRef(V->getType()) ? V->getTypeSpec()->isNullSafe()
                                 : V->getTypeSpec()->isNilPointers()))
      nullTrack(V, true, false); // nil until assigned
}


/// x passed for var or out parameter P: the callee may rely on it not
/// being nil (var P: T), and leaves it as P's type says.
void Checker::nullVarArg(Expr *Arg, VarDecl *P){
  if (!anyNullSafety() || !isNullTrackedType(P->getType()))
    return;
  if (!P->isOutParam() && declNonNull(P) &&
      !(P->getType()->isPointer() && isUnsafe(Arg->getBeginLoc())))
    requireNotNil(Arg, "but parameter '" + P->getName().Spelling.str() +
                           "' is of the non-null type " +
                           quoted(P->getType()));
  if (int I = nullIndexOf(Arg); I >= 0) {
    bool NonNull = declNonNull(P);
    nullSet(static_cast<unsigned>(I), !NonNull, true);
  }
}


/// Can a value of type T be nil, and be tested for it (?., ??)?
bool Checker::isNilable(Type *T){
  return T->isClass() || T->isInterface() || T->isClassRef() ||
         T->isPointer();
}


/// A reference to hidden variable V (of type T) at Loc.
NameRefExpr *Checker::hiddenRef(VarDecl *V, SourceLocation Loc){
  Identifier Id = V->getName();
  Id.Loc = Loc;
  auto *N = Ctx.create<NameRefExpr>(Id);
  N->setDecl(V);
  N->setType(V->getType());
  return N;
}


/// x?.m: m's type (null for a statement's call).
Type *Checker::checkSafeNav(SafeNavExpr *E){
  Type *BT = check(E->getBase());
  if (BT->isError())
    return BT;
  if (!BT->isClass() && !BT->isInterface() && !BT->isClassRef()) {
    Diags.error(E->getHole()->getBeginLoc(),
                "'?.' needs a class or interface reference, not a value of "
                "type " + quoted(BT),
                {E->getBase()->getRange()});
    return errorType();
  }
  VarDecl *Tmp = makeHiddenVar(BT, E->getBeginLoc());
  if (!Tmp) {
    Diags.error(E->getHole()->getBeginLoc(),
                "'?.' can only be written in the statements of a routine "
                "or program",
                {E->getRange()});
    return errorType();
  }
  Scope NavScope(Cur);
  NavScope.insert(E->getHole()->getName().Name, Tmp);
  Scope *Saved = Cur;
  Cur = &NavScope;
  if (E->isStatement()) { // the call, where x is not nil
    Expr *A = E->getAccess();
    Stmt *Call;
    if (auto *IC = llvm::dyn_cast<IndirectCallExpr>(A))
      Call = Ctx.create<IndirectCallStmt>(A->getRange(), IC);
    else
      Call = Ctx.create<ExprStmt>(A->getRange(), A);
    visitStmt(Call);
    Cur = Saved;
    E->setLowered(Tmp, nullptr, nullptr, Call);
    return nullptr;
  }
  Type *AT = check(E->getAccess());
  Cur = Saved;
  if (AT->isError())
    return AT;
  if (AT->isStructured() || AT->isStringLiteral()) {
    if (AT->isStringLiteral())
      AT = E->getAccess()->getType();
    if (AT->isStructured()) {
      Diags.error(E->getHole()->getBeginLoc(),
                  "'?.' gives a value of a simple type, a string or a "
                  "reference, not of type " + quoted(AT),
                  {E->getAccess()->getRange()});
      return errorType();
    }
  }
  VarDecl *Res = makeHiddenVar(AT, E->getBeginLoc());
  E->setLowered(Tmp, Res, hiddenRef(Res, E->getBeginLoc()), nullptr);
  return AT;
}


/// a ?? b: a, or b where a is nil. The type: a's, b's value being
/// assignable to it (or b's, if a's is).
Type *Checker::visitCoalesceExpr(CoalesceExpr *E){
  Expr *L = E->getLeft();
  while (auto *P = llvm::dyn_cast<ParenExpr>(L))
    L = P->getInner();
  auto *Nav = llvm::dyn_cast<SafeNavExpr>(L);
  Type *LT = check(E->getLeft());
  if (LT->isError()) {
    check(E->getRight());
    return LT;
  }
  bool ByNil = isNilable(LT);
  if (!ByNil && !Nav) {
    Diags.error(E->getOpLoc(),
                "the left side of '??' must be a reference that may be nil "
                "(a class, interface or pointer) or a '?.' chain, not a "
                "value of type " + quoted(LT),
                {E->getLeft()->getRange()});
    check(E->getRight());
    return errorType();
  }
  Type *RT = checkValueFor(LT, E->getRight());
  if (RT->isError())
    return RT;
  Type *T = nullptr;
  if (isAssignable(LT, RT) || convertImplicitly(E->getRight(), LT))
    T = LT;
  else if (isInferable(RT) && isAssignable(RT, LT))
    T = RT;
  if (!T) {
    Diags.error(E->getOpLoc(),
                "the right side of '??' must be assignable to " + quoted(LT) +
                    ", not a value of type " + quoted(RT),
                {E->getRight()->getRange()});
    return errorType();
  }
  VarDecl *Res = makeHiddenVar(T, E->getBeginLoc());
  if (!Res) {
    Diags.error(E->getOpLoc(),
                "'??' can only be written in the statements of a routine "
                "or program",
                {E->getRange()});
    return errorType();
  }
  Res->setCarrier();
  if (!ByNil) { // the last `?.` of the chain tells whether it got there
    while (auto *Inner = llvm::dyn_cast_or_null<SafeNavExpr>(Nav->getAccess()))
      Nav = Inner;
    Nav->setOk(makeHiddenVar(Ctx.getBooleanType(), E->getBeginLoc()));
  }
  E->setLowered(Res, hiddenRef(Res, E->getBeginLoc()));
  return T;
}



/// A moveonly value (`record moveonly`, or what holds one) is made by a
/// call, a literal or `move`; a variable, field or element that holds one
/// is not copied: `move` takes it, and leaves it empty.
void Checker::diagMoveOnlyCopy(Expr *E, Type *T){
  if (!T || T->isError() || !containsMoveOnly(T))
    return;
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  if (!isVariableReference(E))
    return;
  Diags.error(E->getBeginLoc(),
              quoted(T) +
                  (llvm::isa<RecordType>(T) &&
                           llvm::cast<RecordType>(T)->isMoveOnly()
                       ? " is a 'moveonly' type"
                       : " holds a 'moveonly' value") +
                  ", so its values cannot be copied; use 'move' to take it",
              {E->getRange()});
}
