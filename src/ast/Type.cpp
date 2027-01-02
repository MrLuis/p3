// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include "p3/AST/Type.h"
#include "p3/AST/AST.h"

#include "llvm/ADT/DenseSet.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/StringExtras.h"

using namespace p3;

bool Type::isSingle() const {
  auto *R = llvm::dyn_cast<RealType>(this);
  return R && R->getBits() == 32;
}

bool Type::isIntegerLike() const {
  const Type *T = this;
  while (auto *S = llvm::dyn_cast<SubrangeType>(T))
    T = S->getHost();
  return T->isInteger();
}

bool Type::isSignedIntegerLike() const {
  const Type *T = this;
  while (auto *S = llvm::dyn_cast<SubrangeType>(T))
    T = S->getHost();
  auto *I = llvm::dyn_cast<IntegerType>(T);
  return I && I->isSigned();
}

bool p3::isQWord(const Type *T) {
  auto *I = llvm::dyn_cast<IntegerType>(T);
  return I && I->getBits() == 64 && !I->isSigned();
}

bool p3::haveSameOrdinalHost(Type *A, Type *B) {
  Type *X = A->getBase(), *Y = B->getBase();
  return X == Y || (X->isInteger() && Y->isInteger()) ||
         (A->isCharLike() && B->isCharLike()); // char and widechar
}

bool Type::isCharLike() const {
  Type *B = const_cast<Type *>(this)->getBase();
  return B->isChar() || B->isWideChar();
}

Type *Type::getBase() {
  Type *T = this;
  while (auto *S = llvm::dyn_cast<SubrangeType>(T))
    T = S->getHost();
  return T;
}

static unsigned bitLength(uint64_t V) {
  unsigned N = 0;
  while (V) {
    ++N;
    V >>= 1;
  }
  return N;
}

void EnumType::setValues(llvm::ArrayRef<ConstDecl *> V) {
  Values = V;
  Lo = 0;
  Hi = static_cast<int64_t>(V.size()) - 1;
  Plain = true;
  for (size_t I = 0; I < V.size(); ++I)
    Plain &= V[I]->getValue().Int == static_cast<int64_t>(I);
  if (Plain)
    return;
  Lo = INT64_MAX;
  Hi = INT64_MIN;
  for (ConstDecl *C : V) {
    Lo = std::min(Lo, C->getValue().Int);
    Hi = std::max(Hi, C->getValue().Int);
  }
}

bool EnumType::hasGaps(int64_t First, int64_t Last) const {
  if (Plain)
    return false;
  llvm::DenseSet<int64_t> N;
  for (ConstDecl *C : Values)
    if (C->getValue().Int >= First && C->getValue().Int <= Last)
      N.insert(C->getValue().Int);
  return static_cast<int64_t>(N.size()) < Last - First + 1;
}

int64_t EnumType::numberFrom(int64_t V) const {
  if (Plain)
    return std::min(std::max(V, Lo), Hi + 1);
  int64_t Least = Hi + 1;
  for (ConstDecl *C : Values)
    if (C->getValue().Int >= V)
      Least = std::min(Least, C->getValue().Int);
  return Least;
}

ConstDecl *EnumType::valueOf(int64_t V) const {
  if (Plain)
    return V >= 0 && V <= Hi ? Values[V] : nullptr;
  for (ConstDecl *C : Values)
    if (C->getValue().Int == V)
      return C;
  return nullptr;
}

/// The bits that hold the numbers Lo..Hi.
static unsigned rangeWidth(int64_t Lo, int64_t Hi) {
  if (Lo >= 0)
    return std::max(1u, bitLength(static_cast<uint64_t>(std::max(Hi, int64_t(0)))));
  unsigned Neg = bitLength(static_cast<uint64_t>(-(Lo + 1)));
  unsigned Pos = Hi > 0 ? bitLength(static_cast<uint64_t>(Hi)) : 0;
  return std::min(64u, std::max(Neg, Pos) + 1);
}

unsigned p3::bitPackedWidth(Type *T) {
  switch (T->getKind()) {
  case Type::TK_Integer:
    return llvm::cast<IntegerType>(T)->getBits();
  case Type::TK_Boolean:
    return 1;
  case Type::TK_Char:
    return 8;
  case Type::TK_WideChar:
    return 16;
  case Type::TK_Enum: {
    auto *E = llvm::cast<EnumType>(T);
    return rangeWidth(E->getLo(), E->getHi());
  }
  case Type::TK_Subrange: {
    auto *S = llvm::cast<SubrangeType>(T);
    return rangeWidth(S->getLo(), S->getHi());
  }
  default:
    return 0;
  }
}

bool p3::bitPackedSigned(Type *T) {
  if (auto *I = llvm::dyn_cast<IntegerType>(T))
    return I->isSigned();
  if (auto *S = llvm::dyn_cast<SubrangeType>(T))
    return S->getLo() < 0;
  if (auto *E = llvm::dyn_cast<EnumType>(T))
    return E->getLo() < 0;
  return false;
}

bool Type::isStringType() const {
  if (isStringLiteral())
    return true;
  auto *A = llvm::dyn_cast<ArrayType>(this);
  if (!A || !A->isPacked() || !A->getElementType()->isChar())
    return false;
  auto *Idx = llvm::dyn_cast<SubrangeType>(A->getIndexType());
  return Idx && Idx->getHost()->isInteger() && Idx->getLo() == 1 &&
         Idx->getHi() >= 1;
}

uint64_t Type::getStringLength() const {
  if (auto *S = llvm::dyn_cast<StringLiteralType>(this))
    return S->getLength();
  auto *A = llvm::cast<ArrayType>(this);
  return static_cast<uint64_t>(
      llvm::cast<SubrangeType>(A->getIndexType())->getHi());
}

bool Type::isStringish() const {
  return isShortString() || isAnsiString() || isStringType() || isCharLike();
}

bool Type::isLongString() const {
  return isAnsiString() || (isStringLiteral() && getStringLength() > 255);
}

bool Type::isTextFile() const {
  auto *F = llvm::dyn_cast<FileType>(this);
  return F && F->isText();
}

bool p3::containsFile(Type *T) {
  if (T->isFile())
    return true;
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return containsFile(A->getElementType());
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    for (FieldDecl *F : R->getAllFields())
      if (F->getType() && containsFile(F->getType()))
        return true;
  }
  return false;
}

static bool containsSpanImpl(Type *T, llvm::SmallPtrSetImpl<Type *> &Visited) {
  if (!T || !Visited.insert(T).second)
    return false;
  if (T->isSpan())
    return true;
  if (auto *P = llvm::dyn_cast<PointerType>(T))
    return containsSpanImpl(P->getPointee(), Visited);
  if (auto *O = llvm::dyn_cast<OpenArrayType>(T))
    return containsSpanImpl(O->getElementType(), Visited);
  if (auto *D = llvm::dyn_cast<DynArrayType>(T))
    return containsSpanImpl(D->getElementType(), Visited);
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return containsSpanImpl(A->getElementType(), Visited);
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    for (FieldDecl *F : R->getAllFields())
      if (containsSpanImpl(F->getType(), Visited))
        return true;
  }
  if (auto *IT = llvm::dyn_cast<IteratorType>(T))
    return containsSpanImpl(IT->getElementType(), Visited);
  if (auto *TT = llvm::dyn_cast<TaskType>(T))
    return containsSpanImpl(TT->getResult(), Visited);
  return false;
}

bool p3::containsSpan(Type *T) {
  llvm::SmallPtrSet<Type *, 8> Visited;
  return containsSpanImpl(T, Visited);
}

bool p3::containsScalable(Type *T) {
  if (!T)
    return false;
  if (auto *V = llvm::dyn_cast<VectorType>(T))
    return V->isScalable();
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return containsScalable(A->getElementType());
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    for (FieldDecl *F : R->getAllFields())
      if (containsScalable(F->getType()))
        return true;
  }
  return false;
}

bool p3::containsRoutineType(Type *T) {
  if (llvm::isa<RoutineType>(T))
    return true;
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return containsRoutineType(A->getElementType());
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    for (FieldDecl *F : R->getAllFields())
      if (F->getType() && containsRoutineType(F->getType()))
        return true;
  }
  return false;
}

bool p3::containsInterface(Type *T) {
  if (auto *I = llvm::dyn_cast<InterfaceType>(T))
    return I->isCOM();
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return containsInterface(A->getElementType());
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    for (FieldDecl *F : R->getAllFields())
      if (F->getType() && containsInterface(F->getType()))
        return true;
  }
  return false;
}

static bool findManagementOp(Type *T,
                          llvm::SmallPtrSetImpl<const Type *> &Seen) {
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return findManagementOp(A->getElementType(), Seen);
  if (auto *O = llvm::dyn_cast<OpenArrayType>(T))
    return findManagementOp(O->getElementType(), Seen);
  if (auto *D = llvm::dyn_cast<DynArrayType>(T))
    return findManagementOp(D->getElementType(), Seen);
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    if (R->hasManagementOp())
      return true;
    if (!Seen.insert(R).second) // (a record with an array of itself)
      return false;
    for (FieldDecl *F : R->getAllFields())
      if (F->getType() && findManagementOp(F->getType(), Seen))
        return true;
  }
  return false;
}

bool p3::containsManagementOp(Type *T) {
  llvm::SmallPtrSet<const Type *, 8> Seen;
  return T && findManagementOp(T, Seen);
}

bool p3::containsOwned(Type *T) {
  if (!T)
    return false;
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return containsOwned(A->getElementType());
  if (auto *R = llvm::dyn_cast<RecordType>(T))
    for (FieldDecl *F : R->getAllFields())
      if (F->isOwned() || containsOwned(F->getType()))
        return true;
  return false;
}

bool p3::containsMoveOnly(Type *T) {
  if (!T)
    return false;
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return containsMoveOnly(A->getElementType());
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    if (R->isMoveOnly())
      return true;
    for (FieldDecl *F : R->getAllFields())
      if (F->getType() && containsMoveOnly(F->getType()))
        return true;
  }
  return false;
}

bool p3::containsCopyOp(Type *T) {
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return containsCopyOp(A->getElementType());
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    if (R->getCopyOp())
      return true;
    if (R->getAddRefOp())
      return false;
    for (FieldDecl *F : R->getAllFields())
      if (F->getType() && containsCopyOp(F->getType()))
        return true;
  }
  return false;
}

bool Type::isClosureType() const {
  auto *R = llvm::dyn_cast<RoutineType>(this);
  return R && R->isReference();
}

/// A type with a C equivalent, for external routines.
bool p3::isCType(Type *T) {
  return T->isError() || T->isReal() || T->isPointer() ||
         T->isToken() || // (the runtime's token, not counted by the call)
         (T->isOrdinal() && !T->getBase()->isBoolean());
}

/// A record that has a C equivalent (a plain struct), for external routines
/// to take and return by value: fields of C types, booleans, enumerations,
/// static arrays of those and such records, in declaration order. Not a
/// packed, bitpacked, variant, tuple or union record, nor one with a
/// management operator or a managed field.
bool p3::isCRecord(Type *T) {
  auto *R = llvm::dyn_cast<RecordType>(T);
  if (!R || R->isPacked() || R->isBitPacked() || R->isUnion() || R->isTuple() ||
      R->isMoveOnly() || R->hasManagementOp() || R->getFieldList()->Variant ||
      R->getAllFields().empty())
    return false;
  for (FieldDecl *F : R->getAllFields()) {
    Type *FT = F->getType();
    while (auto *A = llvm::dyn_cast_or_null<ArrayType>(FT))
      FT = A->getElementType();
    if (!FT || F->isOwned() || isManaged(FT) ||
        !(isCType(FT) || FT->getBase()->isBoolean() || isCRecord(FT)))
      return false;
  }
  return true;
}

bool p3::isManaged(Type *T) {
  if (T->isAnsiString() || T->isDynArray() || T->isTask() || T->isToken() ||
      T->isIterator())
    return true;
  if (auto *R = llvm::dyn_cast<RoutineType>(T))
    return R->isReference();
  if (auto *O = llvm::dyn_cast<OpenArrayType>(T))
    return isManaged(O->getElementType());
  if (auto *I = llvm::dyn_cast<InterfaceType>(T))
    return I->isCOM();
  if (auto *A = llvm::dyn_cast<ArrayType>(T))
    return isManaged(A->getElementType());
  if (auto *R = llvm::dyn_cast<RecordType>(T)) {
    if (R->hasManagementOp())
      return true;
    for (FieldDecl *F : R->getAllFields())
      if (F->isOwned() || (F->getType() && isManaged(F->getType())))
        return true;
  }
  return false;
}

Decl *ClassType::findOwnMember(llvm::StringRef Name) const {
  for (Decl *D : Members) {
    if (auto *R = llvm::dyn_cast<RoutineDecl>(D); R && R->isGenericMethod()) {
      if (R->getMemberKey() == Name) // (found by its key only)
        return D;
      continue;
    }
    if (D->getName().Name == Name)
      return D;
  }
  return nullptr;
}

Decl *ClassType::findMember(llvm::StringRef Name,
                            const ClassType **Owner) const {
  for (const ClassType *C = this; C; C = C->Parent)
    if (Decl *D = C->findOwnMember(Name)) {
      if (Owner)
        *Owner = C;
      return D;
    }
  return nullptr;
}

bool ClassType::inheritsFrom(const ClassType *C) const {
  for (const ClassType *X = this; X; X = X->Parent)
    if (X == C)
      return true;
  return false;
}

FieldDecl *RecordType::findField(llvm::StringRef Name) const {
  for (FieldDecl *F : AllFields)
    if (F->getName().Name == Name)
      return F;
  return nullptr;
}

unsigned SetType::getStorageBits() const {
  if (!Element)
    return 32;
  int64_t Hi = getOrdinalBounds(Element).Hi;
  return Hi <= 31 ? 32 : Hi <= 63 ? 64 : 256;
}

OrdinalBounds p3::getOrdinalBounds(Type *T) {
  switch (T->getKind()) {
  case Type::TK_Integer: {
    auto *I = llvm::cast<IntegerType>(T);
    unsigned Bits = I->getBits();
    if (I->isSigned())
      return {Bits == 64 ? INT64_MIN : -(int64_t(1) << (Bits - 1)),
              Bits == 64 ? INT64_MAX : (int64_t(1) << (Bits - 1)) - 1};
    if (Bits == 64) // qword: its whole range does not fit (see isQWord)
      return {0, INT64_MAX};
    return {0, (int64_t(1) << Bits) - 1};
  }
  case Type::TK_Char:    return {0, 255};
  case Type::TK_WideChar: return {0, 65535};
  case Type::TK_Boolean: return {0, 1};
  case Type::TK_Enum: {
    auto *E = llvm::cast<EnumType>(T);
    return {E->getLo(), E->getHi()};
  }
  case Type::TK_Subrange: {
    auto *S = llvm::cast<SubrangeType>(T);
    return {S->getLo(), S->getHi()};
  }
  default:
    return {0, -1};
  }
}

static std::string formatOrdinal(Type *T, int64_t V) {
  Type *B = T->getBase();
  if (B->isWideChar() && (V > 127 || !llvm::isPrint(static_cast<char>(V))))
    return "#" + std::to_string(V);
  if (B->isChar() || B->isWideChar())
    return llvm::isPrint(static_cast<char>(V))
               ? "'" + std::string(1, static_cast<char>(V)) + "'"
               : "chr(" + std::to_string(V) + ")";
  if (B->isBoolean())
    return V ? "true" : "false";
  if (auto *E = llvm::dyn_cast<EnumType>(B))
    if (ConstDecl *C = E->valueOf(V))
      return C->getName().Spelling.str();
  if (isQWord(B))
    return std::to_string(static_cast<uint64_t>(V));
  return std::to_string(V);
}

std::string Type::getName() const {
  if (!DeclName.empty())
    return DeclName.str();
  switch (Kind) {
  case TK_Error:   return "<error>";
  case TK_Integer:
    return llvm::cast<IntegerType>(this)->getIntegerName().str();
  case TK_Real:    return llvm::cast<RealType>(this)->getRealName().str();
  case TK_Boolean: return "boolean";
  case TK_Char:    return "char";
  case TK_WideChar: return "widechar";
  case TK_Task: {
    Type *R = llvm::cast<TaskType>(this)->getResult();
    return R ? "async " + R->getName() : std::string("async");
  }
  case TK_Token: return "TCancelToken";
  case TK_Iterator:
    return std::string(llvm::cast<IteratorType>(this)->isAsync() ? "async iterator "
                                                                  : "iterator ") +
           llvm::cast<IteratorType>(this)->getElementType()->getName();
  case TK_String:
    return "string of length " +
           std::to_string(llvm::cast<StringLiteralType>(this)->getLength());
  case TK_Enum: {
    std::string S = "(";
    auto Values = llvm::cast<EnumType>(this)->getValues();
    for (size_t I = 0; I < Values.size(); ++I)
      S += (I ? ", " : "") + Values[I]->getName().Spelling.str();
    return S + ")";
  }
  case TK_Subrange: {
    auto *S = llvm::cast<SubrangeType>(this);
    return formatOrdinal(S->getHost(), S->getLo()) + ".." +
           formatOrdinal(S->getHost(), S->getHi());
  }
  case TK_Array: {
    auto *A = llvm::cast<ArrayType>(this);
    return std::string(A->isBitPacked() ? "bitpacked "
                       : A->isPacked() ? "packed "
                                       : "") +
           "array [" + A->getIndexType()->getName() + "] of " +
           A->getElementType()->getName();
  }
  case TK_Record:
    if (llvm::cast<RecordType>(this)->isTuple()) { // (integer, Max: real)
      std::string S = "(";
      unsigned I = 0;
      for (FieldDecl *F : llvm::cast<RecordType>(this)->getAllFields()) {
        if (I++)
          S += ", ";
        if (F->getName().Name != "item" + std::to_string(I))
          S += F->getName().Spelling.str() + ": ";
        S += F->getType() ? F->getType()->getName() : std::string("?");
      }
      return S + ")";
    }
    return llvm::cast<RecordType>(this)->isBitPacked() ? "bitpacked record"
           : llvm::cast<RecordType>(this)->isPacked()  ? "packed record"
                                                       : "record";
  case TK_Pointer: {
    if (llvm::cast<PointerType>(this)->isUntyped())
      return "pointer";
    Type *P = llvm::cast<PointerType>(this)->getPointee();
    return "^" + (P ? P->getName() : std::string("?"));
  }
  case TK_Nil:
    return "nil";
  case TK_Untyped:
    return "untyped";
  case TK_DynArray:
    return "array of " + llvm::cast<DynArrayType>(this)->getElementType()->getName();
  case TK_OpenArray:
    return "array of " + llvm::cast<OpenArrayType>(this)->getElementType()->getName();
  case TK_ArrayOfConst:
    return "array of const";
  case TK_AnsiString:
    switch (unsigned CP = llvm::cast<AnsiStringType>(this)->getCodePage()) {
    case AnsiStringType::CP_Default:
      return "ansistring";
    case AnsiStringType::CP_UTF8:
      return "utf8string";
    case AnsiStringType::CP_None:
      return "rawbytestring";
    default:
      return "ansistring(" + std::to_string(CP) + ")";
    }
  case TK_ShortString: {
    unsigned N = llvm::cast<ShortStringType>(this)->getMaxLength();
    return N == 255 ? "string" : "string[" + std::to_string(N) + "]";
  }
  case TK_Routine: {
    auto *R = llvm::cast<RoutineType>(this);
    std::string S = R->isReference() ? "reference to " : "";
    S += R->isFunction() ? "function(" : "procedure(";
    for (size_t I = 0; I < R->getParams().size(); ++I) {
      VarDecl *P = R->getParams()[I];
      S += (I ? "; " : "") +
           std::string(P->isOutParam()     ? "out "
                       : P->isVarParam()   ? "var "
                       : P->isConstRefParam() ? "constref "
                       : P->isConstParam() ? "const "
                                           : "") +
           (P->getType() ? P->getType()->getName() : "?");
    }
    S += ")";
    if (R->isFunction())
      S += ": " + R->getResult()->getName();
    if (R->isOfObject())
      S += " of object";
    if (R->isCDecl())
      S += "; cdecl";
    return S;
  }
  case TK_File: {
    auto *F = llvm::cast<FileType>(this);
    return F->isText()      ? "text"
           : F->isUntyped() ? "file"
                            : "file of " + F->getElementType()->getName();
  }
  case TK_Set: {
    Type *E = llvm::cast<SetType>(this)->getElementType();
    return E ? "set of " + E->getName() : "empty set";
  }
  case TK_Vector: {
    auto *V = llvm::cast<VectorType>(this);
    std::string Count = std::to_string(V->getCount());
    if (V->isScalable())
      Count = "*" + Count;
    return "vector[" + Count + "] of " + V->getElementType()->getName();
  }
  case TK_Span: {
    auto *S = llvm::cast<SpanType>(this);
    return std::string(S->isReadOnly() ? "TReadOnlySpan<" : "TSpan<") +
           S->getElementType()->getName() + ">";
  }
  case TK_Class:
    return "class";
  case TK_ClassRef:
    return "class of " + llvm::cast<ClassRefType>(this)->getClass()->getName();
  case TK_Interface:
    return "interface";
  }
  return "?";
}
