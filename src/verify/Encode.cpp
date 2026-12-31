//===--- Encode.cpp - A routine as a passive program ------------*- C++ -*-===//
//
// Part of p3, a Pascal compiler.
//
//===----------------------------------------------------------------------===//
//
// The state is the constant each variable is at (assigning declares a new
// one); the path is the condition under which control is here ("false" after
// an Exit). A check must hold where the path does, and is assumed from there
// on. selfhost/pcverify.pas is the same, and must write the same text.
//
//===----------------------------------------------------------------------===//

#include <cstring>
#include <optional>
#include "p3/AST/AST.h"
#include "p3/AST/Type.h"
#include "p3/AST/TypeLayout.h"
#include "p3/Verify/Verify.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/DenseSet.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/StringExtras.h"
#include "llvm/ADT/StringMap.h"
#include <map>
#include <memory>
#include <set>

using namespace p3;
using namespace p3::verify;

namespace {

/// An integer as a term.
std::string num(int64_t V) {
  if (V < 0)
    return "(- " + std::to_string(0 - static_cast<uint64_t>(V)) + ")";
  return std::to_string(V);
}

std::string unum(uint64_t V) { return std::to_string(V); }

/// The sort of a Double (and a Real): IEEE 754 binary64.
const std::string FP64 = "(_ FloatingPoint 11 53)";
const std::string FP32 = "(_ FloatingPoint 8 24)"; ///< a Single
bool isFloat(const std::string &Sort) { return Sort == FP64 || Sort == FP32; }
std::string floatZero(const std::string &Sort) {
  return Sort == FP32 ? "(_ +zero 8 24)" : "(_ +zero 11 53)";
}
/// A pointer or an object (O16): a number that is 0 for nil and of which
/// nothing else is known. A sort of its own here, an Int for the solver.
const std::string Ptr = "Ptr";

/// A Double as a term: its bits, as the compiled program has them.
std::string fpLiteral(double D) {
  uint64_t Bits;
  std::memcpy(&Bits, &D, sizeof Bits);
  static const char Digits[] = "0123456789abcdef";
  std::string S(16, '0');
  for (int I = 15; I >= 0; --I, Bits >>= 4)
    S[I] = Digits[Bits & 15];
  return "((_ to_fp 11 53) #x" + S + ")";
}

/// The constant D as a value of Sort: a Single gets the nearest one.
std::string fpLiteral(double D, const std::string &Sort) {
  return Sort == FP32 ? "((_ to_fp 8 24) RNE " + fpLiteral(D) + ")"
                      : fpLiteral(D);
}

std::string app(const char *Op, const std::string &A) {
  return std::string("(") + Op + " " + A + ")";
}

std::string app(const char *Op, const std::string &A, const std::string &B) {
  return std::string("(") + Op + " " + A + " " + B + ")";
}

std::string both(const std::string &A, const std::string &B) {
  if (A == "false" || B == "false")
    return "false";
  if (A == "true")
    return B;
  if (B == "true")
    return A;
  return app("and", A, B);
}

std::string implies(const std::string &A, const std::string &B) {
  return A == "true" ? B : app("=>", A, B);
}

/// The values of an ordinal type; Sort empty for a type not encoded.
struct Values {
  std::string Sort; ///< "Int" or "Bool"
  std::string Lo, Hi; ///< Int: as terms
  __int128 Min = 0, Max = 0;
  /// A whole machine integer type: a value converted to it wraps.
  unsigned Bits = 0;
  bool Signed = true;
  bool Character = false; ///< Char or WideChar: as many as its bits hold
};

/// What a reason calls a value of type T.
std::string typeText(const Type *T) {
  if (!T)
    return "a value of no known type";
  switch (T->getKind()) {
  case Type::TK_Class: return "an object";
  case Type::TK_ClassRef: return "a class";
  case Type::TK_Interface: return "an interface";
  case Type::TK_Pointer:
  case Type::TK_Nil: return "a pointer";
  case Type::TK_Record: return "a record";
  case Type::TK_Set: return "a set";
  case Type::TK_File: return "a file";
  case Type::TK_Routine: return "a routine";
  case Type::TK_String:
  case Type::TK_ShortString:
  case Type::TK_AnsiString: return "a string";
  case Type::TK_DynArray: return "a dynamic array";
  case Type::TK_Array:
  case Type::TK_OpenArray:
  case Type::TK_ArrayOfConst: return "an array";
  case Type::TK_Span: return "a span";
  case Type::TK_Vector: return "a vector";
  case Type::TK_Real: return "a real number";
  case Type::TK_Boolean: return "a Boolean";
  case Type::TK_Untyped: return "an untyped parameter";
  case Type::TK_Task:
  case Type::TK_Token:
  case Type::TK_Iterator: return "a task or iterator";
  default: return "a number";
  }
}

/// What a reason calls the expression E.
std::string exprText(Expr *E) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  switch (E->getKind()) {
  case Expr::EK_NameRef: {
    auto *N = llvm::cast<NameRefExpr>(E);
    if (llvm::isa_and_nonnull<PropertyDecl>(N->getDecl()))
      return "a property";
    if (N->getWith())
      return N->getWith()->IsSelf
                 ? "a field of Self (" + typeText(E->getType()) + ")"
                 : "a name from a with statement";
    return typeText(E->getType());
  }
  case Expr::EK_Index:
    return llvm::cast<IndexExpr>(E)->getProperty() ? "a property"
                                                   : "an element";
  case Expr::EK_Field:
    return llvm::isa_and_nonnull<PropertyDecl>(
               llvm::cast<FieldExpr>(E)->getMember())
               ? "a property"
               : "a field (" + typeText(E->getType()) + ")";
  case Expr::EK_Deref: return "what a pointer points to";
  case Expr::EK_Call:
  case Expr::EK_IndirectCall:
  case Expr::EK_Inherited: return "a call";
  case Expr::EK_Slice: return "a slice";
  case Expr::EK_Nil: return "nil";
  case Expr::EK_AddrOf: return "an address";
  case Expr::EK_SetCtor: return "a set";
  case Expr::EK_Template: return "a template string";
  case Expr::EK_Cond: return "an 'if' expression";
  case Expr::EK_Case: return "a 'case' expression";
  case Expr::EK_Tuple: return "a tuple";
  case Expr::EK_Await: return "an 'await'";
  case Expr::EK_Spawn: return "a 'spawn'";
  case Expr::EK_Propagate: return "a '?'";
  case Expr::EK_SafeNav: return "a '?.'";
  case Expr::EK_Coalesce: return "a '??'";
  case Expr::EK_Move: return "a 'move'";
  case Expr::EK_WithCopy: return "a changed copy of a record";
  case Expr::EK_Aggregate: return "a list of values";
  default: return typeText(E->getType());
  }
}

/// What a reason calls the statement S.
std::string stmtText(const Stmt *S) {
  switch (S->getKind()) {
  case Stmt::SK_Raise: return "a 'raise'";
  case Stmt::SK_ForIn: return "a 'for in' loop";
  case Stmt::SK_VarDecl: return "a variable declared here";
  case Stmt::SK_Destructure: return "a tuple taken apart";
  case Stmt::SK_Labeled: return "a label";
  case Stmt::SK_Goto: return "a 'goto'";
  case Stmt::SK_IndirectCall: return "a call of a member or a variable";
  case Stmt::SK_Expr: return "an 'await' or a 'spawn'";
  case Stmt::SK_Scope: return "a 'scope'";
  case Stmt::SK_Detached: return "a 'detached' call";
  case Stmt::SK_Yield: return "a 'yield'";
  default: return "a statement of another kind";
  }
}

/// Why a call of D, which the encoder does not follow, is not.
std::string callText(const Decl *D) {
  if (llvm::isa_and_nonnull<TypeDecl>(D))
    return ": a conversion";
  if (!D || llvm::isa<BuiltinDecl>(D))
    return "";
  auto *F = llvm::dyn_cast<RoutineDecl>(D);
  if (!F)
    return ": a routine in a variable";
  return F->isAsync() || F->isIterator() ? ": an async routine or iterator"
         : F->isVarArgs()                ? ": a varargs routine"
         : F->getClass() || F->getClassName().isValid()
             ? ": a method"
             : ": with these arguments";
}

Values range(__int128 Lo, __int128 Hi) {
  Values V;
  V.Sort = "Int";
  V.Min = Lo;
  V.Max = Hi;
  V.Lo = Lo < 0 ? num(static_cast<int64_t>(Lo))
                : unum(static_cast<uint64_t>(Lo));
  V.Hi = Hi < 0 ? num(static_cast<int64_t>(Hi))
                : unum(static_cast<uint64_t>(Hi));
  return V;
}

Values characters(int64_t Last) {
  Values V = range(0, Last);
  V.Character = true;
  return V;
}

Values integerValues(unsigned Bits, bool Signed) {
  __int128 One = 1;
  Values V = Signed ? range(-(One << (Bits - 1)), (One << (Bits - 1)) - 1)
                    : range(0, (One << Bits) - 1);
  V.Bits = Bits;
  V.Signed = Signed;
  return V;
}

Values valuesOf(Type *T) {
  if (!T)
    return {};
  if (auto *S = llvm::dyn_cast<SubrangeType>(T)) {
    if (S->getHost()->getBase()->isBoolean())
      return {};
    return valuesOf(S->getHost()).Sort.empty() ? Values()
                                               : range(S->getLo(), S->getHi());
  }
  if (auto *I = llvm::dyn_cast<IntegerType>(T))
    return integerValues(I->getBits(), I->isSigned());
  if (T->isBoolean()) {
    Values V;
    V.Sort = "Bool";
    return V;
  }
  if (auto *R = llvm::dyn_cast<RealType>(T)) {
    Values V;
    V.Sort = R->getBits() == 64 ? FP64 : R->getBits() == 32 ? FP32 : "";
    return V;
  }
  if (T->isChar())
    return characters(255);
  if (T->isWideChar())
    return characters(65535);
  if (T->getKind() == Type::TK_Pointer || T->getKind() == Type::TK_Nil ||
      T->getKind() == Type::TK_Class) {
    Values V;
    V.Sort = Ptr;
    return V;
  }
  if (auto *E = llvm::dyn_cast<EnumType>(T))
    return range(E->getLo(), E->getHi());
  return {};
}

/// Where the term of T that starts at I ends.
size_t termEnd(const std::string &T, size_t I) {
  int Depth = 0;
  for (; I < T.size(); ++I) {
    if (T[I] == '(')
      ++Depth;
    else if (T[I] == ')' && --Depth <= 0)
      return Depth < 0 ? I : I + 1;
    else if (T[I] == ' ' && Depth == 0)
      return I;
  }
  return I;
}

/// The operands of T, "(op a)" or "(op a b)" with a one-character op.
bool operands(const std::string &T, char &Op, std::string &A, std::string &B) {
  if (T.size() < 5 || T[0] != '(' || T[2] != ' ')
    return false;
  Op = T[1];
  size_t E = termEnd(T, 3);
  A = T.substr(3, E - 3);
  B.clear();
  if (E < T.size() && T[E] == ' ') {
    size_t F = termEnd(T, E + 1);
    B = T.substr(E + 1, F - E - 1);
    E = F;
  }
  return E + 1 == T.size() && T[E] == ')';
}

/// The number that T is, if it is made of numerals with `+`, `-` and `*`
/// (and every step is small: none can overflow here).
bool constantTerm(const std::string &T, int64_t &N) {
  const int64_t Big = int64_t(1) << 61;
  if (!T.empty() && T.size() <= 18 &&
      T.find_first_not_of("0123456789") == std::string::npos) {
    N = 0;
    for (char C : T)
      N = N * 10 + (C - '0');
    return N < Big;
  }
  char Op;
  std::string A, B;
  int64_t X, Y = 0;
  if (!operands(T, Op, A, B) || (Op != '+' && Op != '-' && Op != '*') ||
      !constantTerm(A, X))
    return false;
  if (B.empty()) {
    N = -X;
    return Op == '-';
  }
  if (!constantTerm(B, Y))
    return false;
  if (Op == '*') {
    const int64_t Half = int64_t(1) << 30;
    if (X <= -Half || X >= Half || Y <= -Half || Y >= Half)
      return false;
    N = X * Y;
  } else {
    N = Op == '+' ? X + Y : X - Y;
  }
  return N > -Big && N < Big;
}

/// T, as a numeral if it is a constant: `Size - 1` is as good as its value.
std::string folded(const std::string &T) {
  int64_t N;
  return constantTerm(T, N) ? num(N) : T;
}

/// Is T a multiple of S, as it is written?
bool multipleOf(const std::string &T, int64_t S) {
  int64_t N;
  if (S == 1)
    return true;
  if (constantTerm(T, N))
    return N % S == 0;
  char Op;
  std::string A, B;
  if (!operands(T, Op, A, B) || B.empty())
    return false;
  if (Op == '*')
    return multipleOf(A, S) || multipleOf(B, S);
  return (Op == '+' || Op == '-') && multipleOf(A, S) && multipleOf(B, S);
}

/// T / S, for a T that is a multiple of S.
std::string quotient(const std::string &T, int64_t S) {
  int64_t N;
  if (S == 1)
    return folded(T);
  if (constantTerm(T, N))
    return num(N / S);
  char Op;
  std::string A, B;
  if (operands(T, Op, A, B) && Op == '*') {
    if (constantTerm(A, N) && N == S)
      return B;
    if (constantTerm(B, N) && N == S)
      return A;
  }
  return app("div", T, num(S));
}

/// x's two's complement wrap into V's type.
std::string wrap(const std::string &X, const Values &V) {
  if (int64_t N; constantTerm(X, N) && N >= V.Min && N <= V.Max)
    return num(N);
  __int128 One = 1;
  std::string Size = unum(static_cast<uint64_t>((One << (V.Bits - 1)) - 1 +
                                                (One << (V.Bits - 1))));
  // (2^64 does not fit: its predecessor, plus one)
  Size = V.Bits == 64 ? "18446744073709551616"
                      : unum(static_cast<uint64_t>(One << V.Bits));
  if (!V.Signed)
    return app("mod", X, Size);
  std::string Half = unum(static_cast<uint64_t>(One << (V.Bits - 1)));
  return app("-", app("mod", app("+", X, Half), Size), Half);
}

/// The number that the term is, if it is a plain numeral (at most 18 digits).
bool numeral(const std::string &T, uint64_t &N) {
  if (T.empty() || T.size() > 18 ||
      T.find_first_not_of("0123456789") != std::string::npos)
    return false;
  N = 0;
  for (char C : T)
    N = N * 10 + static_cast<uint64_t>(C - '0');
  return true;
}

/// 2^K, for K up to 64, as a term.
std::string pow2(unsigned K) {
  return K == 64 ? "18446744073709551616" : unum(uint64_t(1) << K);
}

/// X (an integer) as the W bits of its two's complement, a bit vector.
std::string bits(const std::string &X, unsigned W) {
  return "((_ int2bv " + unum(W) + ") " + X + ")";
}

/// L and R, `and`, `or` or `xor` of two integers (two's complement) in T's
/// width. `x and (2^k - 1)` is the low k bits, a `mod`.
std::string bitwise(BinaryOp Op, const std::string &L, const std::string &R,
                    const Values &T) {
  unsigned W = T.Bits;
  uint64_t A = 0, B = 0;
  bool CA = numeral(L, A), CB = numeral(R, B);
  // Identities that need no solver: x and x, x or x, x xor x; and 0, or 0, xor 0.
  if (L == R)
    return Op == BinaryOp::Xor ? "0" : wrap(L, T);
  if ((CA && A == 0) || (CB && B == 0)) {
    const std::string &Other = CA && A == 0 ? R : L;
    return Op == BinaryOp::And ? "0" : wrap(Other, T);
  }
  if (Op == BinaryOp::And && (CA || CB)) {
    uint64_t Mask = CA ? A : B;
    const std::string &Other = CA ? R : L;
    if (W < 64)
      Mask &= (uint64_t(1) << W) - 1;
    if (Mask == 0)
      return "0";
    if (((Mask + 1) & Mask) == 0) {
      unsigned K = 0;
      while (K < 64 && (Mask >> K) != 0)
        ++K;
      return K < W ? app("mod", Other, pow2(K)) : wrap(Other, T);
    }
  }
  const char *F =
      Op == BinaryOp::And ? "bvand" : Op == BinaryOp::Or ? "bvor" : "bvxor";
  return wrap("(bv2nat (" + std::string(F) + " " + bits(L, W) + " " +
                  bits(R, W) + "))",
              T);
}

/// L `shl` or `shr` C in T's width (A8, A9): the count is taken modulo the
/// width; `shr` is logical. L is a value of T, so a `shr` by 1 or more fits T
/// and needs no wrap; the bits of a negative L are L + 2^W. (Written without
/// `mod` and bit vectors: older solvers do not answer those.)
std::string shift(bool Left, const std::string &L, const std::string &C,
                  const Values &T) {
  unsigned W = T.Bits;
  uint64_t N = 0;
  bool Known = numeral(C, N);
  if (Left) {
    if (Known)
      return wrap(app("*", L, pow2(static_cast<unsigned>(N % W))), T);
    return wrap("(bv2nat (bvshl " + bits(L, W) + " " +
                    bits(app("mod", C, unum(W)), W) + "))",
                T);
  }
  std::string U = T.Signed ? "(ite (>= pas_x 0) pas_x (+ pas_x " + pow2(W) + "))"
                             : std::string("pas_x");
  if (Known) {
    unsigned K = static_cast<unsigned>(N % W);
    if (K == 0)
      return L;
    return "(let ((pas_x " + L + ")) (div " + U + " " + pow2(K) + "))";
  }
  std::string R = "(div pas_u " + pow2(W - 1) + ")";
  for (unsigned K = W - 1; K-- > 1;)
    R = "(ite (= pas_k " + unum(K) + ") (div pas_u " + pow2(K) + ") " + R + ")";
  R = "(ite (= pas_k 0) pas_x " + R + ")";
  return "(let ((pas_x " + L + ") (pas_k " + app("mod", C, unum(W)) +
         ")) (let ((pas_u " + U + ")) " + R + "))";
}

/// The compiled program does QWord with a signed number as unsigned (-1 < q
/// is false), which the integers of the encoding do not: not encoded. (A
/// constant that is not negative is the same either way.)
bool unsignedWithSigned(const Values &A, const std::string &ATerm,
                        const Values &B, const std::string &BTerm) {
  auto Mixed = [](const Values &Q, const Values &S, const std::string &Term) {
    return Q.Max > INT64_MAX && S.Min < 0 &&
           Term.find_first_not_of("0123456789") != std::string::npos;
  };
  return Mixed(A, B, BTerm) || Mixed(B, A, ATerm);
}

/// Is V a type that has fewer values than its storage can hold: a subrange or
/// an enumeration? (0..255 is one: it is stored as an Integer.)
bool partial(const Values &V) {
  return V.Sort == "Int" && V.Bits == 0 && !V.Character;
}

/// The invariant and decreases clauses at the start of a loop's body.
std::vector<ProcCallStmt *> clauses(llvm::ArrayRef<Stmt *> Body) {
  std::vector<ProcCallStmt *> Cs;
  for (Stmt *S : Body) {
    auto *P = llvm::dyn_cast<ProcCallStmt>(S);
    auto *B = P ? llvm::dyn_cast_or_null<BuiltinDecl>(P->getDecl()) : nullptr;
    if (!B || (B->getBuiltinKind() != BuiltinKind::LoopInvariant &&
               B->getBuiltinKind() != BuiltinKind::LoopDecreases))
      break;
    Cs.push_back(P);
  }
  return Cs;
}

bool isMeasure(const ProcCallStmt *S) {
  return llvm::cast<BuiltinDecl>(S->getDecl())->getBuiltinKind() ==
         BuiltinKind::LoopDecreases;
}

/// An array of numbers (a Double too), Booleans, characters or enumerations: static (Lo..Hi),
/// open or dynamic (0..length-1), or a string (characters 1..length).
struct ArrayInfo {
  Values Elem;
  bool Static = false, Dyn = false, String = false;
  __int128 Lo = 0, Hi = -1;
  int64_t Capacity = 2147483647; ///< a string's
  /// Of an array of (static) arrays: the bounds of the inner dimensions; Elem
  /// is the element of the innermost.
  std::vector<std::pair<__int128, __int128>> Inner;
  static constexpr size_t MaxInner = 3;
  std::string sort() const {
    std::string S = "(Array Int " + Elem.Sort + ")";
    for (size_t I = 0; I < Inner.size(); ++I)
      S = "(Array Int " + S + ")";
    return S;
  }
  /// The array that an element of this one is.
  ArrayInfo row() const {
    ArrayInfo A;
    A.Elem = Elem;
    A.Static = true;
    A.Lo = Inner.front().first;
    A.Hi = Inner.front().second;
    A.Inner.assign(Inner.begin() + 1, Inner.end());
    return A;
  }
};

bool arrayOf(Type *T, ArrayInfo &A) {
  Type *Elem = nullptr;
  if (auto *S = llvm::dyn_cast_or_null<ArrayType>(T)) {
    Values Index = valuesOf(S->getIndexType());
    if (Index.Sort != "Int")
      return false;
    A.Static = true;
    A.Lo = Index.Min;
    A.Hi = Index.Max;
    Elem = S->getElementType();
  } else if (auto *O = llvm::dyn_cast_or_null<OpenArrayType>(T)) {
    Elem = O->getElementType();
  } else if (auto *D = llvm::dyn_cast_or_null<DynArrayType>(T)) {
    A.Dyn = true;
    Elem = D->getElementType();
  } else if (auto *S = llvm::dyn_cast_or_null<ShortStringType>(T)) {
    A.String = true;
    A.Capacity = S->getMaxLength();
  } else if (llvm::isa_and_nonnull<AnsiStringType>(T)) {
    A.String = true;
  } else {
    return false;
  }
  A.Elem = A.String ? characters(255) : valuesOf(Elem);
  if (ArrayInfo Row; !A.String && A.Elem.Sort.empty() && arrayOf(Elem, Row) &&
                     Row.Static && Row.Inner.size() < ArrayInfo::MaxInner) {
    A.Elem = Row.Elem;
    A.Inner = Row.Inner;
    A.Inner.insert(A.Inner.begin(), {Row.Lo, Row.Hi});
  }
  return !A.Elem.Sort.empty();
}

/// A static array, as a record's field can be one.
bool fieldArray(Type *T, ArrayInfo &A) {
  return valuesOf(T).Sort.empty() && arrayOf(T, A) && A.Static;
}

/// The same for a field of Self, which can also be a string or a dynamic array.
bool selfArray(Type *T, ArrayInfo &A) {
  return valuesOf(T).Sort.empty() && arrayOf(T, A) &&
         (A.Static || A.String || A.Dyn);
}

/// Do A and B hold the same integers (or characters), or static arrays of
/// them, and each a value whatever its bits are?
bool sameBits(Type *A, Type *B) {
  auto Same = [](const Values &X, const Values &Y) {
    return X.Sort == "Int" && Y.Sort == "Int" && (X.Bits || X.Character) &&
           X.Bits == Y.Bits && X.Character == Y.Character && X.Min == Y.Min &&
           X.Max == Y.Max;
  };
  Values X = valuesOf(A), Y = valuesOf(B);
  if (!X.Sort.empty() || !Y.Sort.empty())
    return Same(X, Y);
  ArrayInfo P, Q;
  return fieldArray(A, P) && fieldArray(B, Q) && Same(P.Elem, Q.Elem) &&
         P.Lo == Q.Lo && P.Hi == Q.Hi && P.Inner == Q.Inner;
}

/// How many fields of a record with variants are followed: its fixed ones and
/// those of the first variant, which the others are laid over (O14). 0: it is
/// not followed (a tag field, variants in the first one, or a field there that
/// does not hold a value whatever its bits are).
size_t variantFields(RecordType *R) {
  VariantPart *Part = R->getFieldList()->Variant;
  if (Part->Tag || Part->Variants.empty() ||
      Part->Variants.front()->Fields->Variant)
    return 0;
  llvm::ArrayRef<FieldDecl *> First = Part->Variants.front()->Fields->Fixed;
  for (FieldDecl *F : First)
    if (!sameBits(F->getType(), F->getType()))
      return 0;
  llvm::ArrayRef<FieldDecl *> Fixed = R->getFieldList()->Fixed;
  size_t N = Fixed.size() + First.size();
  if (First.empty() || R->getAllFields().size() < N ||
      R->getAllFields().take_front(N).drop_front(Fixed.size()) != First)
    return 0;
  return N;
}

/// A record whose fields can be taken one by one: not a union, not one with
/// methods or operators.
RecordType *recordOf(Type *T) {
  auto *R = llvm::dyn_cast_or_null<RecordType>(T);
  if (!R || R->getMemberTable() || R->isUnion() ||
      (R->getFieldList() && R->getFieldList()->Variant && !variantFields(R)))
    return nullptr;
  return R;
}

/// The field of a T that F is a name of: a field of a later variant is the one
/// of the first at its place if the fields up to it are the same (O14). Another
/// one is not followed: F.
FieldDecl *followed(Type *T, FieldDecl *F) {
  RecordType *R = recordOf(T);
  if (!R || !F || !R->getFieldList() || !R->getFieldList()->Variant)
    return F;
  llvm::ArrayRef<Variant *> All = R->getFieldList()->Variant->Variants;
  llvm::ArrayRef<FieldDecl *> First = All.front()->Fields->Fixed;
  for (Variant *V : All.drop_front())
    for (size_t K = 0; K < First.size() && K < V->Fields->Fixed.size(); ++K) {
      FieldDecl *G = V->Fields->Fixed[K];
      if (!sameBits(First[K]->getType(), G->getType()))
        break;
      if (G == F)
        return First[K];
    }
  return F;
}

/// A class whose objects are followed (H8-G1): every field a number, a
/// Boolean...; no constructor, destructor or `Free` of its own, so `Create`
/// zeroes the fields and `Free` does nothing else.
/// An owned field of a class type (G2): its slot holds the number of the
/// object variable it holds, or 0.
bool ownedSlot(const FieldDecl *F) {
  return F->isOwned() && llvm::isa_and_nonnull<ClassType>(F->getType());
}

static ClassType *objectOf(Type *T, llvm::SmallPtrSetImpl<Type *> &Seen) {
  auto *C = llvm::dyn_cast_or_null<ClassType>(T);
  if (!C || !C->getInterfaces().empty())
    return nullptr;
  if (!Seen.insert(C).second) // (a class that owns its own type)
    return C;
  for (const ClassType *K = C; K && K->getParent(); K = K->getParent()) {
    for (Decl *D : K->getMembers())
      if (auto *R = llvm::dyn_cast<RoutineDecl>(D);
          R && (R->isConstructor() || R->isDestructor() ||
                R->getName().Name == "free"))
        return nullptr;
    for (FieldDecl *F : K->getAllFields()) {
      if (ownedSlot(F)) {
        if (!objectOf(F->getType(), Seen))
          return nullptr;
        continue;
      }
      if (Values V = valuesOf(F->getType());
          V.Sort.empty() || isFloat(V.Sort) || V.Sort == Ptr)
        return nullptr;
    }
  }
  return C;
}

ClassType *objectOf(Type *T) {
  llvm::SmallPtrSet<Type *, 4> Seen;
  return objectOf(T, Seen);
}

/// The fields of a record or of an object, in order.
llvm::ArrayRef<FieldDecl *> allFieldsOf(Type *T) {
  if (auto *R = llvm::dyn_cast_or_null<RecordType>(T))
    return R->getFieldList() && R->getFieldList()->Variant
               ? R->getAllFields().take_front(variantFields(R))
               : R->getAllFields();
  if (auto *C = llvm::dyn_cast_or_null<ClassType>(T))
    return C->getAllFields();
  return {};
}

/// Are all its fields numbers, Booleans... or static arrays of them: may it be
/// copied as they are?
bool plain(RecordType *R) {
  for (FieldDecl *F : allFieldsOf(R))
    if (ArrayInfo A; F->isOwned() || (valuesOf(F->getType()).Sort.empty() &&
                                      !fieldArray(F->getType(), A)))
      return false;
  return true;
}

/// Can a T hold the address of a variable? (What is not followed can.)
bool holdsAddress(Type *T) {
  if (Values V = valuesOf(T); !V.Sort.empty())
    return V.Sort == Ptr;
  if (ArrayInfo A; arrayOf(T, A))
    return A.Elem.Sort == Ptr;
  RecordType *R = recordOf(T);
  if (!R)
    return true;
  for (FieldDecl *F : allFieldsOf(R))
    if (holdsAddress(F->getType()))
      return true;
  return false;
}

/// The variable or the field that a modifies clause names (null: nothing).
Decl *modified(const RoutineDecl::Contract &C) {
  if (auto *F = llvm::dyn_cast<FieldExpr>(C.Cond))
    return F->getFieldDecl();
  return llvm::cast<NameRefExpr>(C.Cond)->getDecl();
}

/// Can F keep the address of what it gets by reference? It has to leave it
/// somewhere: in what it changes, in what a parameter leads to, or in its
/// result.
bool mayKeep(const RoutineDecl *F) {
  bool Lists = false;
  for (const RoutineDecl::Contract &C : F->getContracts())
    if (C.Modifies) {
      Lists = true;
      Decl *D = modified(C);
      if (auto *V = llvm::dyn_cast_or_null<VarDecl>(D);
          V && holdsAddress(V->getType()))
        return true;
      if (auto *Field = llvm::dyn_cast_or_null<FieldDecl>(D);
          Field && holdsAddress(Field->getType()))
        return true;
    }
  for (const VarDecl *P : F->getParams())
    if (holdsAddress(P->getType()))
      return true;
  return !Lists || (F->isFunction() && holdsAddress(F->getResultType()));
}

/// An array as terms.
struct ArrayTerm {
  ArrayInfo A;
  std::string Term, Length; ///< Length: of an open or dynamic one
  const VarDecl *D = nullptr;
  int Index = -1; ///< its variable, or -1: a callee's parameter
  int Heap = -1; ///< of a field of another object: the variable for that field
  int Own = -1;  ///< and that of Self's, if the object can be Self
  FieldExpr *Place = nullptr;  ///< it, as it is written
  std::string Object, Whole;   ///< the object, and all of the field
  /// Of a row of an array of arrays: where it is in the variable.
  std::vector<std::string> Path;
  bool Shared = false; ///< it is, or is in, a dynamic array that may be another's
  /// Of a string whose characters are written in the program (Known): them.
  bool Known = false;
  std::vector<std::string> Chars;
};

/// Array with Value at Path[From..] of it.
std::string put(const std::string &Array, const std::vector<std::string> &Path,
                size_t From, const std::string &Value) {
  if (From == Path.size())
    return Value;
  return "(store " + Array + " " + Path[From] + " " +
         put(app("select", Array, Path[From]), Path, From + 1, Value) + ")";
}

/// What stands for the field F of every object (O21): a variable with the name
/// of its class.
class ObjectFields {
  struct Entry {
    std::string Name, Spelling;
    std::unique_ptr<VarDecl> D;
  };
  std::map<const FieldDecl *, Entry> Of;
  llvm::DenseMap<const VarDecl *, FieldDecl *> Fields;

public:
  /// (C: a class that has F.)
  VarDecl *variable(FieldDecl *F, const ClassType *C) {
    Entry &E = Of[F];
    if (!E.D) {
      while (C->getParent() && llvm::is_contained(C->getParent()->getAllFields(), F))
        C = C->getParent();
      std::string Name = C->getName();
      E.Spelling = llvm::StringRef(Name)
                       .take_while([](char Ch) {
                         return llvm::isAlnum(Ch) || Ch == '_';
                       })
                       .str();
      if (E.Spelling.empty())
        E.Spelling = "object";
      E.Name = llvm::StringRef(E.Spelling).lower();
      E.D = std::make_unique<VarDecl>(
          Identifier{E.Name, E.Spelling, F->getLocation()}, nullptr);
      Fields[E.D.get()] = F;
    }
    return E.D.get();
  }
  FieldDecl *fieldOf(const VarDecl *D) const { return Fields.lookup(D); }
};

class Encoder {
  const SourceManager &SM;
  const CheckDirectives &Directives;
  const LangOptions &LangOpts;
  const Options &Opts;

  Routine &R;
  RoutineDecl *Cur;
  std::string Path = "true";

  struct Var {
    VarDecl *D;
    Values V;            ///< of an array, none
    std::string Initial; ///< its constant at the start
    std::string Sort;
    bool IsArray = false, IsLength = false;
    bool IsLive = false; ///< of an object variable: it is not nil
    bool IsFreed = false; ///< of an object variable: its object was freed
    bool IsOwner = false; ///< of an object variable: the number of its owner, or 0
    /// Of a dynamic array: "true" while no other variable is the same array
    /// (O18), else "false". It is not in the script.
    bool IsSole = false;
    /// The field of every object (O21), an array indexed by the object; its
    /// Length is another one, of the lengths.
    bool IsHeap = false;
    /// The field of one object, for a statement that stores there: what it gets
    /// goes to the variables Heap and (if the object can be Self) Own. Text: as
    /// it is written.
    bool IsCell = false;
    int Heap = -1, Own = -1;
    std::string Object = "", Text = "";
    ArrayInfo A;
    int Length = -1; ///< the variable holding an array's length
    int Sole = -1;   ///< the variable that is IsSole, of a dynamic array
    const FieldDecl *Field = nullptr; ///< of a record variable
    unsigned Part = 0; ///< 0: all of it, 1: its length, 2 + k: its field k
  };
  /// The variables of each record's fields (-1: of a type not encoded).
  llvm::DenseMap<const VarDecl *, llvm::SmallVector<int, 4>> Records;
  /// The variable of each object variable that says it holds an object.
  llvm::DenseMap<const VarDecl *, int> Lives, Gones, Owners;
  /// The object variables met, in order: the number of one is its place + 1.
  std::vector<VarDecl *> ObjList;
  std::string SelfRef; ///< Self as a value (see selfValue)
  llvm::DenseMap<const VarDecl *, unsigned> Creates;  ///< `x := T.Create` seen
  llvm::DenseSet<const VarDecl *> Ownable;            ///< given to an owned field
  llvm::DenseSet<const VarDecl *> Reassigned;         ///< made twice, or in a loop
  /// What a callee's record parameter's fields stand for.
  using FieldTerms =
      llvm::DenseMap<std::pair<const VarDecl *, const FieldDecl *>,
                     std::string>;
  FieldTerms BoundField, OldBoundField;
  std::vector<Var> Vars; ///< in the order first met
  llvm::DenseMap<const VarDecl *, unsigned> VarIndex;
  /// The constant each is at, where not the initial one.
  using State = std::vector<std::string>;
  State Now;
  llvm::StringMap<unsigned> Counters; ///< names declared
  bool UsesSelf = false; ///< the fields of the method's object
  bool UsesObjects = false; ///< the fields of other objects
  /// The constant that each field read of an object is, by its term.
  std::map<std::string, std::string> FieldReads;
  /// Those that are known to be of their type, and on which path.
  std::set<std::pair<std::string, std::string>> RangedReads;
  /// Those that a counterexample can show: as written, and the constant.
  std::vector<std::pair<std::string, std::string>> ShownReads;
  llvm::SmallVector<unsigned, 2> Cells; ///< those that the statement uses
  size_t ReadCommands = 0; ///< how many commands only say what those are
  bool UsesNonLocals = false, HasVarParams = false, HasRefArrays = false;

  /// While a clause of a callee's contract is encoded: what its parameters
  /// and result stand for (and, under old(), at the call).
  llvm::DenseMap<const VarDecl *, std::string> Bound, OldBound;
  llvm::DenseMap<const VarDecl *, std::string> BoundLength, OldBoundLength;
  /// Their variables, seen under `old` too.
  llvm::DenseMap<const VarDecl *, std::string> Names;
  /// The `forall`s around what is being encoded: the name and its range.
  std::vector<std::pair<std::string, std::string>> Quantified;
  State OldState;
  bool Quiet = false;      ///< no checks: the clause is only assumed
  bool InClause = false;   ///< a contract's: calls are not encoded in it
  bool InEnsures = false, InOld = false;
  std::set<unsigned> ParamsRead; ///< value parameters the ensures name
  std::vector<std::string> Trusted; ///< routines whose contracts are used
  /// The routines that are verified in this run.
  const llvm::DenseSet<const RoutineDecl *> &Here;

public:
  /// The variables each loop writes: what an earlier run found (Known), and
  /// what this one finds (Writes).
  using LoopWrites = llvm::DenseMap<
      const Stmt *, llvm::DenseSet<std::pair<const VarDecl *, unsigned>>>;
  const LoopWrites *Known = nullptr;
  const LoopWrites *Keeps = nullptr; ///< Writes of the run before, for enter
  LoopWrites Writes;
  llvm::DenseSet<const VarDecl *> Kept;
  bool HasLoops = false;

  /// A call may have changed any variable: those of the routine must all be
  /// known before it (run again with Met, Preload).
  bool ChangesAll = false;
  std::vector<VarDecl *> Preload;
  /// Collect all that is unsupported here (by line), instead of stopping at the
  /// first: what is encoded then is of no use.
  std::set<std::pair<unsigned, std::string>> *Reasons = nullptr;
  std::vector<VarDecl *> met() const {
    std::vector<VarDecl *> Ds;
    for (const Var &V : Vars)
      Ds.push_back(V.D);
    return Ds;
  }
  Encoder(const SourceManager &SM, const CheckDirectives &Directives,
          const LangOptions &LangOpts, const Options &Opts,
          const llvm::DenseSet<const RoutineDecl *> &Here, Routine &R,
          RoutineDecl *Cur)
      : SM(SM), Directives(Directives), LangOpts(LangOpts), Opts(Opts), R(R),
        Cur(Cur), Here(Here) {}
  /// Cur stands for the statements of a program or of a unit's initialization:
  /// the variables declared there, by VarDecl, are Own. FromZero: nothing ran
  /// before that could store in them, so they are 0 or their initial value.
  const llvm::DenseSet<const VarDecl *> *Own = nullptr;
  bool FromZero = false;
  /// What a routine names and changes, found by encoding it once more, past
  /// what is not understood in it.
  struct Reach {
    bool Done = false; ///< (it is still being found)
    /// Variables and fields of Self that it names. Also what a routine names
    /// that gets one of its var parameters by reference, or that is nested in
    /// it: that sees the caller's variable under both names too.
    llvm::DenseSet<const Decl *> Named;
    bool Partly = false; ///< not all of that is understood
    bool Round = false;  ///< such a routine comes back to it: not known
    bool Others = false; ///< such a routine is in another unit
    /// Those that it changes, or a routine that it calls.
    llvm::DenseSet<const Decl *> Modified;
    bool PartlyModified = false;
    bool All = false; ///< it calls something that may change anything
    std::vector<RoutineDecl *> Calls;
  };
  std::map<const RoutineDecl *, Reach> *Reaches = nullptr;
  /// The variables that only this file can name.
  const llvm::DenseSet<const VarDecl *> *Hidden = nullptr;
  ObjectFields *Objects = nullptr;
  Reach Mine;
  bool Scouting = false; ///< (encoding to find Mine)

  void run();

private:
  bool failed() const { return !R.Unsupported.empty(); }

  void unsupported(const std::string &What, SourceLocation L) {
    if (failed())
      return;
    PresumedLoc P = SM.getPresumedLoc(L);
    UnsupportedLine = P.Line;
    R.Unsupported = What + " (line " + std::to_string(P.Line) + ")";
  }
  unsigned UnsupportedLine = 0;

  /// Ends the encoding where a statement or a clause failed; false when all the
  /// reasons are collected: this one is noted, and what follows is looked at.
  bool stops() {
    if (failed() && Reasons)
      note();
    return failed();
  }
  void note();
  void encode(Stmt *S);
  void probe(Expr *E);
  void probeClause(Expr *E);
  void parts(Expr *E);
  void parts(Stmt *S);
  llvm::DenseSet<const Stmt *> Seen; ///< by stmt, while collecting

  std::string declare(std::string Base, const std::string &Sort) {
    if (Sort == Ptr) // (a report says nil or not nil: see the runner)
      Base += "^";
    std::string Name = Base + "." + std::to_string(Counters[Base]++);
    R.Commands.push_back({Command::Declare, Name, Sort});
    return Name;
  }

  std::vector<const Stmt *> Recording; ///< the loops being encoded
  struct Flow {
    std::string Path;
    State Now;
  };
  /// Where Break, Continue and Exit go: a loop, or a try with a finally part,
  /// which runs before they go on.
  struct LoopFlows {
    std::vector<Flow> Breaks, Continues;
    bool Finally = false;
    std::vector<std::pair<Flow, SourceLocation>> Exits; ///< (of a finally)
  };
  std::vector<LoopFlows> Loops;
  /// Of each try part around: where an exception leaves it.
  std::vector<std::vector<Flow>> Tries;
  unsigned Raises = 0; ///< how often mayRaise split the path
  std::string NoEnd; ///< why the routine may not end
  std::string Measure; ///< what its decreases clause was at the start
  /// The routines that call this one again, each time with a smaller measure.
  llvm::SmallPtrSet<const RoutineDecl *, 4> Measured;

  void written(unsigned I) {
    if (Vars[I].IsCell)
      return;
    for (const Stmt *L : Recording)
      Writes[L].insert({Vars[I].D, Vars[I].Part});
  }

  /// D was passed by reference: whoever got it may have kept its address
  /// (O15), so from here on, and anywhere in a loop around this, a call that
  /// may change anything may change D.
  static constexpr unsigned KeptPart = ~0u; ///< among Writes: not a part of D
  void keep(const VarDecl *D) {
    Kept.insert(D);
    for (const Stmt *L : Recording)
      Writes[L].insert({D, KeptPart});
  }

  /// The loop S starts: see written and keep.
  void enter(const Stmt *S) {
    Recording.push_back(S);
    if (!Keeps)
      return;
    if (auto It = Keeps->find(S); It != Keeps->end())
      for (const auto &[D, Part] : It->second)
        if (Part == KeptPart)
          keep(D);
  }

  void mayNotEnd(const std::string &Why) {
    if (NoEnd.empty())
      NoEnd = Why;
  }

  /// See Command::Reach.
  void reach(const std::string &What, SourceLocation L) {
    if (Path == "false")
      return;
    PresumedLoc P = SM.getPresumedLoc(L);
    Command C{Command::Reach, Path, What};
    C.Line = P.Line;
    C.Column = P.Column;
    R.Commands.push_back(C);
  }

  void assume(const std::string &Term) {
    R.Commands.push_back({Command::Assume, Term, ""});
  }

  /// Term must be in V's range.
  static std::string within(const std::string &Term, const Values &V) {
    return app("and", app("<=", V.Lo, Term), app("<=", Term, V.Hi));
  }

  /// A variable in a report.
  static std::string shown(const Var &V) {
    std::string Name = V.D->getName().Spelling.str();
    if (!V.Text.empty())
      Name = V.Text;
    else if (V.Field)
      Name += "." + V.Field->getName().Spelling.str();
    return V.IsLength ? "Length(" + Name + ")" : Name;
  }

  /// A loop or a call (What) gave some variables any value: those that are not
  /// as they were in Before, and Made. What is known of them was assumed since
  /// Mark. Counter: the variable of a for. (See Command::Chosen.)
  void chosen(const std::string &What, SourceLocation L, const State &Before,
              std::vector<std::pair<std::string, std::string>> Made,
              size_t Mark, int Counter = -1) {
    if (Path == "false")
      return;
    std::vector<std::pair<std::string, std::string>> All;
    auto Same = [&](unsigned I) {
      return current(I) == (I < Before.size() && !Before[I].empty()
                                ? Before[I]
                                : Vars[I].Initial);
    };
    // (the field of one object that changed says more than all of the field;
    // what is known of it is said of the latter)
    std::map<std::string, std::string> Whole;
    std::set<int> Parts;
    for (unsigned I = 0; I < Vars.size(); ++I)
      if (Vars[I].IsCell && !Same(I)) {
        Parts.insert(Vars[I].Heap);
        Whole[current(I)] = current(static_cast<unsigned>(Vars[I].Heap));
      }
    for (unsigned I = 0; I < Vars.size(); ++I) {
      const Var &V = Vars[I];
      if (V.IsLive || V.IsFreed || V.IsOwner || V.IsSole || Same(I) ||
          Parts.count(static_cast<int>(I)))
        continue;
      All.push_back({shown(V) + (V.IsArray                        ? "[]"
                                 : static_cast<int>(I) == Counter ? ":"
                                                                  : ""),
                     current(I)});
    }
    All.insert(All.end(), Made.begin(), Made.end());
    if (All.empty())
      return;
    auto Known = [&](const std::string &Constant) {
      auto In = [&](llvm::StringRef Term) {
        for (size_t At = Term.find(Constant); At != llvm::StringRef::npos;
             At = Term.find(Constant, At + 1)) {
          size_t End = At + Constant.size();
          if ((At == 0 || Term[At - 1] == ' ' || Term[At - 1] == '(') &&
              (End == Term.size() || Term[End] == ' ' || Term[End] == ')'))
            return true;
        }
        return false;
      };
      for (size_t K = Mark; K < R.Commands.size(); ++K)
        if (R.Commands[K].K != Command::Reach &&
            (In(R.Commands[K].Text) || In(R.Commands[K].Term) ||
             llvm::any_of(R.Commands[K].Facts, In)))
          return true;
      return false;
    };
    std::string Text = What + ":", Free;
    for (const auto &[Name, Constant] : All) {
      Text += " " + Name + "=" + Constant;
      llvm::StringRef Plain = Name;
      auto All = Whole.find(Constant);
      if (!Plain.ends_with(":") && !Known(Constant) &&
          (All == Whole.end() || !Known(All->second))) {
        Plain.consume_back("[]");
        Free += " " + Plain.str();
      }
    }
    Command C{Command::Chosen, Text + "; free:" + Free + "; when: " + Path, ""};
    C.Line = SM.getPresumedLoc(L).Line;
    R.Commands.push_back(C);
  }

  /// What may be an invariant: Op of Left (or the variable LeftVar) and Right
  /// (or the variable RightVar, or the term Term) + Offset.
  struct Candidate {
    std::string Text, Op;
    bool Exact = true;
    Expr *Left = nullptr, *Right = nullptr;
    int LeftVar = -1, RightVar = -1;
    std::string Term;
    int64_t Offset = 0;
  };
  /// The guesses of one loop, and the number of the first in R.Guesses.
  struct Guesses {
    std::vector<Candidate> List;
    unsigned First = 0;
  };
  std::string plainText(Expr *E);
  std::string termText(const std::string &Term, const Stmt *Loop);
  bool counts(unsigned I) const;
  bool changes(const Stmt *Loop, unsigned I) const;
  std::string claimOf(const Candidate &C);
  void compare(Expr *E, bool Negate, bool Weaken, std::vector<Candidate> &Out);
  Guesses guess(const Stmt *Loop, Expr *Cond, bool Until, int Counter,
                const std::string &From, bool Down);
  void guessed(const Guesses &G, const char *Where, const std::string &Given);

  void check(const std::string &Goal, const std::string &Message,
             SourceLocation L, bool AssumeIt = true) {
    if (failed() || Path == "false" || Quiet)
      return;
    PresumedLoc P = SM.getPresumedLoc(L);
    Obligation O;
    O.File = P.Filename.str();
    O.Line = P.Line;
    O.Column = P.Column;
    O.Message = Message;
    for (const Var &V : Vars)
      if ((V.D->isParam() || V.D->getOwner() != Cur) && !V.IsArray &&
          !V.IsCell && !V.IsSole && startOf(V.D, V.V).empty())
        O.Inputs.push_back({shown(V), V.Initial});
    O.Inputs.insert(O.Inputs.end(), ShownReads.begin(), ShownReads.end());
    std::string Claim = implies(Path, Goal);
    for (size_t K = Quantified.size(); K-- > 0;)
      Claim = "(forall ((" + Quantified[K].first + " Int)) (=> " +
              Quantified[K].second + " " + Claim + "))";
    Command C{Command::Check, Claim, ""};
    C.Index = static_cast<unsigned>(R.Obligations.size());
    R.Obligations.push_back(std::move(O));
    std::string Term = C.Text;
    R.Commands.push_back(std::move(C));
    if (AssumeIt)
      assume(Term);
  }

  bool overflowChecks(SourceLocation L) const {
    return Directives.isEnabled(CheckDirectives::Overflow, L,
                                Opts.OverflowChecks);
  }
  bool wraps(SourceLocation L) const {
    return Directives.isEnabled(CheckDirectives::Wrap, L, false);
  }

  /// Is D a variable whose object is followed (see objectOf)? What it holds
  /// is Lives and Owners, not a pointer.
  bool tracked(const VarDecl *D) const {
    return !isSelf(D) && objectOf(D->getType()) && D->getOwner() == Cur &&
           !D->isParam() && !D->isTypedConst() && !D->isCaptured() &&
           !D->getAbsolute() && !D->isExternal() && !D->isOwned();
  }

  /// Self as a value: an object, so not nil.
  std::string selfValue() {
    if (SelfRef.empty()) {
      SelfRef = declare("self", Ptr);
      assume(app("not", app("=", SelfRef, "0")));
      UsesSelf = true;
    }
    return SelfRef;
  }

  /// May D hold what its type cannot, as nothing was stored in it yet? (A
  /// variable of the routine; of a program, one of type 1..9 starts as 0.)
  bool unsetAtStart(const VarDecl *D) const {
    return Own ? Own->contains(D) : D->getOwner() == Cur && !D->isParam();
  }

  /// What a value of type V in D, or in a part of it, is when the program
  /// starts; "" when that is not known.
  std::string startOf(const VarDecl *D, const Values &V) const {
    if (!Own || !FromZero || !Own->contains(D))
      return "";
    if (D->getInit()) {
      const ConstValue &C = D->getInitValue();
      if (C.K == ConstValue::Ordinal && !isFloat(V.Sort))
        return V.Sort == "Bool" ? (C.Int ? "true" : "false") : num(C.Int);
      if (C.K == ConstValue::Real && isFloat(V.Sort))
        return fpLiteral(C.RealVal, V.Sort);
      return "";
    }
    return V.Sort == "Bool" ? "false"
           : isFloat(V.Sort) ? fpLiteral(0, V.Sort)
                             : "0";
  }

  /// The array A of D's that Term is: all zeros when the program starts.
  void startArray(const VarDecl *D, const ArrayInfo &A, const std::string &Term) {
    std::string Z = D->getInit() ? "" : startOf(D, A.Elem);
    if (Z.empty() || !A.Static)
      return;
    assume(app("=", Term, constArray(A, Z)));
  }

  /// The array of A's sort with Z in every place.
  static std::string constArray(const ArrayInfo &A, std::string Z) {
    std::string Of = "(Array Int " + A.Elem.Sort + ")";
    for (size_t I = 0; I <= A.Inner.size(); ++I) {
      Z = "((as const " + Of + ") " + Z + ")";
      Of = "(Array Int " + Of + ")";
    }
    return Z;
  }

  /// The variable's index, declaring its initial value when first met.
  int variable(VarDecl *D, SourceLocation L) {
    Mine.Named.insert(D);
    auto It = VarIndex.find(D);
    if (It != VarIndex.end())
      return static_cast<int>(It->second);
    std::string Name = D->getName().Name.str();
    if (!Expanding.empty() && D == Expanding.back()->getResultVar()) {
      unsupported("the result of '" +
                      Expanding.back()->getName().Spelling.str() +
                      "' before it is set",
                  L);
      return -1;
    }
    if (D->isOwned()) { // (storing in it, or leaving it, frees what it holds)
      unsupported("an owned variable: '" + D->getName().Spelling.str() + "'",
                  L);
      return -1;
    }
    Values V = valuesOf(D->getType());
    if (V.Sort == Ptr && (tracked(D) || isSelf(D))) {
      unsupported("the object '" + D->getName().Spelling.str() +
                      "' as a value",
                  L);
      return -1;
    }
    ArrayInfo A;
    bool IsArray = V.Sort.empty() && arrayOf(D->getType(), A);
    if (V.Sort.empty() && !IsArray) {
      unsupported("a variable of this type: '" + D->getName().Spelling.str() +
                      "' (" + typeText(D->getType()) + ")",
                  L);
      return -1;
    }
    if (D->getAbsolute() || D->isExternal()) {
      unsupported("an absolute or external variable: '" +
                      D->getName().Spelling.str() + "'",
                  L);
      return -1;
    }
    // (a typed constant keeps its value between calls: like a global)
    bool Local =
        D->getOwner() == Cur && !D->isParam() && !D->isTypedConst();
    std::string Sort = IsArray ? A.sort() : V.Sort;
    std::string C = IsArray ? "" : startOf(D, V);
    const bool Known = !C.empty();
    if (!Known)
      C = declare(Name, Sort);
    if (V.Sort == "Int" && !Known) {
      // A parameter or a global holds a value of its type; a local starts
      // with whatever bits it has.
      Values Start = V;
      if ((Local || unsetAtStart(D) || D->isOutParam()) && V.Bits == 0)
        Start = integerValues(64, true);
      assume(within(C, Start));
    }
    if (IsArray)
      startArray(D, A, C);
    if (D->getOwner() != Cur)
      UsesNonLocals = true;
    unsigned I = static_cast<unsigned>(Vars.size());
    VarIndex[D] = I;
    Vars.push_back({D, V, C, Sort});
    Vars[I].IsArray = IsArray;
    Vars[I].A = A;
    if (IsArray && !A.Static) {
      std::string Length = declare(Name + ".len", "Int");
      Values Range = integerValues(32, true);
      Range.Min = 0;
      Range.Lo = "0";
      if (A.String) {
        Range.Max = A.Capacity;
        Range.Hi = unum(static_cast<uint64_t>(A.Capacity));
      }
      assume(within(Length, Range));
      // (a dynamic array and an ansistring start empty)
      const bool Empty = !D->getInit() && !startOf(D, Range).empty();
      if (Empty ||
          (Local && (A.Dyn || (A.String && D->getType()->isAnsiString()))))
        assume(app("=", Length, "0"));
      Vars[I].Length = static_cast<int>(Vars.size());
      Vars.push_back({D, Range, Length, "Int"});
      Vars.back().IsLength = true;
      Vars.back().Part = 1;
      if (A.Dyn)
        addSole(I, Empty || (Local && !D->isCaptured()), 2);
    }
    return static_cast<int>(I);
  }

  /// The variable that says if the dynamic array I is another variable's too.
  void addSole(unsigned I, bool Yes, unsigned Part) {
    Vars[I].Sole = static_cast<int>(Vars.size());
    const FieldDecl *Field = Vars[I].Field;
    Vars.push_back({Vars[I].D, Values{"Bool"}, Yes ? "true" : "false", "Bool"});
    Vars.back().IsSole = true;
    Vars.back().Field = Field;
    Vars.back().Part = Part;
  }

  /// Is no other variable the same dynamic array as I?
  bool sole(int I) const {
    return I >= 0 && Vars[static_cast<unsigned>(I)].Sole >= 0 &&
           current(static_cast<unsigned>(Vars[static_cast<unsigned>(I)].Sole)) ==
               "true";
  }
  /// (In a loop, only what makes it shared counts as written: where it goes
  /// round again it is the array it was, or a new one.)
  void setSole(unsigned I, bool Yes) {
    if (Vars[I].Sole < 0 || Path == "false")
      return;
    unsigned S = static_cast<unsigned>(Vars[I].Sole);
    if (!Yes)
      written(S);
    setCurrent(S, Yes ? "true" : "false");
  }
  /// The whole array is given to another variable.
  void share(const ArrayTerm &T) {
    if (T.Index >= 0 && !InClause)
      setSole(static_cast<unsigned>(T.Index), false);
  }

  /// The variables of a record's fields, declared when first met.
  llvm::ArrayRef<int> fields(VarDecl *D, SourceLocation L) {
    Mine.Named.insert(D);
    if (auto It = Records.find(D); It != Records.end())
      return It->second;
    llvm::SmallVector<int, 4> Indices;
    llvm::ArrayRef<FieldDecl *> AllFields = allFieldsOf(D->getType());
    if (D->getAbsolute() || D->isExternal()) {
      unsupported("an absolute or external variable: '" +
                      D->getName().Spelling.str() + "'",
                  L);
      return {};
    }
    bool Local =
        D->getOwner() == Cur && !D->isParam() && !D->isTypedConst();
    unsigned Part = 2;
    bool Self = isSelf(D);
    if (Self) {
      UsesSelf = true;
      Local = Cur->isConstructor(); // (all 0, which may be outside a range)
    }
    if (!Self && objectOf(D->getType())) { // (a local starts without an object)
      std::string C = declare(D->getName().Name.str() + ".live", "Bool");
      assume(app("not", C));
      Lives[D] = static_cast<int>(Vars.size());
      Vars.push_back({D, Values{"Bool"}, C, "Bool"});
      Vars.back().IsLive = true;
      std::string G = declare(D->getName().Name.str() + ".freed", "Bool");
      assume(app("not", G));
      Gones[D] = static_cast<int>(Vars.size());
      Vars.push_back({D, Values{"Bool"}, G, "Bool"});
      Vars.back().IsFreed = true;
      std::string W = declare(D->getName().Name.str() + ".owner", "Int");
      assume(app("=", W, "0"));
      Owners[D] = static_cast<int>(Vars.size());
      Vars.push_back({D, range(0, 1 << 20), W, "Int"});
      Vars.back().IsOwner = true;
      ObjList.push_back(D);
    }
    for (FieldDecl *F : AllFields) {
      if (F->isOwned() && (Self || !ownedSlot(F))) {
        Indices.push_back(-1);
        ++Part;
        continue;
      }
      Values V = !ownedSlot(F) ? valuesOf(F->getType())
                               : range(0, 1 << 20);
      if (ArrayInfo A; fieldArray(F->getType(), A)) {
        std::string C = declare(
            D->getName().Name.str() + "." + F->getName().Name.str(), A.sort());
        startArray(D, A, C);
        Indices.push_back(static_cast<int>(Vars.size()));
        Vars.push_back({D, V, C, A.sort()});
        Vars.back().IsArray = true;
        Vars.back().A = A;
        Vars.back().Field = F;
        Vars.back().Part = Part++;
        continue;
      }
      if (ArrayInfo A; Self && selfArray(F->getType(), A)) { // (not static)
        std::string Name =
            D->getName().Name.str() + "." + F->getName().Name.str();
        std::string C = declare(Name, A.sort());
        std::string Length = declare(Name + ".len", "Int");
        Values Range = range(0, A.Capacity);
        assume(within(Length, Range));
        Indices.push_back(static_cast<int>(Vars.size()));
        Vars.push_back({D, V, C, A.sort()});
        Vars.back().IsArray = true;
        Vars.back().A = A;
        Vars.back().Field = F;
        Vars.back().Part = Part;
        Vars.back().Length = static_cast<int>(Vars.size());
        Vars.push_back({D, Range, Length, "Int"});
        Vars.back().IsLength = true;
        Vars.back().Field = F;
        Vars.back().Part = static_cast<unsigned>(AllFields.size()) + Part;
        if (A.Dyn)
          addSole(static_cast<unsigned>(Indices.back()), false,
                  2 * static_cast<unsigned>(AllFields.size()) + Part);
        ++Part;
        continue;
      }
      if (V.Sort.empty()) {
        Indices.push_back(-1);
        ++Part;
        continue;
      }
      std::string C = D->getInit() ? "" : startOf(D, V);
      const bool Known = !C.empty();
      if (!Known)
        C = declare(D->getName().Name.str() + "." + F->getName().Name.str(),
                    V.Sort);
      if (V.Sort == "Int" && !Known) {
        Values Start = V;
        if ((Local || unsetAtStart(D) || D->isOutParam()) && V.Bits == 0)
          Start = integerValues(64, true);
        assume(within(C, Start));
      }
      Indices.push_back(static_cast<int>(Vars.size()));
      Vars.push_back({D, V, C, V.Sort});
      Vars.back().Field = F;
      Vars.back().Part = Part++;
    }
    if (D->getOwner() != Cur)
      UsesNonLocals = true;
    return Records[D] = Indices;
  }

  /// Declares a variable's constants, if it has any.
  void meet(VarDecl *D, SourceLocation L) {
    if (FieldDecl *F = Objects->fieldOf(D))
      heap(F, D);
    else if (recordOf(D->getType()) || isSelf(D))
      fields(D, L);
    else
      variable(D, L);
  }

  /// The variable D for the field F of every object: declared when first met.
  unsigned heap(FieldDecl *F, VarDecl *D) {
    if (auto It = VarIndex.find(D); It != VarIndex.end())
      return It->second;
    UsesObjects = true;
    Values V = valuesOf(F->getType());
    ArrayInfo A;
    const bool IsArray = V.Sort.empty() && selfArray(F->getType(), A);
    auto Add = [&](const std::string &Of, const char *Suffix, unsigned Part) {
      unsigned I = static_cast<unsigned>(Vars.size());
      std::string Sort = "(Array Int " + Of + ")";
      std::string C = declare(D->getName().Name.str() + "." +
                                  F->getName().Name.str() + Suffix,
                              Sort);
      Vars.push_back({D, Values(), C, Sort});
      Vars[I].IsArray = Vars[I].IsHeap = true;
      Vars[I].Field = F;
      Vars[I].Part = Part;
      return I;
    };
    unsigned I = VarIndex[D] = Add(IsArray ? A.sort() : V.Sort, "", 0);
    if (IsArray && !A.Static) {
      unsigned Length = Add("Int", ".len", 1);
      Vars[Length].IsLength = true;
      Vars[I].Length = static_cast<int>(Length);
    }
    return I;
  }

  std::string current(unsigned I) const {
    return I < Now.size() && !Now[I].empty() ? Now[I] : Vars[I].Initial;
  }

  void setCurrent(unsigned I, const std::string &C) {
    if (Now.size() <= I)
      Now.resize(I + 1);
    Now[I] = C;
  }

  std::string baseName(unsigned I) const {
    std::string Name = Vars[I].D->getName().Name.str();
    if (Vars[I].Field)
      Name += "." + Vars[I].Field->getName().Name.str();
    if (Vars[I].IsLive)
      return Name + ".live";
    if (Vars[I].IsFreed)
      return Name + ".freed";
    if (Vars[I].IsOwner)
      return Name + ".owner";
    return Vars[I].IsLength ? Name + ".len" : Name;
  }

  /// What a method is called on: Self, or Self as its parent class.
  enum class Receiver { None, Self, Inherited };
  /// Is D the Self of the method that is encoded, an object of a class? Its
  /// fields are followed one by one (O12): what another object variable or a
  /// call could do to them is `unknown`, or makes them any value.
  bool isSelf(const VarDecl *D) const {
    return D && Cur->getClass() && D == Cur->getSelfVar() &&
           llvm::isa_and_nonnull<ClassType>(D->getType());
  }
  /// That Self, for one written V: also in the contract of a method that is
  /// called on Self, whose object is the same. Null: another object.
  VarDecl *selfOf(const VarDecl *V) const {
    if (isSelf(V))
      return Cur->getSelfVar();
    if (InClause && V && V->getOwner() && V->getOwner()->getClass() &&
        V == V->getOwner()->getSelfVar() && isSelf(Cur->getSelfVar()))
      return Cur->getSelfVar();
    return nullptr;
  }
  VarDecl *selfOf(const WithContext *W) const {
    if (!W || !W->IsSelf || W->Helper)
      return nullptr;
    auto *N = llvm::dyn_cast<NameRefExpr>(W->Record);
    return N ? selfOf(llvm::dyn_cast_or_null<VarDecl>(N->getDecl())) : nullptr;
  }
  /// The field that a member of an object is: itself, or what a property
  /// reads (Write: stores in) with no method between.
  static FieldDecl *fieldOf(Decl *Member, bool Write) {
    if (auto *P = llvm::dyn_cast_or_null<PropertyDecl>(Member))
      Member = P->getParams().empty() && !P->getIndexSpec()
                   ? (Write ? P->getWrite() : P->getRead())
                   : nullptr;
    return llvm::dyn_cast_or_null<FieldDecl>(Member);
  }
  /// The variable that field F of Self is; -1: not a type that is followed.
  int selfField(FieldDecl *F, const Identifier &Name, SourceLocation L) {
    VarDecl *V = Cur->getSelfVar();
    Mine.Named.insert(F);
    llvm::ArrayRef<FieldDecl *> All = allFieldsOf(V->getType());
    llvm::ArrayRef<int> Indices = fields(V, L);
    for (size_t K = 0; K < Indices.size(); ++K)
      if (All[K] == F && Indices[K] >= 0)
        return Indices[K];
    unsupported("the field '" + Name.Spelling.str() + "'", L);
    return -1;
  }
  /// The field of Self that E names (F, Self.F, or a property that is one),
  /// or null.
  FieldDecl *namedField(Expr *E, bool Write) const {
    while (auto *P = llvm::dyn_cast<ParenExpr>(E))
      E = P->getInner();
    if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
      return selfOf(N->getWith()) ? fieldOf(N->getDecl(), Write) : nullptr;
    auto *F = llvm::dyn_cast<FieldExpr>(E);
    auto *B = F ? llvm::dyn_cast<NameRefExpr>(F->getBase()) : nullptr;
    if (!B || B->getWith() || B->getConversion() ||
        !selfOf(llvm::dyn_cast_or_null<VarDecl>(B->getDecl())))
      return nullptr;
    return fieldOf(F->getMember(), Write);
  }
  /// The method that E calls when it is one of Self's (M, Self.M, inherited M,
  /// each with or without arguments), or null.
  RoutineDecl *methodOf(Expr *E, llvm::ArrayRef<Expr *> &Args,
                        Receiver &On) const {
    On = Receiver::Self;
    if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
      Args = C->getArgs();
      return selfOf(C->getWith())
                 ? llvm::dyn_cast_or_null<RoutineDecl>(C->getDecl())
                 : nullptr;
    }
    if (auto *C = llvm::dyn_cast<IndirectCallExpr>(E)) {
      Args = C->getArgs();
      E = C->getCallee();
    }
    if (auto *I = llvm::dyn_cast<InheritedExpr>(E)) {
      On = Receiver::Inherited;
      if (I->isBare())
        Args = I->getImplicitArgs();
      return isSelf(Cur->getSelfVar()) ? I->getMethod() : nullptr;
    }
    if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
      return selfOf(N->getWith())
                 ? llvm::dyn_cast_or_null<RoutineDecl>(N->getDecl())
                 : nullptr;
    auto *F = llvm::dyn_cast<FieldExpr>(E);
    auto *B = F ? llvm::dyn_cast<NameRefExpr>(F->getBase()) : nullptr;
    if (!B || B->getWith() || B->getConversion() ||
        !selfOf(llvm::dyn_cast_or_null<VarDecl>(B->getDecl())))
      return nullptr;
    return llvm::dyn_cast_or_null<RoutineDecl>(F->getMember());
  }
  /// Can a call of F on Self be followed? (Reported if not.) Which routine a
  /// virtual call runs is not known here, nor what that one promises.
  bool callable(RoutineDecl *F, bool Inherited, SourceLocation L) {
    const char *What = F->isAbstract() ? "an abstract method"
                       : !Inherited && (F->isVirtual() || F->isOverride())
                           ? "a virtual method"
                       : !Inherited && (F->isConstructor() || F->isDestructor() ||
                                        F->getName().Name == "free")
                           ? "a constructor or destructor"
                           : nullptr;
    if (What)
      unsupported(std::string("a call of ") + What + ": '" +
                      F->getName().Spelling.str() + "'",
                  L);
    return !What;
  }

  /// A new constant for the variable, equal to Term.
  void assign(unsigned I, const std::string &Term) {
    if (Path == "false")
      return;
    written(I);
    std::string C = declare(baseName(I), Vars[I].Sort);
    assume(app("=", C, Term));
    setCurrent(I, C);
    writeBack(I);
  }

  /// What the variable I has now, if it is a field of an object (see IsCell),
  /// is that field's.
  void writeBack(unsigned I) {
    if (!Vars[I].IsCell)
      return;
    const std::string Object = Vars[I].Object, Now = current(I);
    const int Own = Vars[I].Own;
    if (Object != SelfRef) {
      unsigned Heap = static_cast<unsigned>(Vars[I].Heap);
      assign(Heap, "(store " + current(Heap) + " " + Object + " " + Now + ")");
    }
    if (Own < 0)
      return;
    unsigned O = static_cast<unsigned>(Own);
    assign(O, Object == SelfRef ? Now
                                : "(ite (= " + Object + " " + SelfRef + ") " +
                                      Now + " " + current(O) + ")");
    setSole(O, false);
  }

  /// Term, a number of type From, as a Double or a Single: rounded to nearest,
  /// once (an integer does not become a Double on the way to a Single).
  static std::string toFp(const std::string &Term, const Values &From,
                          const std::string &To = FP64) {
    if (From.Sort == To)
      return Term;
    return std::string(To == FP32 ? "((_ to_fp 8 24) RNE "
                                  : "((_ to_fp 11 53) RNE ") +
           (isFloat(From.Sort) ? Term : "(to_real " + Term + ")") + ")";
  }

  /// Term, a value of type From, as one of type To: checked, or wrapped.
  std::string convert(const std::string &Term, const Values &From,
                      const Values &To, SourceLocation L) {
    if ((From.Sort == Ptr) != (To.Sort == Ptr)) {
      unsupported("a value converted to or from a pointer", L);
      return "0";
    }
    if (isFloat(To.Sort))
      return toFp(Term, From, To.Sort);
    if (To.Sort == "Int" && (From.Min < To.Min || From.Max > To.Max ||
                             (Opts.Strict && partial(To)))) {
      if (wraps(L) && To.Bits)
        return wrap(Term, To);
      check(within(Term, To), "value out of range", L);
    }
    return Term;
  }

  /// All elements of Array, a term of A's sort, are in the range of their type.
  static std::string elementsWithin(const ArrayInfo &A, const std::string &Array,
                                    const std::string &Length) {
    std::string Element = Array, Goal, Close;
    for (size_t I = 0; I <= A.Inner.size(); ++I) {
      std::string N = "each." + std::to_string(I);
      std::string In =
          I ? within(N, range(A.Inner[I - 1].first, A.Inner[I - 1].second))
          : A.Static ? within(N, range(A.Lo, A.Hi))
                     : app("and", app("<=", "0", N), app("<", N, Length));
      Goal += "(forall ((" + N + " Int)) (=> " + In + " ";
      Close += "))";
      Element = app("select", Element, N);
    }
    return Goal + within(Element, A.Elem) + Close;
  }

  /// The array T goes where its elements are taken to be in range: to a
  /// routine, or into another variable (Strict).
  void handOver(const ArrayTerm &T, SourceLocation L) {
    if (Opts.Strict && partial(T.A.Elem) && T.D &&
        unsetAtStart(T.D)) // (nil and the result of a function are no variable)
      check(elementsWithin(T.A, T.Term, T.Length),
            "an element may be outside its type", L);
  }

  /// The same for variable I, a scalar, or an array that is a field.
  void handOver(unsigned I, SourceLocation L) {
    if (!Opts.Strict)
      return;
    if (Vars[I].IsArray) {
      ArrayTerm T;
      T.A = Vars[I].A;
      T.D = Vars[I].D;
      T.Term = current(I);
      if (Vars[I].Length >= 0)
        T.Length = current(static_cast<unsigned>(Vars[I].Length));
      handOver(T, L);
    } else if (partial(Vars[I].V) && unsetAtStart(Vars[I].D)) {
      check(within(current(I), Vars[I].V), "value out of range", L);
    }
  }

  void notElidable(const std::string &Why) {
    if (Opts.Strict && R.NotElidable.empty())
      R.NotElidable = Why;
  }
  void elidability();
  void methodElidability();

  /// A routine with a modifies clause changes nothing outside it that the
  /// clause does not name.
  /// (Field: of Self, which is outside the routine too)
  void mayModify(unsigned I, SourceLocation L) {
    if (Vars[I].IsCell)
      mayStore(Vars[I].Field, Vars[I].Object, L);
    else
      mayModify(Vars[I].D, L, Vars[I].Field);
  }
  void mayStore(const FieldDecl *F, std::string Object, SourceLocation L);
  void mayModify(const VarDecl *D, SourceLocation L,
                 const FieldDecl *Field = nullptr) {
    if (isSelf(D)) {
      mayStore(Field, "", L);
      return;
    }
    Mine.Modified.insert(D);
    if (D->isTypedConst()) // (what is passed as const may be the same one)
      notElidable("it changes the typed constant '" +
                  D->getName().Spelling.str() + "'");
    if (D->getOwner() == Cur)
      return;
    bool Any = false;
    for (const RoutineDecl::Contract &C : Cur->getContracts())
      if (C.Modifies) {
        Any = true;
        if (modified(C) == D)
          return;
      }
    if (Any)
      check("false",
            "changes '" + D->getName().Spelling.str() +
                "', which the modifies clause does not name",
            L, false);
  }

  /// Stores Term, a value of type From, in the variable.
  void store(unsigned I, const std::string &Term, const Values &From,
             SourceLocation L) {
    mayModify(I, L);
    assign(I, convert(Term, From, Vars[I].V, L));
  }

  /// The variable has some value of its type from here on.
  void forget(unsigned I) {
    if (Path == "false")
      return;
    written(I);
    if (Vars[I].IsSole) {
      setCurrent(I, "false");
      return;
    }
    // A local may hold any bits yet: it is of its type after if it was
    // before (stores are checked).
    Values V = Vars[I].V;
    const VarDecl *D = Vars[I].D;
    bool Maybe = V.Sort == "Int" && V.Bits == 0 && !Vars[I].IsLength &&
                 (unsetAtStart(D) || isSelf(D));
    std::string Old = current(I);
    std::string C = declare(baseName(I), Vars[I].Sort);
    if (V.Sort == "Int")
      assume(within(C, Maybe ? integerValues(64, true) : V));
    if (Maybe)
      assume(app("=>", within(Old, V), within(C, V)));
    if (const ArrayInfo &A = Vars[I].A; Opts.Strict && Vars[I].IsArray &&
        A.Static && partial(A.Elem) && unsetAtStart(D))
      assume(app("=>", elementsWithin(A, Old, ""), elementsWithin(A, C, "")));
    if (Path != "true") // (as it was where the call is not made)
      assume(app("=>", app("not", Path), app("=", C, Old)));
    setCurrent(I, C);
    writeBack(I);
  }

  Flow flow() const { return {Path, Now}; }
  std::string namedPath(const std::string &Term) {
    std::string P = declare("path", "Bool");
    assume(app("=", P, Term));
    return P;
  }
  void resume(const Flow &F) {
    Path = F.Path;
    Now = F.Now;
  }
  /// Control is where it came from any of Flows (no two at once).
  void join(llvm::ArrayRef<Flow> Flows);
  void loop(Stmt *S);
  void forLoop(ForStmt *S);

  const Reach &reachOf(RoutineDecl *F);
  void taken(const std::string &Name, const char *Does, const VarDecl *D,
             const FieldDecl *Field);
  bool apart(RoutineDecl *F, const std::string &Name, const VarDecl *D,
             const FieldDecl *Field, Receiver On);
  void passOn(RoutineDecl *F, Receiver On, bool Changing);
  void mayReach(const RoutineDecl *F);
  bool comesBack(RoutineDecl *F);
  bool leaves(RoutineDecl *F, const std::string &Name, const VarDecl *D,
              const FieldDecl *Field);
  /// (Text: where a string is wanted, what the result is.)
  void change(unsigned I, const std::string &Name, SourceLocation L);
  bool mayChange(const RoutineDecl *F, const std::string &Name, Receiver On,
                 bool New, SourceLocation L,
                 llvm::ArrayRef<unsigned> Fields = {});
  bool changesAny(FieldExpr *E, const std::string &Name, SourceLocation L);
  bool evaluate(Expr *E, Type *To);
  bool newObject(Expr *E);
  void raise(RaiseStmt *S);
  void mayRaise(const std::string &Name, SourceLocation L);
  void write(ProcCallStmt *S);
  void tryStmt(TryStmt *S);
  void leave(SourceLocation L);
  std::string invoke(RoutineDecl *Written, llvm::ArrayRef<Expr *> Args,
                     SourceLocation L, ArrayTerm *Text = nullptr,
                     Receiver On = Receiver::None,
                     std::vector<std::string> *Record = nullptr);
  std::string expand(RoutineDecl *F, const std::string &Name,
                     llvm::ArrayRef<Expr *> Args, SourceLocation L,
                     ArrayTerm *Text, Receiver On);
  bool looksInto(const RoutineDecl *F) const;
  bool lookInto(const RoutineDecl *F, const std::string &Name,
                SourceLocation L, ArrayTerm *Text, std::string &Result);
  /// The routines whose body cannot be encoded as the result of a call.
  std::vector<const RoutineDecl *> NotInto;
  bool Into = false; ///< in lookInto
  void calls(RoutineDecl *F) {
    if (!llvm::is_contained(R.Callees, F))
      R.Callees.push_back(F);
    if (Scouting && !llvm::is_contained(Mine.Calls, F))
      Mine.Calls.push_back(F);
  }
  std::vector<const RoutineDecl *> Expanding; ///< the functions being expanded
  /// Is what is being encoded computed when the program runs? Not in the
  /// `forall` of a clause, except in a function that the clause calls.
  bool runs() const {
    return Quantified.empty() || !InClause || !Expanding.empty();
  }
  static bool fits(const ArrayInfo &PA, const ArrayTerm &Arg,
                   const VarDecl *P);

  /// An arithmetic result in V's type: checked, or wrapped.
  std::string result(const std::string &Term, const Values &V,
                     const std::string &Message, SourceLocation L) {
    if (!runs()) // (the numbers of mathematics)
      return Term;
    if (!overflowChecks(L))
      return wrap(Term, V);
    check(within(Term, V), Message, L);
    return Term;
  }

  /// Term, which works on bits, as a new name for it with the Facts that are
  /// easier to reason about (V: its type); the solver is first asked without
  /// the rest. In a `forall` it depends on what that ranges over: as it is.
  std::string opaque(const std::string &Term, const Values &V,
                     llvm::function_ref<std::string(const std::string &)> Facts) {
    if (!Quantified.empty())
      return Term;
    std::string C = "bits." + std::to_string(Counters["bits"]++);
    Command D{Command::Define, C, "Int", 0, 0, 0, Term, {within(C, V)}};
    if (std::string F = Facts(C); !F.empty())
      D.Facts.push_back(F);
    R.Commands.push_back(D);
    return C;
  }

  std::string expr(Expr *E);
  /// E, the name of a whole array, as terms; false (reported) otherwise.
  bool array(Expr *E, ArrayTerm &T);
  bool dynValue(Expr *E, const ArrayTerm &To, ArrayTerm &T);
  /// An array: a variable's, or a dynamic or static one that a function returns.
  bool arrayValue(Expr *E, ArrayTerm &T);
  void setLength(ProcCallStmt *S);
  /// The index of an element of T, checked.
  std::string element(ArrayTerm &T, Expr *Index, SourceLocation L);
  /// The variables (arrays, strings, fields) that the expression has read and
  /// is to use after its next operands: a call there must not change them (O11).
  std::vector<unsigned> Reading;
  struct Reads {
    Encoder &E;
    std::vector<unsigned> &List;
    size_t Mark;
    explicit Reads(Encoder &E) : E(E), List(E.Reading), Mark(List.size()) {}
    ~Reads() { release(); }
    void release() { List.resize(Mark); }
    void add(int I) {
      if (I >= 0)
        List.push_back(static_cast<unsigned>(I));
    }
    void add(const ArrayTerm &T) {
      add(T.Index);
      add(T.Heap);
      add(T.Own);
    }
    /// (The field of an object: what it is a part of.)
    void addVar(unsigned I) {
      add(static_cast<int>(I));
      add(E.Vars[I].Heap);
      add(E.Vars[I].Own);
    }
  };
  std::string select(IndexExpr *E);
  std::string forAll(CallExpr *E);
  /// permutation(A, B): each value is in both arrays as often. The solver gets a
  /// function `count` of an array and its bounds, which gives how often each
  /// value is in it, and is told what each write of an element does to that:
  /// one less of the old value, one more of the new.
  std::string permutation(CallExpr *E);
  struct ElementWrite { ///< of the element K of Before, which gives After
    ArrayInfo A;
    std::string Before, After, Length, K, Value;
  };
  std::vector<ElementWrite> ElementWrites; ///< (told where a count is asked)
  llvm::SmallVector<std::string, 2> Counting; ///< the functions declared
  static std::string countOf(const ArrayInfo &A) {
    return A.Elem.Sort == "Int"    ? "count.Int"
           : A.Elem.Sort == "Bool" ? "count.Bool"
           : A.Elem.Sort == FP64   ? "count.Double"
           : A.Elem.Sort == FP32   ? "count.Single"
                                   : "";
  }
  std::string count(const ArrayInfo &A, const std::string &Array,
                    const std::string &Length);
  void counted(const ElementWrite &W);
  void assignArray(AssignStmt *A);
  /// E as a string of at most Capacity characters: a variable, a literal, a
  /// character, or what an operation or a function makes.
  bool stringValue(Expr *E, int64_t Capacity, ArrayTerm &T);
  bool stringTerm(Expr *E, ArrayTerm &T);
  void literalText(llvm::StringRef Text, ArrayTerm &T);
  static constexpr int64_t AnyLength = INT64_MAX;
  static constexpr size_t FewChars = 16; ///< told one by one
  /// Term is true, but hard to reason about (it ranges over characters): the
  /// solver is first asked without it.
  void assumeExact(const std::string &Term) {
    R.Commands.push_back({Command::Exact, Term, ""});
  }
  /// A name for the Integer Term, which is used more than once.
  std::string named(const std::string &Base, const std::string &Term) {
    if (!Quantified.empty() || Term.find(' ') == std::string::npos)
      return Term;
    std::string C = declare(Base, "Int");
    assume(app("=", C, Term));
    return C;
  }
  /// A new string of Length characters; false (reported) in a `forall`, where
  /// it depends on what that ranges over.
  bool newText(const std::string &Length, int64_t Capacity, ArrayTerm &T,
               SourceLocation L);
  void copyChars(const ArrayTerm &To, const std::string &At,
                 const ArrayTerm &From, const std::string &Start,
                 const std::string &Count);
  void mustFit(const std::string &Length);
  bool joined(const ArrayTerm &A, const ArrayTerm &B, bool Short, ArrayTerm &T,
              SourceLocation L);
  bool copied(llvm::ArrayRef<Expr *> Args, ArrayTerm &T, SourceLocation L);
  /// E, an integer.
  std::string wholeInt(Expr *E);
  /// Its value I as the LongInt that a string routine takes (S2).
  std::string asLongInt(Expr *E, const std::string &I);
  std::string longInt(Expr *E) { return asLongInt(E, wholeInt(E)); }
  static bool isLongInt(Expr *E);
  bool isText(Expr *E);
  std::string compareText(BinaryExpr *E);
  std::string position(CallExpr *E);
  std::string inSet(BinaryExpr *E);
  std::string truncated(const std::string &X, const Values &T, bool Round,
                        llvm::StringRef Name, SourceLocation At);
  void setText(const ArrayTerm &To, const ArrayTerm &From, SourceLocation L);
  void editText(ProcCallStmt *S, BuiltinKind Kind);
  /// Whether Base names a record variable, and that variable.
  VarDecl *recordName(Expr *Base);
  VarDecl *objectName(Expr *Base);
  bool assignObject(AssignStmt *A);
  bool assignOwned(AssignStmt *A);
  std::string idOf(const VarDecl *D) const;
  std::string pick(const std::string &Code, const std::vector<std::string> &Of,
                   const std::string &Else) const;
  void freeSubtree(const std::string &Code);
  void derefCheck(VarDecl *V, SourceLocation L);
  bool freeObject(IndirectCallStmt *S);
  bool nilTest(BinaryExpr *E, std::string &Out);
  /// The field of another object that E reads (o.F, or a property that is one),
  /// if fields of its type are followed; else null.
  FieldDecl *objectField(FieldExpr *E, bool Write = false) const;
  std::string pathText(Expr *E) const;
  bool atStart(Expr *E) const;
  std::string object(FieldExpr *E);
  std::string readField(FieldExpr *E, FieldDecl *F, const std::string &Object,
                        bool Length, int *OwnVar = nullptr);
  bool objectArray(FieldExpr *E, FieldDecl *F, ArrayTerm &T);
  int cell(FieldExpr *E, FieldDecl *F, const std::string &Object,
           const std::string &Now, const std::string &Length, int Own);
  int scalarPlace(FieldExpr *E, FieldDecl *F);
  bool place(Expr *E, ArrayTerm &T);
  bool ofObject(Expr *E);
  /// What a reason calls the field that E reads, or (Write) stores in.
  std::string fieldText(FieldExpr *E, bool Write) const;
  /// The variable E.f is, or -1.
  int field(FieldExpr *E, bool Write = false);
  std::string fieldValue(FieldExpr *E);
  void assignRecord(AssignStmt *A);
  void setRecord(VarDecl *To, SourceLocation At, Expr *Value);
  bool madeRecord(Expr *E, Type *T, std::vector<std::string> &Terms);
  void assignElement(AssignStmt *A, IndexExpr *Target);
  std::string binary(BinaryExpr *E);
  std::string realBinary(BinaryExpr *E, const std::string &L, const Values &LV,
                         const std::string &Rt, const Values &RV);
  std::string unary(UnaryExpr *E);
  std::string call(CallExpr *E);
  void stmt(Stmt *S);
  void branch(const std::string &Cond, Stmt *ThenS, Stmt *ElseS, const CaseStmt *Case,
              const std::string &Sel, size_t Next);
  void caseArms(const CaseStmt *K, const std::string &Sel, size_t Next);
  void caseStmt(const CaseStmt *K);
  void call(ProcCallStmt *S);
  std::optional<int64_t> sizeOf(Type *T);
  bool bytes(Expr *E, ArrayTerm &T, std::string &Start, std::string &Room,
             int64_t &Size, bool Write);
  std::string overwrite(const ArrayTerm &T, const std::string &Start,
                        const std::string &N, const std::string &With,
                        const std::string &From, const std::string &FromStart);
  void fillChar(ProcCallStmt *S);
  void moveBytes(ProcCallStmt *S);
  /// The variable an assignment or Inc writes, or -1.
  int target(Expr *E);
  void ensures(SourceLocation L);
};

std::string Encoder::expr(Expr *E) {
  if (failed())
    return "0";
  if (E->getConversion() || E->getLoweredCode()) {
    unsupported("a user-defined conversion", E->getBeginLoc());
    return "0";
  }
  if (auto *P = llvm::dyn_cast<ParenExpr>(E))
    return expr(P->getInner());
  if (auto *I = llvm::dyn_cast<IntegerLiteralExpr>(E))
    return unum(I->getValue());
  if (llvm::isa<NilExpr>(E))
    return "0";
  if (auto *R = llvm::dyn_cast<RealLiteralExpr>(E)) {
    if (std::string Sort = valuesOf(E->getType()).Sort; isFloat(Sort))
      return fpLiteral(R->getValue(), Sort);
    unsupported("a real number of this type", E->getBeginLoc());
    return "0";
  }
  if (auto *S = llvm::dyn_cast<StringLiteralExpr>(E)) {
    if (S->isCharLiteral() && E->getType()->isChar())
      return unum(static_cast<unsigned char>(S->getValue()[0]));
    unsupported("a string", E->getBeginLoc());
    return "0";
  }
  llvm::ArrayRef<Expr *> Args;
  Receiver On;
  if (RoutineDecl *M = methodOf(E, Args, On))
    return invoke(M, Args, E->getBeginLoc(), nullptr, On);
  if (FieldDecl *F = namedField(E, /*Write=*/false)) {
    int I = selfField(F, F->getName(), E->getBeginLoc());
    return I < 0 ? "0" : current(static_cast<unsigned>(I));
  }
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
    Decl *D = N->getDecl();
    if (auto *F = llvm::dyn_cast_or_null<RoutineDecl>(D);
        F && !N->getWith() && !valuesOf(E->getType()).Sort.empty())
      return invoke(F, {}, E->getBeginLoc());
    if (auto *C = llvm::dyn_cast_or_null<ConstDecl>(D)) {
      const ConstValue &V = C->getValue();
      if (V.K == ConstValue::Ordinal && !valuesOf(E->getType()).Sort.empty()) {
        if (E->getType()->getBase()->isBoolean())
          return V.Int ? "true" : "false";
        return num(V.Int);
      }
      if (std::string Sort = valuesOf(E->getType()).Sort;
          V.K == ConstValue::Real && isFloat(Sort))
        return fpLiteral(V.RealVal, Sort);
    }
    if (auto *V = llvm::dyn_cast_or_null<VarDecl>(D); V && !N->getWith()) {
      if (auto It = Names.find(V); It != Names.end())
        return It->second;
      if (auto It = Bound.find(V); It != Bound.end())
        return It->second;
      if (selfOf(V))
        return selfValue();
      int I = variable(V, E->getBeginLoc());
      if (I < 0)
        return "0";
      if (InEnsures && !InOld && V->getOwner() == Cur &&
          V->getVarKind() == VarDecl::ValueParam)
        ParamsRead.insert(static_cast<unsigned>(I));
      return current(static_cast<unsigned>(I));
    }
    unsupported("'" + N->getName().Spelling.str() + "': " + exprText(E),
                E->getBeginLoc());
    return "0";
  }
  if (auto *X = llvm::dyn_cast<IndexExpr>(E))
    return select(X);
  if (auto *F = llvm::dyn_cast<FieldExpr>(E))
    return fieldValue(F);
  if (auto *B = llvm::dyn_cast<BinaryExpr>(E))
    return binary(B);
  if (auto *U = llvm::dyn_cast<UnaryExpr>(E))
    return unary(U);
  if (auto *C = llvm::dyn_cast<CallExpr>(E))
    return call(C);
  unsupported("this expression: " + exprText(E), E->getBeginLoc());
  return "0";
}

bool Encoder::array(Expr *E, ArrayTerm &T) {
  T = ArrayTerm();
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  // a[i] of an array of arrays: a row
  if (auto *X = llvm::dyn_cast<IndexExpr>(E);
      X && !X->getProperty() && !E->getConversion()) {
    if (!array(X->getBase(), T))
      return false;
    if (T.A.Inner.empty()) {
      unsupported("this array: " + exprText(E), E->getBeginLoc());
      return false;
    }
    std::string K = element(T, X->getIndex(), X->getIndex()->getBeginLoc());
    if (failed())
      return false;
    T.Term = app("select", T.Term, K);
    T.Length.clear();
    T.Path.push_back(K);
    T.A = T.A.row();
    return true;
  }
  VarDecl *V = nullptr;
  int I = -1;
  if (FieldDecl *F = namedField(E, /*Write=*/true);
      F && F == namedField(E, /*Write=*/false)) { // (of Self)
    if (E->getConversion() || !selfArray(F->getType(), T.A)) {
      unsupported("this array: " + exprText(E), E->getBeginLoc());
      return false;
    }
    T.D = V = Cur->getSelfVar();
    I = selfField(F, F->getName(), E->getBeginLoc());
  } else if (auto *F = llvm::dyn_cast<FieldExpr>(E)) { // r.f
    V = recordName(F->getBase());
    if (FieldDecl *Of = V || E->getConversion() ? nullptr : objectField(F);
        Of && selfArray(Of->getType(), T.A))
      return objectArray(F, Of, T);
    if (!V || !F->getFieldDecl() || E->getConversion() ||
        !fieldArray(F->getFieldDecl()->getType(), T.A)) {
      unsupported("this array: " + exprText(E), E->getBeginLoc());
      return false;
    }
    T.D = V;
    if (auto It = BoundField.find({V, followed(V->getType(), F->getFieldDecl())});
        It != BoundField.end()) {
      T.Term = It->second;
      return true;
    }
    I = field(F);
  } else {
    auto *N = llvm::dyn_cast<NameRefExpr>(E);
    V = N ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl()) : nullptr;
    if (!V || N->getWith() || !arrayOf(V->getType(), T.A) ||
        E->getConversion()) {
      unsupported("this array: " + exprText(E), E->getBeginLoc());
      return false;
    }
    T.D = V;
    if (auto It = Bound.find(V); It != Bound.end()) {
      T.Shared = T.A.Dyn;
      T.Term = It->second;
      T.Length = BoundLength.lookup(V);
      return true;
    }
    I = variable(V, E->getBeginLoc());
  }
  if (I < 0)
    return false;
  T.Index = I;
  T.Shared = T.A.Dyn && !sole(I);
  T.Term = current(static_cast<unsigned>(I));
  if (int Length = Vars[static_cast<unsigned>(I)].Length; Length >= 0)
    T.Length = current(static_cast<unsigned>(Length));
  if (InEnsures && !InOld && V->getOwner() == Cur && !isSelf(V) &&
      V->getVarKind() == VarDecl::ValueParam) {
    ParamsRead.insert(static_cast<unsigned>(I));
    if (Vars[static_cast<unsigned>(I)].Length >= 0)
      ParamsRead.insert(
          static_cast<unsigned>(Vars[static_cast<unsigned>(I)].Length));
  }
  return true;
}

std::string Encoder::element(ArrayTerm &T, Expr *Index, SourceLocation L) {
  Values IV = valuesOf(Index->getType());
  if (IV.Sort != "Int") {
    unsupported("this index", Index->getBeginLoc());
    return "0";
  }
  // (a string may be read before the index, and so may where a dynamic array
  // is; the elements of an array are read after it)
  Reads Held(*this);
  if (T.A.String)
    Held.add(T);
  else if (T.Heap >= 0) // (what was read of an object is not read again)
    Held.add(T);
  else if (T.A.Dyn && T.Index >= 0)
    Held.add(Vars[static_cast<unsigned>(T.Index)].Length);
  std::string K = expr(Index);
  if (failed())
    return "0";
  if (T.Index >= 0 && !T.A.String) {
    T.Term = current(static_cast<unsigned>(T.Index));
    for (const std::string &Row : T.Path)
      T.Term = app("select", T.Term, Row);
  }
  std::string In =
      T.A.String ? app("and", app("<=", "1", K), app("<=", K, T.Length))
      : T.A.Static
          ? app("and", app("<=", range(T.A.Lo, T.A.Hi).Lo, K),
                app("<=", K, range(T.A.Lo, T.A.Hi).Hi))
          : app("and", app("<=", "0", K), app("<", K, T.Length));
  check(In, "index out of range", L);
  return K;
}

std::string Encoder::select(IndexExpr *E) {
  if (E->getProperty()) {
    unsupported("a property", E->getBeginLoc());
    return "0";
  }
  ArrayTerm T;
  Type *Base = E->getBase()->getType(); // (null in a generic routine)
  if (isText(E->getBase()) || (Base && Base->isStringLiteral())
          ? !stringValue(E->getBase(), AnyLength, T)
          : !array(E->getBase(), T))
    return "0";
  std::string K = element(T, E->getIndex(), E->getIndex()->getBeginLoc());
  if (failed())
    return "0";
  if (!T.A.Inner.empty()) { // (a row, where a number is wanted)
    unsupported("this array: " + exprText(E), E->getBeginLoc());
    return "0";
  }
  std::string Sel = app("select", T.Term, K);
  // An element holds a value of its type (a local array's may not yet; what is
  // in a string is a byte).
  bool Local =
      !T.A.String &&
      (T.D ? (isSelf(T.D) ? Cur->isConstructor() : unsetAtStart(T.D))
           : T.Own >= 0 && Cur->isConstructor());
  if (T.A.Elem.Sort == "Int" && (T.A.Elem.Bits || !Local) && Path != "false") {
    if (Quantified.empty())
      assume(implies(Path, within(Sel, T.A.Elem)));
    else if (runs()) // (for the checks that follow, for this index)
      Path = both(Path, within(Sel, T.A.Elem));
  }
  return Sel;
}

/// contract.forall(i, Lo, Hi, P)
std::string Encoder::forAll(CallExpr *E) {
  llvm::ArrayRef<Expr *> Args = E->getArgs();
  auto *V = llvm::cast<VarDecl>(
      llvm::cast<NameRefExpr>(Args[0])->getDecl());
  std::string Lo = expr(Args[1]);
  std::string Hi = expr(Args[2]);
  if (failed())
    return "true";
  if (runs()) { // (its bounds are Integers)
    Lo = convert(Lo, valuesOf(Args[1]->getType()), valuesOf(V->getType()),
                 Args[1]->getBeginLoc());
    Hi = convert(Hi, valuesOf(Args[2]->getType()), valuesOf(V->getType()),
                 Args[2]->getBeginLoc());
  }
  std::string Base = V->getName().Name.str();
  std::string Name = Base + "." + std::to_string(Counters[Base]++);
  std::string Range = app("and", app("<=", Lo, Name), app("<=", Name, Hi));
  Names[V] = Name;
  Quantified.push_back({Name, Range});
  // (inside, checks are about every value of the name)
  std::string Outer = Path;
  std::string Body = expr(Args[3]);
  Path = Outer;
  Quantified.pop_back();
  Names.erase(V);
  return "(forall ((" + Name + " Int)) (=> " + Range + " " + Body + "))";
}

void Encoder::assignElement(AssignStmt *A, IndexExpr *Target) {
  // (the value first, as the compiled program does)
  std::string V = expr(A->getValue());
  if (failed())
    return;
  if (Target->getProperty()) {
    unsupported("assigning to this: " + exprText(Target), Target->getBeginLoc());
    return;
  }
  ArrayTerm T;
  if (!place(Target->getBase(), T))
    return;
  if (T.Shared) { // (another variable may be the same array)
    unsupported("writing an element of a dynamic array",
                Target->getBeginLoc());
    return;
  }
  std::string K =
      element(T, Target->getIndex(), Target->getIndex()->getBeginLoc());
  if (failed())
    return;
  if (T.Index < 0) {
    unsupported("assigning to this: " + exprText(Target), Target->getBeginLoc());
    return;
  }
  unsigned I = static_cast<unsigned>(T.Index);
  if (Vars[I].A.Dyn && !sole(T.Index)) { // (a call in the index)
    unsupported("writing an element of a dynamic array",
                Target->getBeginLoc());
    return;
  }
  mayModify(I, Target->getBeginLoc());
  std::string Value = convert(V, valuesOf(A->getValue()->getType()), T.A.Elem,
                              A->getValue()->getBeginLoc());
  ElementWrite W{T.A, T.Term, "", T.Length, K, Value};
  std::vector<std::string> Row = T.Path;
  T.Path.push_back(K);
  if (Path == "false")
    return;
  assign(I, put(current(I), T.Path, 0, Value));
  if (T.A.String || !T.A.Inner.empty() || countOf(T.A).empty())
    return;
  W.After = current(I);
  for (const std::string &Index : Row)
    W.After = app("select", W.After, Index);
  if (llvm::is_contained(Counting, countOf(T.A)))
    counted(W);
  else
    ElementWrites.push_back(std::move(W));
}

std::string Encoder::count(const ArrayInfo &A, const std::string &Array,
                           const std::string &Length) {
  if (A.Static)
    return "(" + countOf(A) + " " + Array + " " + range(A.Lo, A.Hi).Lo + " " +
           range(A.Lo, A.Hi).Hi + ")";
  return "(" + countOf(A) + " " + Array + " 0 (- " + Length + " 1))";
}

void Encoder::counted(const ElementWrite &W) {
  std::string Counts = "(Array " + W.A.Elem.Sort + " Int)";
  std::string Old = app("select", W.Before, W.K);
  std::string Was = count(W.A, W.Before, W.Length);
  std::string Less = declare("counts", Counts);
  assume(app("=", Less,
             "(store " + Was + " " + Old + " (- " + app("select", Was, Old) +
                 " 1))"));
  std::string In =
      W.A.Static ? app("and", app("<=", range(W.A.Lo, W.A.Hi).Lo, W.K),
                       app("<=", W.K, range(W.A.Lo, W.A.Hi).Hi))
                 : app("and", app("<=", "0", W.K), app("<", W.K, W.Length));
  assume(implies(In, app("=", count(W.A, W.After, W.Length),
                         "(store " + Less + " " + W.Value + " (+ " +
                             app("select", Less, W.Value) + " 1))")));
}

std::string Encoder::permutation(CallExpr *E) {
  ArrayTerm T[2];
  for (int I = 0; I < 2; ++I) {
    Expr *A = E->getArgs()[I];
    while (auto *P = llvm::dyn_cast<ParenExpr>(A))
      A = P->getInner();
    bool OK;
    if (auto *U = llvm::dyn_cast<UnaryExpr>(A); U && U->getOp() == UnaryOp::Old) {
      State Saved = Now;
      Now = OldState;
      Bound.swap(OldBound);
      BoundLength.swap(OldBoundLength);
      BoundField.swap(OldBoundField);
      bool Was = InOld;
      InOld = true;
      OK = array(U->getOperand(), T[I]);
      InOld = Was;
      Bound.swap(OldBound);
      BoundLength.swap(OldBoundLength);
      BoundField.swap(OldBoundField);
      Now = Saved;
    } else {
      OK = array(A, T[I]);
    }
    if (!OK)
      return "true";
  }
  if (!Quantified.empty()) {
    unsupported("a 'permutation' in a 'forall'", E->getBeginLoc());
    return "true";
  }
  std::string Fn = countOf(T[0].A);
  if (Fn.empty() || !T[0].A.Inner.empty() || !T[1].A.Inner.empty()) {
    unsupported("a 'permutation' of these elements", E->getBeginLoc());
    return "true";
  }
  if (!llvm::is_contained(Counting, Fn)) {
    const std::string &Elem = T[0].A.Elem.Sort;
    R.Commands.push_back({Command::Function, Fn,
                          "((Array Int " + Elem + ") Int Int) (Array " + Elem +
                              " Int)"});
    Counting.push_back(Fn);
    for (const ElementWrite &W : ElementWrites)
      if (countOf(W.A) == Fn)
        counted(W);
  }
  auto Size = [](const ArrayTerm &A) {
    return A.A.Static ? num(A.A.Hi - A.A.Lo + 1) : A.Length;
  };
  return app("and", app("=", Size(T[0]), Size(T[1])),
             app("=", count(T[0].A, T[0].Term, T[0].Length),
                 count(T[1].A, T[1].Term, T[1].Length)));
}

void Encoder::literalText(llvm::StringRef Text, ArrayTerm &T) {
  T.A.Capacity = static_cast<int64_t>(Text.size());
  T.Term = declare("literal", T.A.sort());
  for (size_t I = 0; I < Text.size(); ++I) {
    T.Chars.push_back(unum(static_cast<unsigned char>(Text[I])));
    T.Term =
        "(store " + T.Term + " " + unum(I + 1) + " " + T.Chars.back() + ")";
  }
  T.Known = true;
  T.Length = unum(Text.size());
}

bool Encoder::newText(const std::string &Length, int64_t Capacity,
                      ArrayTerm &T, SourceLocation L) {
  if (!Quantified.empty()) {
    unsupported("a string made in a 'forall'", L);
    return false;
  }
  T = ArrayTerm();
  T.A.String = true;
  T.A.Elem = characters(255);
  T.A.Capacity = Capacity;
  T.Term = declare("text", T.A.sort());
  T.Length = named("text.len", Length);
  return true;
}

/// To[At..] is Count characters of From, from Start on (all from 1).
void Encoder::copyChars(const ArrayTerm &To, const std::string &At,
                        const ArrayTerm &From, const std::string &Start,
                        const std::string &Count) {
  if (int64_t Few; constantTerm(Count, Few) &&
                   Few <= static_cast<int64_t>(FewChars)) {
    for (int64_t I = 0; I < Few; ++I)
      assume(app("=", app("select", To.Term, folded(app("+", At, num(I)))),
                 app("select", From.Term, folded(app("+", Start, num(I))))));
    return;
  }
  std::string Place = At == Start ? "pas_i"
                                  : app("+", app("-", "pas_i", At), Start);
  std::string Sel = app("select", To.Term, "pas_i");
  assumeExact("(forall ((pas_i Int)) (! (=> " +
              app("and", app("<=", At, "pas_i"),
                  app("<", "pas_i", app("+", At, Count))) +
              " " + app("=", Sel, app("select", From.Term, Place)) +
              ") :pattern (" + Sel + ")))");
}

/// A string of more characters than a LongInt counts stops the program, as
/// when there is no memory for it (S5).
void Encoder::mustFit(const std::string &Length) {
  if (int64_t N; !InClause && !constantTerm(Length, N))
    assume(implies(Path, app("<=", Length, "2147483647")));
}

/// A + B; Short: cut to 255 characters.
bool Encoder::joined(const ArrayTerm &A, const ArrayTerm &B, bool Short,
                     ArrayTerm &T, SourceLocation L) {
  if (A.Known && A.Chars.empty()) {
    T = B;
    return true;
  }
  std::string Length = folded(app("+", A.Length, B.Length));
  int64_t Most = Short ? 255 : 2147483647;
  int64_t Capacity = std::min(Most, A.A.Capacity + B.A.Capacity);
  bool Cut = Short && A.A.Capacity + B.A.Capacity > Most;
  if (B.Known && B.Chars.size() <= FewChars) { // (after what A has)
    T = A;
    T.D = nullptr;
    T.Index = T.Heap = T.Own = -1;
    T.Known = A.Known;
    for (size_t I = 0; I < B.Chars.size(); ++I) {
      T.Term = "(store " + T.Term + " " +
               folded(app("+", A.Length, unum(I + 1))) + " " + B.Chars[I] + ")";
      if (A.Known)
        T.Chars.push_back(B.Chars[I]);
    }
    T.A.Capacity = Capacity;
    T.Length = named("text.len", Cut ? "(ite (<= " + Length + " 255) " +
                                           Length + " 255)"
                                     : Length);
  } else {
    if (!newText(Cut ? "(ite (<= " + Length + " 255) " + Length + " 255)"
                     : Length,
                 Capacity, T, L))
      return false;
    copyChars(T, "1", A, "1", A.Length);
    copyChars(T, folded(app("+", A.Length, "1")), B, "1", B.Length);
  }
  if (!Short)
    mustFit(T.Length);
  return true;
}

std::string Encoder::wholeInt(Expr *E) {
  if (valuesOf(E->getType()).Sort != "Int") {
    unsupported("this argument", E->getBeginLoc());
    return "0";
  }
  std::string V = expr(E);
  return failed() ? "0" : folded(V);
}

bool Encoder::isLongInt(Expr *E) {
  Values From = valuesOf(E->getType()), To = integerValues(32, true);
  return From.Min >= To.Min && From.Max <= To.Max;
}

std::string Encoder::asLongInt(Expr *E, const std::string &I) {
  return failed() || isLongInt(E) ? I : wrap(I, integerValues(32, true));
}

/// How many characters there are from Index on (from 1) in a string of Length,
/// of the Count asked for; 0 if Index is after the end.
static std::string available(const std::string &Length,
                             const std::string &Index,
                             const std::string &Count) {
  std::string Rest = folded(app("+", app("-", Length, Index), "1"));
  return "(ite (or (<= " + Count + " 0) (> " + Index + " " + Length +
         ")) 0 (ite (<= " + Count + " " + Rest + ") " + Count + " " + Rest +
         "))";
}

/// Copy(s, i, n) (S2)
bool Encoder::copied(llvm::ArrayRef<Expr *> Args, ArrayTerm &T,
                     SourceLocation L) {
  ArrayTerm S;
  if (!stringValue(Args[0], AnyLength, S))
    return false;
  Reads Held(*this);
  Held.add(S);
  std::string I = longInt(Args[1]);
  std::string N = longInt(Args[2]);
  if (failed())
    return false;
  if (int64_t From; constantTerm(I, From))
    I = From < 1 ? "1" : I;
  else
    I = named("text.at", "(ite (< " + I + " 1) 1 " + I + ")");
  N = named("text.count", N);
  if (!newText(available(S.Length, I, N), S.A.Capacity, T, L))
    return false;
  if (I == "1") // (the same characters, fewer of them)
    T.Term = S.Term;
  else
    copyChars(T, "1", S, I, T.Length);
  return true;
}

bool Encoder::stringTerm(Expr *E, ArrayTerm &T) {
  Expr *In = E;
  while (auto *P = llvm::dyn_cast<ParenExpr>(In))
    In = P->getInner();
  T = ArrayTerm();
  T.A.String = true;
  T.A.Elem = characters(255);
  if (In->getConversion() || In->getLoweredCode()) {
    unsupported("a user-defined conversion", E->getBeginLoc());
    return false;
  }
  if (auto *S = llvm::dyn_cast<StringLiteralExpr>(In);
      S && !S->isWideCharLiteral()) {
    literalText(S->getValue(), T);
    return true;
  }
  ArrayInfo Info;
  bool Text = arrayOf(In->getType(), Info) && Info.String;
  auto *Bin = llvm::dyn_cast<BinaryExpr>(In);
  NameRefExpr *Name = Bin ? Bin->getConstRef() : llvm::dyn_cast<NameRefExpr>(In);
  if (auto *C = Name ? llvm::dyn_cast_or_null<ConstDecl>(Name->getDecl())
                     : nullptr;
      C && C->getValue().K == ConstValue::String &&
      (Text || valuesOf(In->getType()).Sort.empty())) {
    literalText(C->getValue().Str, T);
    return true;
  }
  if (E->getType() && E->getType()->isChar()) {
    std::string C = expr(E);
    if (failed())
      return false;
    T.A.Capacity = 1;
    T.Term = "(store " + declare("literal", T.A.sort()) + " 1 " + C + ")";
    T.Length = "1";
    T.Known = true;
    T.Chars.push_back(C);
    return true;
  }
  if (Bin && Text && Bin->getOp() == BinaryOp::Add && !Bin->getOperator() &&
      !Bin->getConstRef()) {
    ArrayTerm A, B;
    Reads Held(*this);
    if (!stringValue(Bin->getLHS(), AnyLength, A))
      return false;
    Held.add(A);
    return stringValue(Bin->getRHS(), AnyLength, B) &&
           joined(A, B, !In->getType()->isAnsiString(), T, Bin->getOpLoc());
  }
  llvm::ArrayRef<Expr *> Args;
  Receiver On;
  if (RoutineDecl *M = Text ? methodOf(In, Args, On) : nullptr) {
    invoke(M, Args, In->getBeginLoc(), &T, On);
    return !failed();
  }
  auto *Call = llvm::dyn_cast<CallExpr>(In);
  if (auto *F = llvm::dyn_cast_or_null<RoutineDecl>(
          Call ? Call->getDecl() : Name ? Name->getDecl() : nullptr);
      F && Text && !(Call ? Call->getWith() : Name->getWith())) {
    invoke(F, Call ? Call->getArgs() : llvm::ArrayRef<Expr *>(),
           In->getBeginLoc(), &T);
    return !failed();
  }
  if (auto *B = llvm::dyn_cast_or_null<BuiltinDecl>(Call ? Call->getDecl()
                                                         : nullptr);
      B && Text) {
    if (B->getBuiltinKind() == BuiltinKind::Copy)
      return copied(Call->getArgs(), T, In->getBeginLoc());
    if (B->getBuiltinKind() == BuiltinKind::Concat) {
      Reads Held(*this);
      for (size_t K = 0; K < Call->getArgs().size(); ++K) {
        ArrayTerm Next, So = T;
        if (!stringValue(Call->getArgs()[K], AnyLength, Next))
          return false;
        Held.add(Next);
        if (K == 0)
          T = Next;
        else if (!joined(So, Next, !In->getType()->isAnsiString(), T,
                         In->getBeginLoc()))
          return false;
      }
      return true;
    }
  }
  return array(E, T);
}

bool Encoder::stringValue(Expr *E, int64_t Capacity, ArrayTerm &T) {
  if (failed() || !stringTerm(E, T))
    return false;
  if (!T.A.String) {
    unsupported("this string", E->getBeginLoc());
    return false;
  }
  if (T.A.Capacity > Capacity) {
    unsupported("a string that may be cut to fit", E->getBeginLoc());
    return false;
  }
  return true;
}

/// Is E a string, or what is taken as one beside a string?
bool Encoder::isText(Expr *E) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  ArrayInfo Info;
  return arrayOf(E->getType(), Info) && Info.String;
}

/// A comparison of strings (S1).
std::string Encoder::compareText(BinaryExpr *E) {
  ArrayTerm A, B;
  Reads Held(*this);
  if (!stringValue(E->getLHS(), AnyLength, A))
    return "0";
  Held.add(A);
  if (!stringValue(E->getRHS(), AnyLength, B))
    return "0";
  BinaryOp Op = E->getOp();
  if (Op == BinaryOp::Eq || Op == BinaryOp::Ne) {
    std::string Same;
    if (A.Known || B.Known) {
      const ArrayTerm &Text = A.Known ? A : B, &Other = A.Known ? B : A;
      Same = app("=", Other.Length, unum(Text.Chars.size()));
      if (!Text.Chars.empty()) {
        Same = "(and " + Same;
        for (size_t I = 0; I < Text.Chars.size(); ++I)
          Same += " " + app("=",
                            Other.Known && I < Other.Chars.size()
                                ? Other.Chars[I]
                                : app("select", Other.Term, unum(I + 1)),
                            Text.Chars[I]);
        Same += ")";
      }
    } else {
      std::string K = "pas_i." + std::to_string(Counters["pas_i"]++);
      std::string Exact =
          app("and", app("=", A.Length, B.Length),
              "(forall ((" + K + " Int)) (=> " +
                  app("and", app("<=", "1", K), app("<=", K, A.Length)) + " " +
                  app("=", app("select", A.Term, K),
                      app("select", B.Term, K)) +
                  "))");
      if (!Quantified.empty()) {
        Same = Exact;
      } else {
        Same = declare("same", "Bool");
        assume(app("=>", Same, app("=", A.Length, B.Length)));
        assume(app("=>", app("and", app("=", A.Length, "0"),
                             app("=", B.Length, "0")),
                   Same));
        assumeExact(app("=", Same, Exact));
      }
    }
    return Op == BinaryOp::Eq ? Same : app("not", Same);
  }
  if (!Quantified.empty()) {
    unsupported(std::string("'") + getOpSpelling(Op) +
                    "' of strings in a 'forall'",
                E->getOpLoc());
    return "0";
  }
  // How many characters they start with alike; the next one decides.
  std::string N = declare("alike", "Int");
  std::string Next = app("+", N, "1");
  std::string NA = app("select", A.Term, Next), NB = app("select", B.Term, Next);
  std::string EndA = app("=", N, A.Length), EndB = app("=", N, B.Length);
  assume(app("and", app("<=", "0", N),
             app("and", app("<=", N, A.Length), app("<=", N, B.Length))));
  assume("(or " + EndA + " " + EndB + " " + app("not", app("=", NA, NB)) + ")");
  assume(app("or", EndA, within(NA, characters(255))));
  assume(app("or", EndB, within(NB, characters(255))));
  assumeExact("(forall ((pas_i Int)) (=> " +
              app("and", app("<=", "1", "pas_i"), app("<=", "pas_i", N)) + " " +
              app("=", app("select", A.Term, "pas_i"),
                  app("select", B.Term, "pas_i")) +
              "))");
  bool Swap = Op == BinaryOp::Gt || Op == BinaryOp::Le;
  if (Swap) {
    std::swap(EndA, EndB);
    std::swap(NA, NB);
  }
  // (the first ends and the second does not, or its next character is less)
  std::string Less = app("and", app("not", EndB),
                         app("or", EndA, app("<", NA, NB)));
  return Op == BinaryOp::Lt || Op == BinaryOp::Gt ? Less : app("not", Less);
}

/// Pos(a, b) (S2)
std::string Encoder::position(CallExpr *E) {
  ArrayTerm Sub, S;
  Reads Held(*this);
  if (!stringValue(E->getArgs()[0], AnyLength, Sub))
    return "0";
  Held.add(Sub);
  if (!stringValue(E->getArgs()[1], AnyLength, S))
    return "0";
  if (Sub.Known && Sub.Chars.empty())
    return "0";
  if (!Quantified.empty()) {
    unsupported("'Pos' in a 'forall'", E->getBeginLoc());
    return "0";
  }
  std::string P = declare("pos", "Int");
  // the last place where it can be
  std::string Last =
      named("pos.last", folded(app("-", app("+", S.Length, "1"), Sub.Length)));
  assume(app("or", app("=", P, "0"),
             app("and", app("<=", "1", Sub.Length),
                 app("and", app("<=", "1", P), app("<=", P, Last)))));
  bool Few = Sub.Known && Sub.Chars.size() <= FewChars;
  auto At = [&](const std::string &Place) { // it is there
    if (!Few)
      return "(forall ((pas_j Int)) (=> (and (<= 1 pas_j) (<= pas_j " +
             Sub.Length + ")) " +
             app("=",
                 app("select", S.Term, app("-", app("+", Place, "pas_j"), "1")),
                 app("select", Sub.Term, "pas_j")) +
             "))";
    std::string All = Sub.Chars.size() > 1 ? "(and" : "";
    for (size_t I = 0; I < Sub.Chars.size(); ++I)
      All += (Sub.Chars.size() > 1 ? " " : "") +
             app("=",
                 app("select", S.Term, I ? app("+", Place, unum(I)) : Place),
                 Sub.Chars[I]);
    return All + (Sub.Chars.size() > 1 ? ")" : "");
  };
  std::string Found = app("=>", app("not", app("=", P, "0")), At(P));
  if (Few)
    assume(Found);
  else
    assumeExact(Found);
  assumeExact("(forall ((pas_i Int)) (=> (and (<= 1 " + Sub.Length +
              ") (<= 1 pas_i) (<= pas_i " + Last + ") (or (= " + P +
              " 0) (< pas_i " + P + "))) " + app("not", At("pas_i")) + "))");
  return P;
}

/// x in [a, b..c], of constants: those that are not 0..255 are not in it.
std::string Encoder::inSet(BinaryExpr *E) {
  auto *Set = llvm::dyn_cast<SetCtorExpr>(E->getRHS());
  Values V = valuesOf(E->getLHS()->getType());
  if (!Set || V.Sort != "Int") {
    unsupported(Set ? "'in' of this type" : "'in' of a set that is not written "
                                            "there",
                E->getOpLoc());
    return "0";
  }
  std::string X = expr(E->getLHS());
  std::string Any;
  size_t Count = 0;
  for (const SetElement &El : Set->getElements()) {
    int64_t Lo, Hi;
    std::string First = folded(expr(El.Lo));
    std::string Last = El.Hi ? folded(expr(El.Hi)) : First;
    if (failed())
      return "0";
    if (!constantTerm(First, Lo) || !constantTerm(Last, Hi)) {
      unsupported("'in' of a set with an element that is not a constant",
                  El.Lo->getBeginLoc());
      return "0";
    }
    Lo = std::max<int64_t>(Lo, 0);
    Hi = std::min<int64_t>(Hi, 255);
    if (Lo > Hi)
      continue;
    Any += " " + (Lo == Hi ? app("=", "pas_x", num(Lo))
                           : app("and", app("<=", num(Lo), "pas_x"),
                                 app("<=", "pas_x", num(Hi))));
    ++Count;
  }
  if (failed())
    return "0";
  if (!Count)
    return "false";
  return "(let ((pas_x " + X + "))" + (Count > 1 ? " (or" + Any + ")" : Any) +
         ")";
}

/// The string variable To gets From.
void Encoder::setText(const ArrayTerm &To, const ArrayTerm &From,
                      SourceLocation L) {
  if (To.Index < 0 || !To.Path.empty()) {
    unsupported("assigning to this: a string", L);
    return;
  }
  unsigned I = static_cast<unsigned>(To.Index);
  mayModify(I, L);
  assign(I, From.Term);
  assign(static_cast<unsigned>(Vars[I].Length), From.Length);
}

/// SetLength(s, n), Delete(s, i, n) and Insert(a, s, i) (S2, S5)
void Encoder::editText(ProcCallStmt *S, BuiltinKind Kind) {
  llvm::ArrayRef<Expr *> Args = S->getArgs();
  SourceLocation At = S->getBeginLoc();
  bool Insert = Kind == BuiltinKind::Insert;
  Expr *Var = Args[Insert ? 1 : 0];
  if (Kind == BuiltinKind::SetLength && Args.size() == 2 &&
      llvm::isa_and_nonnull<DynArrayType>(Var->getType())) {
    setLength(S);
    return;
  }
  if (!isText(Var) || (Kind == BuiltinKind::SetLength && Args.size() != 2)) {
    unsupported("'" + S->getCallee().Spelling.str() +
                    "' of this type: " + typeText(Var->getType()),
                At);
    return;
  }
  ArrayTerm From, Old, New;
  Reads Held(*this);
  if (Insert && !stringValue(Args[0], AnyLength, From))
    return;
  Held.add(From);
  // (the object first, as the compiled program does)
  const bool Object = ofObject(Var);
  if (Object && !place(Var, Old))
    return;
  Held.add(Old);
  std::string I = Kind == BuiltinKind::SetLength ? wholeInt(Args[1])
                                                 : longInt(Args[Insert ? 2 : 1]);
  std::string N = Kind == BuiltinKind::Delete ? longInt(Args[2]) : "";
  if (failed() || (!Object && !array(Var, Old)))
    return;
  int64_t Capacity = Old.A.Capacity;
  std::string Sel;
  auto Characters = [&](const std::string &Length, const std::string &Value) {
    Sel = app("select", New.Term, "pas_i");
    assumeExact("(forall ((pas_i Int)) (! (=> (and (<= 1 pas_i) (<= pas_i " +
                Length + ")) (= " + Sel + " " + Value + ")) :pattern (" + Sel +
                ")))");
  };
  std::string Same = app("select", Old.Term, "pas_i");
  if (Kind == BuiltinKind::SetLength) {
    int64_t Known;
    bool Fits = constantTerm(I, Known) &&
                (Known <= 2147483647 || Capacity < 2147483647);
    std::string Length =
        Fits ? num(std::min(std::max<int64_t>(Known, 0), Capacity))
             : "(ite (< " + I + " 0) 0 " + I + ")";
    if (!Fits && Capacity < 2147483647)
      Length = "(ite (> " + I + " " + num(Capacity) + ") " + num(Capacity) +
               " " + Length + ")";
    if (!newText(Length, Capacity, New, At))
      return;
    if (Capacity == 2147483647 && !isLongInt(Args[1]))
      mustFit(New.Length);
    // (the characters it adds are any)
    std::string Kept = named("text.kept", "(ite (<= " + Old.Length + " " +
                                              New.Length + ") " + Old.Length +
                                              " " + New.Length + ")");
    Characters(Kept, Same);
  } else if (Kind == BuiltinKind::Delete) {
    std::string C =
        named("text.count", "(ite (< " + I + " 1) 0 " +
                                available(Old.Length, I, N) + ")");
    if (!newText(app("-", Old.Length, C), Capacity, New, At))
      return;
    Characters(New.Length, "(ite (< pas_i " + I + ") " + Same + " " +
                               app("select", Old.Term, app("+", "pas_i", C)) +
                               ")");
  } else {
    if (Capacity < 2147483647) {
      unsupported("a string that may be cut to fit", At);
      return;
    }
    std::string End = folded(app("+", Old.Length, "1"));
    I = named("text.at", "(ite (< " + I + " 1) 1 (ite (> " + I + " " + End +
                             ") " + End + " " + I + "))");
    if (!newText(folded(app("+", Old.Length, From.Length)), Capacity, New, At))
      return;
    mustFit(New.Length);
    Characters(New.Length,
               "(ite (< pas_i " + I + ") " + Same + " (ite (< pas_i " +
                   app("+", I, From.Length) + ") " +
                   app("select", From.Term,
                       app("+", app("-", "pas_i", I), "1")) +
                   " " +
                   app("select", Old.Term, app("-", "pas_i", From.Length)) +
                   "))");
  }
  setText(Old, New, At);
}

/// SetLength(a, n) of a dynamic array: a is a new array, with the elements that
/// it had as far as they fit, and others that are 0 (O18).
void Encoder::setLength(ProcCallStmt *S) {
  Expr *Var = S->getArgs()[0];
  ArrayTerm Old;
  Reads Held(*this);
  const bool Object = ofObject(Var);
  if (Object && !place(Var, Old))
    return;
  Held.add(Old);
  std::string N = wholeInt(S->getArgs()[1]);
  if (ArrayInfo A; !failed() && (!arrayOf(Var->getType(), A) || !A.Inner.empty()))
    unsupported("'" + S->getCallee().Spelling.str() +
                    "' of this type: " + typeText(Var->getType()),
                S->getBeginLoc());
  if (failed() || (!Object && !array(Var, Old)))
    return;
  if (Old.Index < 0 || !Old.Path.empty()) {
    unsupported("assigning to this: " + exprText(Var), Var->getBeginLoc());
    return;
  }
  check(app("<=", "0", N), "invalid length of a dynamic array",
        S->getBeginLoc());
  // Length stops the program for a longer one, not SetLength. Reported here,
  // so that every array of proved code has a Length.
  if (!isLongInt(S->getArgs()[1]))
    check(app("<=", N, "2147483647"),
          "the length of an array does not fit a longint", S->getBeginLoc());
  const std::string &Sort = Old.A.Elem.Sort;
  std::string Zero = Sort == "Bool"  ? "false"
                     : isFloat(Sort) ? floatZero(Sort)
                                    : "0";
  std::string New = declare("array", Old.A.sort());
  std::string Length = named("array.len", N);
  std::string Sel = app("select", New, "pas_i");
  assumeExact("(forall ((pas_i Int)) (! (=> (and (<= 0 pas_i) (< pas_i " +
              Length + ")) (= " + Sel + " (ite (< pas_i " + Old.Length + ") " +
              app("select", Old.Term, "pas_i") + " " + Zero +
              "))) :pattern (" + Sel + ")))");
  unsigned I = static_cast<unsigned>(Old.Index);
  mayModify(I, Var->getBeginLoc());
  assign(I, New);
  assign(static_cast<unsigned>(Vars[I].Length), Length);
  setSole(I, true);
}

/// The value of E for the dynamic array To (its term can be empty): nil, a
/// variable, or what a function gives.
bool Encoder::dynValue(Expr *E, const ArrayTerm &To, ArrayTerm &T) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  if (llvm::isa<NilExpr>(E) && !E->getConversion()) {
    T = To;
    T.D = nullptr;
    T.Index = T.Heap = T.Own = -1;
    T.Length = "0";
    if (T.Term.empty())
      T.Term = declare("nil", T.A.sort());
    return true;
  }
  ArrayInfo A;
  if (E->getConversion() || !arrayOf(E->getType(), A) || !A.Dyn)
    return array(E, T);
  return arrayValue(E, T);
}

bool Encoder::arrayValue(Expr *E, ArrayTerm &T) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  llvm::ArrayRef<Expr *> Args;
  Receiver On;
  ArrayInfo A;
  if (E->getConversion() || !arrayOf(E->getType(), A) || !(A.Dyn || A.Static))
    return array(E, T);
  if (RoutineDecl *M = methodOf(E, Args, On)) {
    invoke(M, Args, E->getBeginLoc(), &T, On);
    return !failed();
  }
  auto *Call = llvm::dyn_cast<CallExpr>(E);
  auto *Name = llvm::dyn_cast<NameRefExpr>(E);
  if (auto *F = llvm::dyn_cast_or_null<RoutineDecl>(
          Call ? Call->getDecl() : Name ? Name->getDecl() : nullptr);
      F && !(Call ? Call->getWith() : Name->getWith())) {
    invoke(F, Call ? Call->getArgs() : llvm::ArrayRef<Expr *>(),
           E->getBeginLoc(), &T);
    return !failed();
  }
  return array(E, T);
}

VarDecl *Encoder::recordName(Expr *Base) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(Base))
    Base = P->getInner();
  auto *N = llvm::dyn_cast<NameRefExpr>(Base);
  auto *V = N ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl()) : nullptr;
  if (!V || N->getWith() || Base->getConversion())
    return nullptr;
  if (!recordOf(V->getType()) && !objectName(Base))
    return nullptr;
  return V;
}

/// A local variable of a class that is followed (G1): its object cannot be
/// reached by any other name, because it is never passed, returned, stored
/// or assigned to another variable.
VarDecl *Encoder::objectName(Expr *Base) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(Base))
    Base = P->getInner();
  auto *N = llvm::dyn_cast<NameRefExpr>(Base);
  auto *V = N ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl()) : nullptr;
  if (!V || N->getWith() || Base->getConversion() || !tracked(V))
    return nullptr;
  return V;
}

FieldDecl *Encoder::objectField(FieldExpr *E, bool Write) const {
  if (!llvm::isa_and_nonnull<ClassType>(E->getBase()->getType()))
    return nullptr;
  FieldDecl *F = fieldOf(E->getMember(), Write);
  ArrayInfo A;
  if (!F || F->isOwned() || F->isShared() ||
      (valuesOf(F->getType()).Sort.empty() && !selfArray(F->getType(), A)))
    return nullptr;
  return F;
}

/// E as it is written, if it is a variable or a field of one, and so on.
std::string Encoder::pathText(Expr *E) const {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    return N->getName().Spelling.str();
  auto *F = llvm::dyn_cast<FieldExpr>(E);
  std::string Of = F ? pathText(F->getBase()) : "";
  return Of.empty() ? "" : Of + "." + F->getField().Spelling.str();
}

/// Is E, a variable or a field, what it was when the routine started?
bool Encoder::atStart(Expr *E) const {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  auto Same = [&](unsigned I) { return current(I) == Vars[I].Initial; };
  if (FieldDecl *F = namedField(E, /*Write=*/false)) {
    for (unsigned I = 0; I < Vars.size(); ++I)
      if (isSelf(Vars[I].D) && Vars[I].Field == F)
        return Same(I);
    return false;
  }
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E)) {
    auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
    auto It = VarIndex.find(V);
    return V && !N->getWith() && It != VarIndex.end() &&
           (V->isParam() || V->getOwner() != Cur) && Same(It->second);
  }
  auto *F = llvm::dyn_cast<FieldExpr>(E);
  FieldDecl *Of = F ? objectField(F) : nullptr;
  if (!Of || !atStart(F->getBase()))
    return false;
  auto It = VarIndex.find(Objects->variable(
      Of, llvm::cast<ClassType>(F->getBase()->getType())));
  return It != VarIndex.end() && Same(It->second);
}

/// The object whose field E is, which must not be nil: a name, so that it can
/// be said more than once.
std::string Encoder::object(FieldExpr *E) {
  std::string O = expr(E->getBase());
  if (failed())
    return "0";
  if (O != SelfRef) {
    std::string Text = pathText(E->getBase());
    check(app("not", app("=", O, "0")),
          Text.empty() ? "the object that has '" +
                             E->getField().Spelling.str() + "' is nil"
                       : "'" + Text + "' is nil",
          E->getBeginLoc());
  }
  return O;
}

/// The field F, which E reads, of Object (Length: its length). Where that can
/// be Self it is the variable of that field, in which this routine stores.
std::string Encoder::readField(FieldExpr *E, FieldDecl *F,
                               const std::string &Object, bool Length,
                               int *OwnVar) {
  Mine.Named.insert(F);
  unsigned I =
      heap(F, Objects->variable(
                  F, llvm::cast<ClassType>(E->getBase()->getType())));
  Values V = valuesOf(F->getType());
  ArrayInfo A;
  std::string Sort = V.Sort;
  if (Sort.empty() && selfArray(F->getType(), A))
    Sort = A.sort();
  if (Length) {
    I = static_cast<unsigned>(Vars[I].Length);
    V = range(0, A.Capacity);
    Sort = "Int";
  }
  int Own = -1;
  if (VarDecl *Self = Cur->getSelfVar(); isSelf(Self))
    if (llvm::ArrayRef<FieldDecl *> All = allFieldsOf(Self->getType());
        llvm::is_contained(All, F)) {
      Own = fields(Self, E->getBeginLoc())[static_cast<size_t>(
          llvm::find(All, F) - All.begin())];
      if (Own < 0) {
        unsupported(fieldText(E, /*Write=*/false), E->getBeginLoc());
        return "0";
      }
      if (OwnVar)
        *OwnVar = Own;
      if (Length)
        Own = Vars[static_cast<unsigned>(Own)].Length;
    }
  auto Name = [&](const std::string &Term, bool Ranged) {
    // (?: what a loop changes, in a guess)
    if (!Quantified.empty() || Term.find('?') != std::string::npos)
      return Term;
    auto [It, New] = FieldReads.try_emplace(Term);
    if (New) {
      size_t Before = R.Commands.size();
      It->second = declare("read." + baseName(I), Sort);
      assume(app("=", It->second, Term));
      ReadCommands += R.Commands.size() - Before;
    }
    // (only here: elsewhere what was stored need not fit)
    if (Ranged && V.Sort == "Int" && Path != "false" &&
        RangedReads.insert({It->second, Path}).second) {
      assume(implies(Path, within(It->second, V)));
      ++ReadCommands;
    }
    return It->second;
  };
  std::string Read = app("select", current(I), Object);
  if (!Quantified.empty() && V.Sort == "Int" && runs() && Path != "false")
    Path = both(Path, within(Read, V)); // (for the checks that follow)
  Read = Name(Read, true);
  if (Own >= 0) {
    size_t Before = R.Commands.size();
    std::string Self = selfValue();
    ReadCommands += R.Commands.size() - Before;
    Read = Object == Self
               ? current(static_cast<unsigned>(Own))
               : Name("(ite (= " + Object + " " + Self + ") " +
                          current(static_cast<unsigned>(Own)) + " " + Read + ")",
                      false);
  }
  if (Quantified.empty() && Bound.empty() && Expanding.empty() && !InOld &&
      !Length && !V.Sort.empty() && !Scouting && atStart(E))
    if (std::string Text = pathText(E);
        !Text.empty() && llvm::none_of(ShownReads, [&](const auto &Shown) {
          return Shown.first == Text;
        }))
      ShownReads.push_back({Text, Read});
  return Read;
}

/// The string or the array that is the field F of another object, which E reads.
bool Encoder::objectArray(FieldExpr *E, FieldDecl *F, ArrayTerm &T) {
  std::string O = object(E);
  if (failed())
    return false;
  T.Place = E;
  T.Object = O;
  T.Term = T.Whole = readField(E, F, O, false, &T.Own);
  T.Heap = static_cast<int>(VarIndex.lookup(Objects->variable(
      F, llvm::cast<ClassType>(E->getBase()->getType()))));
  if (!T.A.Static)
    T.Length = readField(E, F, O, true);
  T.Shared = T.A.Dyn;
  return !failed();
}

/// The variable for a store in the field F of Object, which E is: it has the
/// value Now (an array: of the length Length). Own: see readField.
int Encoder::cell(FieldExpr *E, FieldDecl *F, const std::string &Object,
                  const std::string &Now, const std::string &Length, int Own) {
  VarDecl *D =
      Objects->variable(F, llvm::cast<ClassType>(E->getBase()->getType()));
  const unsigned Heap = heap(F, D);
  auto Find = [&](unsigned Of, bool IsLength) {
    for (unsigned I = 0; I < Vars.size(); ++I)
      if (Vars[I].IsCell && Vars[I].Heap == static_cast<int>(Of) &&
          !llvm::is_contained(Cells, I))
        return I;
    Var V{D, valuesOf(F->getType()), "", ""};
    V.Sort = V.V.Sort;
    if (IsLength || V.Sort.empty()) {
      selfArray(F->getType(), V.A);
      V.Sort = IsLength ? "Int" : V.A.sort();
      V.IsArray = !IsLength;
      V.IsLength = IsLength;
      if (IsLength) {
        V.V = range(0, V.A.Capacity);
        V.A = ArrayInfo();
      }
    }
    V.IsCell = true;
    V.Part = 2; // (not one that a loop writes)
    V.Field = F;
    V.Heap = static_cast<int>(Of);
    Vars.push_back(V);
    return static_cast<unsigned>(Vars.size() - 1);
  };
  auto Set = [&](unsigned I, int OwnVar, const std::string &Term) {
    Cells.push_back(I);
    Vars[I].Object = Object;
    Vars[I].Text = pathText(E);
    Vars[I].Own = OwnVar;
    setCurrent(I, Term);
  };
  const unsigned I = Find(Heap, false);
  Set(I, Own, Now);
  if (int Of = Vars[Heap].Length; Of >= 0) {
    const unsigned L = Find(static_cast<unsigned>(Of), true);
    Set(L, Own < 0 ? -1 : Vars[static_cast<unsigned>(Own)].Length, Length);
    Vars[I].Length = static_cast<int>(L);
  }
  return static_cast<int>(I);
}

/// The same for a field F that is a number, a Boolean, a pointer and so on; -1
/// (reported) if it cannot be followed.
int Encoder::scalarPlace(FieldExpr *E, FieldDecl *F) {
  std::string O = object(E);
  if (failed())
    return -1;
  int Own = -1;
  std::string Now = readField(E, F, O, false, &Own);
  return failed() ? -1 : cell(E, F, O, Now, "", Own);
}

/// The array E, to store in it.
bool Encoder::place(Expr *E, ArrayTerm &T) {
  if (!array(E, T))
    return false;
  if (T.Heap < 0 || T.Index >= 0)
    return true;
  const FieldDecl *Read = Vars[static_cast<unsigned>(T.Heap)].Field;
  FieldDecl *F = fieldOf(T.Place->getMember(), /*Write=*/true);
  if (F != Read) {
    unsupported("assigning to this: " + exprText(E), E->getBeginLoc());
    return false;
  }
  T.Index = cell(T.Place, F, T.Object, T.Whole, T.Length, T.Own);
  return true;
}

/// Is E, a string or a dynamic array, a field of another object?
bool Encoder::ofObject(Expr *E) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  auto *F = llvm::dyn_cast<FieldExpr>(E);
  return F && !namedField(E, /*Write=*/true) && !recordName(F->getBase()) &&
         objectField(F);
}

/// The routine stores in the field F of Object (empty: of Self): one that its
/// modifies clause names, if it has one, by what it was at the start.
void Encoder::mayStore(const FieldDecl *F, std::string Object,
                       SourceLocation L) {
  Mine.Named.insert(F);
  Mine.Modified.insert(F);
  bool Any = false;
  std::string One;
  for (const RoutineDecl::Contract &C : Cur->getContracts()) {
    if (!C.Modifies)
      continue;
    Any = true;
    if (modified(C) != F)
      continue;
    auto *E = llvm::dyn_cast<FieldExpr>(C.Cond);
    if (!E && Object.empty())
      return;
    std::string Of = Object.empty() || !E ? selfValue() : "";
    std::string Named = Of;
    if (E) {
      State Saved = Now;
      Now.clear();
      const bool WasQuiet = Quiet, WasClause = InClause;
      Quiet = InClause = true;
      Named = expr(E->getBase());
      Quiet = WasQuiet;
      InClause = WasClause;
      Now = Saved;
      if (failed())
        return;
    }
    if (!Object.empty())
      Of = Object;
    if (Of == Named)
      return;
    std::string Same = app("=", Of, Named);
    One = One.empty() ? Same : app("or", One, Same);
  }
  if (Any)
    check(One.empty() ? "false" : One,
          "changes '" + F->getName().Spelling.str() + "'" +
              (Object.empty() ? "" : " of an object") +
              ", which the modifies clause does not name",
          L, false);
}

std::string Encoder::fieldText(FieldExpr *E, bool Write) const {
  std::string Name = "'" + E->getField().Spelling.str() + "'";
  Expr *Base = E->getBase();
  while (auto *P = llvm::dyn_cast<ParenExpr>(Base))
    Base = P->getInner();
  Decl *Member = E->getMember();
  FieldDecl *F = fieldOf(Member, Write);
  auto *N = llvm::dyn_cast<NameRefExpr>(Base);
  const bool OfObject = llvm::isa_and_nonnull<ClassType>(Base->getType()) &&
                        !(N && llvm::isa_and_nonnull<TypeDecl>(N->getDecl()));
  if (llvm::isa_and_nonnull<RoutineDecl>(Member))
    return "a call of " + Name + ": a method" +
           (OfObject ? " of another object" : "");
  if (llvm::isa_and_nonnull<PropertyDecl>(Member) && !F)
    return "the property " + Name + ", which has a method";
  if (llvm::isa<DerefExpr>(Base))
    return "the field " + Name + " of what a pointer points to";
  if (!OfObject || !F)
    return "the field " + Name;
  return (Write ? "storing in the field " : "the field ") + Name +
         " of another object: " +
         (F->isOwned() ? "owned" : typeText(F->getType()));
}

int Encoder::field(FieldExpr *E, bool Write) {
  VarDecl *V = recordName(E->getBase());
  FieldDecl *F = V ? followed(V->getType(), E->getFieldDecl()) : nullptr;
  if (V && F) {
    llvm::ArrayRef<FieldDecl *> All = allFieldsOf(V->getType());
    llvm::ArrayRef<int> Indices = fields(V, E->getBeginLoc());
    if (auto Live = Lives.find(V); Live != Lives.end()) {
      check(current(static_cast<unsigned>(Live->second)),
            "'" + V->getName().Spelling.str() + "' is nil", E->getBeginLoc());
      check(app("not", current(static_cast<unsigned>(Gones[V]))),
            "'" + V->getName().Spelling.str() + "' was freed", E->getBeginLoc());
    }
    for (size_t K = 0; K < Indices.size(); ++K)
      if (All[K] == F && Indices[K] >= 0)
        return Indices[K];
  }
  unsupported(fieldText(E, Write), E->getBeginLoc());
  return -1;
}

std::string Encoder::fieldValue(FieldExpr *E) {
  if (E->getFieldDecl() && E->getFieldDecl()->isOwned()) {
    unsupported("an owned field as a value", E->getBeginLoc());
    return "0";
  }
  VarDecl *V = recordName(E->getBase());
  if (V && E->getFieldDecl()) {
    if (auto It = BoundField.find({V, followed(V->getType(), E->getFieldDecl())});
        It != BoundField.end())
      return It->second;
  }
  if (FieldDecl *F = V ? nullptr : objectField(E);
      F && !valuesOf(F->getType()).Sort.empty()) {
    std::string O = object(E);
    return failed() ? "0" : readField(E, F, O, false);
  }
  int I = field(E);
  if (I < 0)
    return "0";
  if (InEnsures && !InOld && V->getOwner() == Cur &&
      V->getVarKind() == VarDecl::ValueParam)
    ParamsRead.insert(static_cast<unsigned>(I));
  return current(static_cast<unsigned>(I));
}

/// The zero of a field's sort, which `Create` stores.
static std::string zeroOf(const Values &V) {
  if (V.Sort == "Bool")
    return "false";
  return "0";
}

/// x := nil, and x := T.Create for an object variable (G1). false: not this.
bool Encoder::assignObject(AssignStmt *A) {
  VarDecl *V = objectName(A->getTarget());
  if (!V)
    return false;
  SourceLocation L = A->getBeginLoc();
  llvm::ArrayRef<int> Indices = fields(V, L);
  if (failed())
    return true;
  unsigned Live = static_cast<unsigned>(Lives[V]);
  unsigned Gone = static_cast<unsigned>(Gones[V]);
  Expr *Val = A->getValue();
  while (auto *P = llvm::dyn_cast<ParenExpr>(Val))
    Val = P->getInner();
  bool Again = ++Creates[V] > 1 || !Loops.empty() || !Recording.empty();
  if (Again)
    Reassigned.insert(V);
  if (Ownable.count(V)) { // (its number would name another object)
    unsupported("assigning an object variable that has been given to an owner",
                L);
    return true;
  }
  if (llvm::isa<NilExpr>(Val)) {
    assign(Live, "false");
    assign(Gone, "false");
    return true;
  }
  auto *Ctor = llvm::dyn_cast<FieldExpr>(Val);
  auto *Cls = Ctor ? llvm::dyn_cast<NameRefExpr>(Ctor->getBase()) : nullptr;
  if (Ctor && Cls && Ctor->getField().Name == "create" &&
      Val->getType() == V->getType() && Cls->getType() == V->getType() &&
      llvm::isa_and_nonnull<TypeDecl>(Cls->getDecl())) {
    llvm::ArrayRef<FieldDecl *> All = allFieldsOf(V->getType());
    for (size_t K = 0; K < Indices.size(); ++K) {
      Values FV = valuesOf(All[K]->getType());
      if (!ownedSlot(All[K]) && FV.Sort == "Int" && (FV.Min > 0 || FV.Max < 0)) {
        unsupported("a field whose type does not hold 0",
                    A->getBeginLoc());
        return true;
      }
    }
    for (size_t K = 0; K < Indices.size(); ++K)
      assign(static_cast<unsigned>(Indices[K]),
             ownedSlot(All[K]) ? "0" : zeroOf(valuesOf(All[K]->getType())));
    assign(Live, "true");
    assign(Gone, "false");
    return true;
  }
  unsupported("assigning this to an object variable", L);
  return true;
}

/// x.Free for an object variable: the object is gone.
bool Encoder::freeObject(IndirectCallStmt *S) {
  auto *C = S->getCall();
  auto *F = C ? llvm::dyn_cast<FieldExpr>(C->getCallee()) : nullptr;
  if (!F || F->getField().Name != "free" || !C->getArgs().empty())
    return false;
  VarDecl *V = objectName(F->getBase());
  if (!V)
    return false;
  fields(V, S->getBeginLoc());
  if (failed())
    return true;
  unsigned Live = static_cast<unsigned>(Lives[V]),
           Gone = static_cast<unsigned>(Gones[V]);
  // (Free of nil does nothing; of a freed object it frees twice)
  check(app("not", app("and", current(Live), current(Gone))),
        "'" + V->getName().Spelling.str() + "' is freed twice", S->getBeginLoc());
  // (an object that an owned field holds is freed again by its owner)
  check(app("=", current(static_cast<unsigned>(Owners[V])), "0"),
        "'" + V->getName().Spelling.str() +
            "' is freed, but an owner would free it again",
        S->getBeginLoc());
  freeSubtree("(ite " + current(Live) + " " + idOf(V) + " 0)");
  return true;
}

std::string Encoder::idOf(const VarDecl *D) const {
  for (size_t K = 0; K < ObjList.size(); ++K)
    if (ObjList[K] == D)
      return std::to_string(K + 1);
  return "0";
}

/// The term of Of[k] where Code is k + 1 (Else for 0).
std::string Encoder::pick(const std::string &Code,
                          const std::vector<std::string> &Of,
                          const std::string &Else) const {
  std::string T = Else;
  for (size_t K = Of.size(); K-- > 0;)
    T = "(ite (= " + Code + " " + std::to_string(K + 1) + ") " + Of[K] + " " +
        T + ")";
  return T;
}

/// The object whose number is Code (0: none) is freed, and every object it
/// owns, and theirs: a freed object's owned fields are freed with it.
void Encoder::freeSubtree(const std::string &Code) {
  for (size_t K = 0; K < ObjList.size(); ++K) {
    unsigned G = static_cast<unsigned>(Gones[ObjList[K]]);
    assign(G, app("or", current(G), app("=", Code, std::to_string(K + 1))));
  }
  for (size_t Round = 0; Round < ObjList.size(); ++Round) {
    std::vector<std::string> Freed, Owner;
    for (VarDecl *O : ObjList) {
      Freed.push_back(current(static_cast<unsigned>(Gones[O])));
      Owner.push_back(current(static_cast<unsigned>(Owners[O])));
    }
    for (size_t K = 0; K < ObjList.size(); ++K) {
      unsigned G = static_cast<unsigned>(Gones[ObjList[K]]);
      assign(G, app("or", current(G), pick(Owner[K], Freed, "false")));
    }
  }
}

void Encoder::derefCheck(VarDecl *V, SourceLocation L) {
  check(current(static_cast<unsigned>(Lives[V])),
        "'" + V->getName().Spelling.str() + "' is nil", L);
  check(app("not", current(static_cast<unsigned>(Gones[V]))),
        "'" + V->getName().Spelling.str() + "' was freed", L);
}

/// a.F := b, a.F := nil for an owned field F of an object variable (G2).
bool Encoder::assignOwned(AssignStmt *A) {
  auto *Tgt = llvm::dyn_cast<FieldExpr>(A->getTarget());
  FieldDecl *F = Tgt ? Tgt->getFieldDecl() : nullptr;
  if (!F || !ownedSlot(F))
    return false;
  VarDecl *Owner = objectName(Tgt->getBase());
  if (!Owner)
    return false;
  SourceLocation L = A->getBeginLoc();
  Expr *Val = A->getValue();
  while (auto *P = llvm::dyn_cast<ParenExpr>(Val))
    Val = P->getInner();
  // `move b.G`: the place is left nil, the object has no owner
  Expr *Moved = nullptr;
  if (auto *M = llvm::dyn_cast<MoveExpr>(Val)) {
    Moved = M->getOperand();
    while (auto *P = llvm::dyn_cast<ParenExpr>(Moved))
      Moved = P->getInner();
    Val = Moved;
  }
  VarDecl *Held =
      llvm::isa<NilExpr>(Val) || Moved ? nullptr : objectName(Val);
  VarDecl *From = nullptr; // `move b.G`: the owner b
  FieldDecl *FromF = nullptr;
  if (Moved) { // (`move x` of a variable needs an owned one: not followed)
    auto *MF = llvm::dyn_cast<FieldExpr>(Moved);
    FromF = MF ? MF->getFieldDecl() : nullptr;
    From = FromF && ownedSlot(FromF) && FromF->getType() == F->getType()
               ? objectName(MF->getBase())
               : nullptr;
    if (!From) {
      unsupported("moving this into an owned field", L);
      return true;
    }
  } else if (!llvm::isa<NilExpr>(Val) &&
             (!Held || Held->getType() != F->getType())) {
    unsupported("giving an owned field this object", L);
    return true;
  }
  llvm::ArrayRef<int> OwnerFields = fields(Owner, L);
  if (failed())
    return true;
  auto slotOf = [&](VarDecl *O, FieldDecl *Fd) {
    llvm::ArrayRef<int> Fs = fields(O, L);
    llvm::ArrayRef<FieldDecl *> All = allFieldsOf(O->getType());
    unsigned S = 0;
    for (size_t K = 0; K < All.size(); ++K)
      if (All[K] == Fd)
        S = static_cast<unsigned>(Fs[K]);
    return S;
  };
  if (Held) {
    fields(Held, L);
    if (failed())
      return true;
    if (Reassigned.count(Held)) {
      unsupported("an object variable that is assigned more than once or in a "
                  "loop, given to an owned field",
                  L);
      return true;
    }
    Ownable.insert(Held);
    derefCheck(Held, L);
  }
  if (From) {
    fields(From, L);
    if (failed())
      return true;
    derefCheck(From, L);
  }
  derefCheck(Owner, Tgt->getBeginLoc());
  if (failed())
    return true;
  (void)OwnerFields;
  unsigned Slot = slotOf(Owner, F);
  std::string Old = current(Slot);
  std::string New = Held ? idOf(Held) : "0";
  if (From) { // the object the place holds: it has no owner, the place is nil
    unsigned FromSlot = slotOf(From, FromF);
    New = current(FromSlot);
    for (VarDecl *O : ObjList) {
      unsigned W = static_cast<unsigned>(Owners[O]);
      assign(W, "(ite (= " + New + " " + idOf(O) + ") 0 " + current(W) + ")");
    }
    assign(FromSlot, "0");
  }
  std::string Same = app("=", Old, New); // (the owner already holds it)
  std::string Name = Held ? "'" + Held->getName().Spelling.str() + "'"
                          : std::string("the object");
  std::vector<std::string> Up;
  for (VarDecl *O : ObjList)
    Up.push_back(current(static_cast<unsigned>(Owners[O])));
  check(app("or", app("or", Same, app("=", New, "0")),
            app("=", pick(New, Up, "0"), "0")),
        Name + " already has an owner", L);
  // a cycle: the new owned object is the owner, or above it
  std::string Cur = idOf(Owner), Hit = "false";
  for (size_t Step = 0; Step <= ObjList.size(); ++Step) {
    Hit = app("or", Hit, app("=", Cur, New));
    Cur = pick(Cur, Up, "0");
  }
  check(app("or", app("or", Same, app("=", New, "0")), app("not", Hit)),
        Name + " would own itself (an ownership cycle)", L);
  // the object it held is freed, with what that one owned
  freeSubtree("(ite " + Same + " 0 " + Old + ")");
  assign(Slot, New);
  for (VarDecl *O : ObjList) {
    unsigned W = static_cast<unsigned>(Owners[O]);
    assign(W, "(ite (= " + New + " " + idOf(O) + ") " + idOf(Owner) + " " +
                  current(W) + ")");
  }
  return true;
}

/// x = nil and x <> nil for an object variable.
bool Encoder::nilTest(BinaryExpr *E, std::string &Out) {
  if (E->getOp() != BinaryOp::Eq && E->getOp() != BinaryOp::Ne)
    return false;
  Expr *Obj = E->getLHS(), *Nil = E->getRHS();
  if (llvm::isa<NilExpr>(Obj))
    std::swap(Obj, Nil);
  if (!llvm::isa<NilExpr>(Nil))
    return false;
  VarDecl *V = objectName(Obj);
  if (!V)
    return false;
  fields(V, E->getBeginLoc());
  if (failed())
    return false;
  std::string Live = current(static_cast<unsigned>(Lives[V]));
  Out = E->getOp() == BinaryOp::Eq ? app("not", Live) : Live;
  return true;
}

/// The fields of the record of type T that E, a call of a function, gives;
/// false: E is not one (or it is not followed, reported).
bool Encoder::madeRecord(Expr *E, Type *T, std::vector<std::string> &Terms) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  RecordType *R = recordOf(T);
  if (InClause || E->getConversion() || E->getType() != T || !R || !plain(R))
    return false;
  llvm::ArrayRef<Expr *> Args;
  Receiver On = Receiver::None;
  RoutineDecl *F = methodOf(E, Args, On);
  if (!F) {
    On = Receiver::None;
    if (auto *C = llvm::dyn_cast<CallExpr>(E); C && !C->getWith()) {
      F = llvm::dyn_cast_or_null<RoutineDecl>(C->getDecl());
      Args = C->getArgs();
    } else if (auto *N = llvm::dyn_cast<NameRefExpr>(E); N && !N->getWith()) {
      F = llvm::dyn_cast_or_null<RoutineDecl>(N->getDecl());
      Args = {};
    }
  }
  if (!F)
    return false;
  invoke(F, Args, E->getBeginLoc(), nullptr, On, &Terms);
  return !failed();
}

/// b := a, both whole records.
void Encoder::assignRecord(AssignStmt *A) {
  setRecord(recordName(A->getTarget()), A->getTarget()->getBeginLoc(),
            A->getValue());
}

/// The record variable To (null: not one) gets Value.
void Encoder::setRecord(VarDecl *To, SourceLocation At, Expr *Value) {
  VarDecl *From = recordName(Value);
  if (std::vector<std::string> Made;
      To && !From && madeRecord(Value, To->getType(), Made)) {
    llvm::SmallVector<int, 4> Dest(fields(To, At));
    if (failed())
      return;
    mayModify(To, At);
    for (size_t K = 0; K < Dest.size(); ++K)
      assign(static_cast<unsigned>(Dest[K]), Made[K]);
    return;
  }
  if (failed())
    return;
  if (!From || !To || From->getType() != To->getType() ||
      !recordOf(To->getType()) || !plain(recordOf(To->getType()))) {
    unsupported("assigning to this record: " +
                    (To ? "from " + exprText(Value)
                        : std::string("not a variable")),
                At);
    return;
  }
  llvm::SmallVector<int, 4> Source(fields(From, Value->getBeginLoc()));
  llvm::SmallVector<int, 4> Dest(fields(To, At));
  if (failed())
    return;
  mayModify(To, At);
  for (int K : Source)
    handOver(static_cast<unsigned>(K), Value->getBeginLoc());
  for (size_t K = 0; K < Dest.size(); ++K)
    assign(static_cast<unsigned>(Dest[K]),
           current(static_cast<unsigned>(Source[K])));
}

/// b := a, both whole arrays or strings.
void Encoder::assignArray(AssignStmt *A) {
  ArrayTerm From, To;
  Reads Held(*this);
  if (ofObject(A->getTarget())) { // (the value first, then the object)
    ArrayTerm Like;
    arrayOf(A->getTarget()->getType(), Like.A);
    if (Like.A.String ? !stringValue(A->getValue(), Like.A.Capacity, From)
        : Like.A.Dyn  ? !dynValue(A->getValue(), Like, From)
                      : !arrayValue(A->getValue(), From))
      return;
    Held.add(From);
    if (!place(A->getTarget(), To))
      return;
  } else if (isText(A->getTarget())) { // (a variable: nothing to evaluate)
    if (!array(A->getTarget(), To) ||
        !stringValue(A->getValue(), To.A.Capacity, From))
      return;
  } else if (llvm::isa_and_nonnull<DynArrayType>(A->getTarget()->getType())) {
    ArrayTerm Before; // (what nil has besides its length)
    if (!array(A->getTarget(), Before) ||
        !dynValue(A->getValue(), Before, From) || !array(A->getTarget(), To))
      return;
  } else { // (the value first)
    if (!arrayValue(A->getValue(), From))
      return;
    Held.add(From);
    if (!place(A->getTarget(), To)) // (a row of one, too)
      return;
  }
  if (To.Index < 0 || From.A.Dyn != To.A.Dyn ||
      From.A.String != To.A.String || From.A.Static != To.A.Static ||
      From.A.sort() != To.A.sort() || From.A.Inner != To.A.Inner ||
      (To.A.Static && (From.A.Lo != To.A.Lo || From.A.Hi != To.A.Hi))) {
    unsupported("assigning to this array: " + typeText(A->getTarget()->getType()),
                A->getTarget()->getBeginLoc());
    return;
  }
  unsigned I = static_cast<unsigned>(To.Index);
  mayModify(I, A->getTarget()->getBeginLoc());
  handOver(From, A->getValue()->getBeginLoc());
  assign(I, put(current(I), To.Path, 0, From.Term));
  if (Vars[I].Length >= 0)
    assign(static_cast<unsigned>(Vars[I].Length), From.Length);
  if (To.A.Dyn) { // (both are the same array now)
    share(From);
    setSole(I, From.Index < 0 && From.Length == "0"); // (nil is no array)
  }
}

std::string Encoder::unary(UnaryExpr *E) {
  if (E->getOperator()) {
    unsupported("a user-defined operator", E->getBeginLoc());
    return "0";
  }
  if (E->getOp() == UnaryOp::Old) { // at the start (of a callee: the call)
    State Saved = Now;
    Now = OldState;
    Bound.swap(OldBound);
    BoundLength.swap(OldBoundLength);
    BoundField.swap(OldBoundField);
    bool Was = InOld;
    InOld = true;
    std::string V = expr(E->getOperand());
    InOld = Was;
    Bound.swap(OldBound);
    BoundLength.swap(OldBoundLength);
    BoundField.swap(OldBoundField);
    Now = Saved;
    return V;
  }
  std::string V = expr(E->getOperand());
  if (failed())
    return "0";
  Values T = valuesOf(E->getType());
  switch (E->getOp()) {
  case UnaryOp::Plus:
    return V;
  case UnaryOp::Minus:
    if (isFloat(T.Sort))
      return app("fp.neg",
                 toFp(V, valuesOf(E->getOperand()->getType()), T.Sort));
    if (T.Sort != "Int" || T.Bits == 0) {
      unsupported("this negation", E->getBeginLoc());
      return "0";
    }
    return result(app("-", V), T, "overflow in '-'", E->getOpLoc());
  default:
    if (T.Sort == "Bool")
      return app("not", V);
    if (T.Sort == "Int" && T.Bits) { // -x - 1, in T's width
      std::string N = app("-", app("-", V), "1");
      return T.Signed ? N : wrap(N, T);
    }
    unsupported("a bitwise 'not'", E->getBeginLoc());
    return "0";
  }
}

std::string Encoder::binary(BinaryExpr *E) {
  if (NameRefExpr *Ref = E->getConstRef())
    return expr(Ref);
  if (E->getOperator()) {
    unsupported("a user-defined operator", E->getBeginLoc());
    return "0";
  }
  BinaryOp Op = E->getOp();
  if (std::string Out; nilTest(E, Out))
    return Out;
  if (Op == BinaryOp::In)
    return inSet(E);
  // s = '' and s <> '': of the length
  if (Op == BinaryOp::Eq || Op == BinaryOp::Ne) {
    auto Empty = [](Expr *X) {
      auto *S = llvm::dyn_cast<StringLiteralExpr>(X);
      return S && S->getValue().empty() && !S->isWideCharLiteral();
    };
    Expr *Other = Empty(E->getRHS())   ? E->getLHS()
                  : Empty(E->getLHS()) ? E->getRHS()
                                       : nullptr;
    ArrayInfo Info;
    if (Other && arrayOf(Other->getType(), Info) && Info.String) {
      ArrayTerm T;
      if (!stringValue(Other, AnyLength, T))
        return "0";
      std::string None = app("=", T.Length, "0");
      return Op == BinaryOp::Eq ? None : app("not", None);
    }
  }
  if (isRelational(Op) && (isText(E->getLHS()) || isText(E->getRHS())))
    return compareText(E);
  Values LV = valuesOf(E->getLHS()->getType());
  Values RV = valuesOf(E->getRHS()->getType());
  if (LV.Sort.empty() || RV.Sort.empty()) {
    unsupported(std::string("'") + getOpSpelling(Op) + "' on these types: " +
                    typeText((LV.Sort.empty() ? E->getLHS() : E->getRHS())
                                 ->getType()),
                E->getOpLoc());
    return "0";
  }
  if ((LV.Sort == Ptr || RV.Sort == Ptr) &&
      (LV.Sort != RV.Sort || (Op != BinaryOp::Eq && Op != BinaryOp::Ne))) {
    unsupported(std::string("'") + getOpSpelling(Op) + "' of a pointer",
                E->getOpLoc());
    return "0";
  }
  std::string L = expr(E->getLHS());
  if ((Op == BinaryOp::And || Op == BinaryOp::Or) && LV.Sort == "Bool") {
    // (the right operand: evaluated only where the left one does not decide)
    std::string Saved = Path;
    Path = both(Path, Op == BinaryOp::And ? L : app("not", L));
    unsigned Had = Raises;
    std::string Right = expr(E->getRHS());
    if (Raises == Had)
      Path = Saved;
    else // (an exception may have left it: see mayRaise)
      Path = namedPath(app(
          "or", both(Saved, Op == BinaryOp::And ? app("not", L) : L), Path));
    return app(Op == BinaryOp::And ? "and" : "or", L, Right);
  }
  std::string Rt = expr(E->getRHS());
  if (failed())
    return "0";
  if (isFloat(LV.Sort) || isFloat(RV.Sort) || Op == BinaryOp::RealDiv)
    return realBinary(E, L, LV, Rt, RV);
  if (Op == BinaryOp::And || Op == BinaryOp::Or || Op == BinaryOp::Xor ||
      Op == BinaryOp::Shl || Op == BinaryOp::Shr ||
      unsignedWithSigned(LV, L, RV, Rt)) { // (a mask such as Size - 1)
    L = folded(L);
    Rt = folded(Rt);
  }
  if (Op != BinaryOp::Shl && Op != BinaryOp::Shr &&
      unsignedWithSigned(LV, L, RV, Rt)) {
    unsupported(std::string("'") + getOpSpelling(Op) +
                    "' of a QWord and a signed number",
                E->getOpLoc());
    return "0";
  }
  switch (Op) {
  case BinaryOp::Eq: return app("=", L, Rt);
  case BinaryOp::Ne: return app("not", app("=", L, Rt));
  case BinaryOp::Lt:
    return LV.Sort == "Bool" ? app("and", app("not", L), Rt) : app("<", L, Rt);
  case BinaryOp::Le: // (of Booleans: implies)
    return LV.Sort == "Bool" ? app("=>", L, Rt) : app("<=", L, Rt);
  case BinaryOp::Gt:
    return LV.Sort == "Bool" ? app("and", L, app("not", Rt)) : app(">", L, Rt);
  case BinaryOp::Ge:
    return LV.Sort == "Bool" ? app("=>", Rt, L) : app(">=", L, Rt);
  case BinaryOp::Xor:
    if (LV.Sort == "Bool")
      return app("xor", L, Rt);
    break;
  default:
    break;
  }
  Values T = valuesOf(E->getType());
  SourceLocation At = E->getOpLoc();
  if (T.Sort == "Int" && T.Bits) {
    switch (Op) {
    case BinaryOp::Add:
      return result(app("+", L, Rt), T, "overflow in '+'", At);
    case BinaryOp::Sub:
      return result(app("-", L, Rt), T, "overflow in '-'", At);
    case BinaryOp::Mul:
      return result(app("*", L, Rt), T, "overflow in '*'", At);
    case BinaryOp::IntDiv:
      check(app("not", app("=", Rt, "0")), "division by zero", At);
      if (T.Signed)
        check(app("not", app("and", app("=", L, T.Lo), app("=", Rt, num(-1)))),
              "overflow in 'div'", At);
      return app("pas_div", L, Rt);
    case BinaryOp::Mod:
      if (LangOpts.Mode == LangMode::ISO) {
        check(app(">", Rt, "0"), "'mod' by zero or a negative number", At);
        return app("mod", L, Rt);
      }
      check(app("not", app("=", Rt, "0")), "division by zero", At);
      return app("pas_mod", L, Rt);
    case BinaryOp::And:
    case BinaryOp::Or:
    case BinaryOp::Xor: {
      std::string Term = bitwise(Op, L, Rt, T);
      if (Term.find("(bv2nat ") == std::string::npos ||
          (Op != BinaryOp::And && Op != BinaryOp::Or && Op != BinaryOp::Xor))
        return Term;
      return opaque(Term, T, [&](const std::string &C) {
        // of numbers that are not negative (and that T holds)
        auto Plain = [&](const std::string &X) {
          return app("and", app("<=", "0", X), app("<=", X, T.Hi));
        };
        if (Op == BinaryOp::And) // no more than either of them
          return app("and",
                     implies(Plain(L), app("and", app("<=", "0", C),
                                           app("<=", C, L))),
                     implies(Plain(Rt), app("and", app("<=", "0", C),
                                            app("<=", C, Rt))));
        std::string Sum = app("<=", C, app("+", L, Rt));
        std::string Low =
            Op == BinaryOp::Or
                ? app("and", app("<=", L, C), app("<=", Rt, C))
                : app("<=", "0", C);
        return implies(app("and", Plain(L), Plain(Rt)), app("and", Low, Sum));
      });
    }
    case BinaryOp::Shl:
    case BinaryOp::Shr: {
      std::string Term = shift(Op == BinaryOp::Shl, L, Rt, T);
      if (int64_t N; constantTerm(Rt, N))
        return Term;
      return opaque(Term, T, [&](const std::string &C) {
        if (Op == BinaryOp::Shl)
          return std::string();
        return implies(app("and", app("<=", "0", L), app("<=", L, T.Hi)),
                       app("and", app("<=", "0", C), app("<=", C, L)));
      });
    }
    default:
      break;
    }
  }
  unsupported(std::string("'") + getOpSpelling(Op) + "'", At);
  return "0";
}

/// An operator on Doubles (an integer operand is converted: rounded to nearest).
/// Equality is IEEE's (a NaN is not equal to itself, and -0 is equal to 0), and a
/// result may be an infinity or a NaN; only `/` by zero stops.
std::string Encoder::realBinary(BinaryExpr *E, const std::string &L,
                                const Values &LV, const std::string &Rt,
                                const Values &RV) {
  BinaryOp Op = E->getOp();
  SourceLocation At = E->getOpLoc();
  auto Number = [](const Values &V) { return isFloat(V.Sort) || V.Sort == "Int"; };
  // (the format it works in: that of the wider operand, except that a constant
  // takes the other one's)
  std::string Sort = E->getOperandType() ? valuesOf(E->getOperandType()).Sort : "";
  if (!Number(LV) || !Number(RV) || !isFloat(Sort)) {
    unsupported(std::string("'") + getOpSpelling(Op) +
                    "' on these types: a real number",
                At);
    return "0";
  }
  std::string A = toFp(L, LV, Sort), B = toFp(Rt, RV, Sort);
  switch (Op) {
  case BinaryOp::Eq: return app("fp.eq", A, B);
  case BinaryOp::Ne: return app("not", app("fp.eq", A, B));
  case BinaryOp::Lt: return app("fp.lt", A, B);
  case BinaryOp::Le: return app("fp.leq", A, B);
  case BinaryOp::Gt: return app("fp.gt", A, B);
  case BinaryOp::Ge: return app("fp.geq", A, B);
  default:
    break;
  }
  if (valuesOf(E->getType()).Sort != Sort) {
    unsupported(std::string("'") + getOpSpelling(Op) +
                    "' on these types: a real number",
                At);
    return "0";
  }
  switch (Op) {
  case BinaryOp::Add: return "(fp.add RNE " + A + " " + B + ")";
  case BinaryOp::Sub: return "(fp.sub RNE " + A + " " + B + ")";
  case BinaryOp::Mul: return "(fp.mul RNE " + A + " " + B + ")";
  case BinaryOp::RealDiv:
    check(app("not", app("fp.isZero", B)), "division by zero", At);
    return "(fp.div RNE " + A + " " + B + ")";
  default:
    break;
  }
  unsupported(std::string("'") + getOpSpelling(Op) + "'", At);
  return "0";
}

/// Can the array Arg be given to parameter P (of type PA)?
bool Encoder::fits(const ArrayInfo &PA, const ArrayTerm &Arg,
                   const VarDecl *P) {
  if (!Arg.Path.empty() && P->isVarParam()) // (a row, by reference)
    return false;
  return PA.sort() == Arg.A.sort() && PA.String == Arg.A.String &&
         PA.Inner == Arg.A.Inner &&
         (PA.String ? !P->isVarParam() || PA.Capacity == Arg.A.Capacity
          : PA.Dyn ? Arg.A.Dyn && (Arg.Index >= 0 || !P->isVarParam())
          : PA.Static
              ? Arg.A.Static && Arg.A.Lo == PA.Lo && Arg.A.Hi == PA.Hi
              : (!Arg.A.Static || Arg.A.Lo == 0) &&
                    (!Arg.A.Dyn || P->isConstParam() ||
                     (P->isVarParam() && !Arg.Shared)));
}

/// The expression that F is: its body is one assignment to the result, with
/// no locals, and F changes nothing. Null if it is not such a function.
static Expr *expressionOf(const RoutineDecl *F) {
  if (!F->isFunction() || F->isAsync() || F->isIterator() || F->isVarArgs() ||
      F->isExternal() || !F->getBody() || !F->getBody()->getDecls().empty())
    return nullptr;
  Expr *Value = nullptr;
  for (Stmt *S : F->getBody()->getBody()->getBody()) {
    if (llvm::isa<EmptyStmt>(S))
      continue;
    auto *A = llvm::dyn_cast<AssignStmt>(S);
    auto *N = A ? llvm::dyn_cast<NameRefExpr>(A->getTarget()) : nullptr;
    if (Value || !N || N->getDecl() != F->getResultVar())
      return nullptr;
    Value = A->getValue();
  }
  return Value;
}

/// Is a call of F in a statement encoded as the expression that F is? Only of
/// a routine that is encoded here too (another unit can change without this
/// one), and that has no contract: that says what a caller may know.
bool Encoder::looksInto(const RoutineDecl *F) const {
  if (F == Cur || !Here.contains(F) || !F->getContracts().empty() ||
      llvm::is_contained(NotInto, F) || !expressionOf(F))
    return false;
  for (const VarDecl *P : F->getParams())
    if (P->isVarParam() || P->isConstRefParam() || P->isOwned())
      return false;
  ArrayInfo A;
  return !valuesOf(F->getResultType()).Sort.empty() ||
         (arrayOf(F->getResultType(), A) && A.String);
}

/// The result of F, which looksInto, with the parameters bound: a constant
/// that is the expression where that is of the result's type (else F does not
/// return), or in Text a string. False if it is not encoded: then the call is
/// one of a routine of which nothing is known.
bool Encoder::lookInto(const RoutineDecl *F, const std::string &Name,
                       SourceLocation L, ArrayTerm *Text,
                       std::string &Result) {
  auto WasReading = Reading;
  auto WasNames = Names;
  auto WasQuantified = Quantified;
  Expr *Value = expressionOf(F);
  Values To = valuesOf(F->getResultType());
  ArrayInfo Whole;
  ArrayTerm String;
  std::string V;
  Quiet = InClause = Into = true;
  Expanding.push_back(F);
  if (!To.Sort.empty()) {
    V = expr(Value);
    if (!failed())
      V = convert(V, valuesOf(Value->getType()), To, Value->getBeginLoc());
  } else if (arrayOf(F->getResultType(), Whole)) {
    stringValue(Value, Whole.Capacity, String);
  }
  Expanding.clear();
  Quiet = InClause = Into = false;
  Bound.clear();
  BoundLength.clear();
  BoundField.clear();
  Reading = WasReading;
  Names = WasNames;
  Quantified = WasQuantified;
  if (failed()) {
    R.Unsupported.clear();
    NotInto.push_back(F);
    return false;
  }
  std::string Trust = Name + " returns (looked into)";
  if (!llvm::is_contained(Trusted, Trust))
    Trusted.push_back(Trust);
  if (To.Sort.empty()) {
    if (Text) {
      *Text = String;
      Text->D = nullptr; // (a value, also when it is that of a variable)
      Text->Index = Text->Heap = Text->Own = -1;
    }
    return true;
  }
  Result = declare(F->getName().Name.str(), To.Sort);
  if (To.Sort == "Int")
    assume(within(Result, To));
  size_t Mark = R.Commands.size();
  std::string Is = app("=", Result, V);
  assume(To.Sort == "Int" ? app("=>", within(V, To), Is) : Is);
  // (":": exact, so not what is to be said more of)
  chosen("call " + Name, L, Now, {{Name + ":", Result}}, Mark);
  return true;
}

/// A call in a contract: of a function whose body is one expression, which
/// stands there as if it were written out.
std::string Encoder::expand(RoutineDecl *F, const std::string &Name,
                            llvm::ArrayRef<Expr *> Args, SourceLocation L,
                            ArrayTerm *Text, Receiver On) {
  auto No = [&] {
    unsupported("a call of '" + Name +
                    "' in a contract (not a function that is one expression)",
                L);
    return std::string("0");
  };
  Expr *Value = expressionOf(F);
  if (!Value ||
      (On == Receiver::None &&
       (F->getClass() || F->getClassName().isValid())) ||
      (Into && (!F->getContracts().empty() || !Here.contains(F))) ||
      Args.size() != F->getParams().size() ||
      llvm::is_contained(Expanding, F) ||
      llvm::any_of(F->getContracts(), [](const RoutineDecl::Contract &C) {
        return !C.Ensures && !C.Modifies; // (a requires: it could fail)
      }))
    return No();
  Values To = valuesOf(F->getResultType());
  ArrayInfo Whole;
  if (To.Sort.empty() &&
      !(Text && arrayOf(F->getResultType(), Whole) && Whole.String))
    return No();

  llvm::DenseMap<const VarDecl *, std::string> Terms, Lengths;
  FieldTerms Fields;
  for (size_t K = 0; K < Args.size(); ++K) {
    const VarDecl *P = F->getParams()[K];
    if (P->isVarParam() || P->isConstRefParam())
      return No();
    if (RecordType *R = recordOf(P->getType()); R && plain(R)) {
      VarDecl *V = recordName(Args[K]);
      if (!V || V->getType() != P->getType()) {
        unsupported("this record argument", Args[K]->getBeginLoc());
        return "0";
      }
      for (size_t J = 0; J < allFieldsOf(R).size(); ++J) {
        const FieldDecl *Field = allFieldsOf(R)[J];
        if (auto It = BoundField.find({V, Field}); It != BoundField.end()) {
          Fields[{P, Field}] = It->second;
          continue;
        }
        llvm::ArrayRef<int> Indices = fields(V, Args[K]->getBeginLoc());
        if (failed())
          return "0";
        unsigned I = static_cast<unsigned>(Indices[J]);
        handOver(I, Args[K]->getBeginLoc());
        if (InEnsures && !InOld && V->getOwner() == Cur &&
            V->getVarKind() == VarDecl::ValueParam)
          ParamsRead.insert(I);
        Fields[{P, Field}] = current(I);
      }
      continue;
    }
    Values PV = valuesOf(P->getType());
    if (ArrayInfo PA; PV.Sort.empty() && arrayOf(P->getType(), PA)) {
      ArrayTerm Arg;
      if (PA.String ? !stringValue(Args[K], PA.Capacity, Arg)
                    : !array(Args[K], Arg))
        return "0";
      if (PA.Dyn ? !Arg.A.Dyn || PA.sort() != Arg.A.sort() ||
                       PA.Inner != Arg.A.Inner
                 : !fits(PA, Arg, P)) {
        unsupported("passing this array", Args[K]->getBeginLoc());
        return "0";
      }
      handOver(Arg, Args[K]->getBeginLoc());
      Terms[P] = Arg.Term;
      if (!PA.Static)
        Lengths[P] = Arg.A.Static ? unum(static_cast<uint64_t>(Arg.A.Hi + 1))
                                  : Arg.Length;
      continue;
    }
    if (PV.Sort.empty() || P->isOwned()) {
      unsupported("an argument of this type: " + typeText(P->getType()) +
                      (P->isOwned() ? " (owned)" : ""),
                  Args[K]->getBeginLoc());
      return "0";
    }
    std::string V = expr(Args[K]);
    if (failed())
      return "0";
    Terms[P] =
        convert(V, valuesOf(Args[K]->getType()), PV, Args[K]->getBeginLoc());
  }
  calls(F);
  Bound.swap(Terms);
  BoundLength.swap(Lengths);
  BoundField.swap(Fields);
  Expanding.push_back(F);
  std::string V;
  if (To.Sort.empty())
    stringValue(Value, Whole.Capacity, *Text);
  else
    V = expr(Value);
  if (!failed() && !To.Sort.empty())
    V = convert(V, valuesOf(Value->getType()), To, Value->getBeginLoc());
  Expanding.pop_back();
  Bound.swap(Terms);
  BoundLength.swap(Lengths);
  BoundField.swap(Fields);
  return V;
}

/// The variable is one that a call of Name may change.
void Encoder::change(unsigned I, const std::string &Name, SourceLocation L) {
  auto Held = [&](int V) {
    return V >= 0 && llvm::is_contained(Reading, static_cast<unsigned>(V));
  };
  if (Held(static_cast<int>(I)) || Held(Vars[I].Heap) || Held(Vars[I].Own))
    unsupported("a call of '" + Name + "', which may change '" +
                    (Vars[I].IsHeap || Vars[I].IsCell ? shown(Vars[I])
                                    : Vars[I].D->getName().Spelling.str()) +
                    "' while the expression uses it",
                L);
  else
    forget(I);
}

/// What F names and changes (F has its body here). For a routine that calls
/// itself, while that is being found, nothing is known.
const Encoder::Reach &Encoder::reachOf(RoutineDecl *F) {
  auto [It, New] = Reaches->try_emplace(F);
  if (!New)
    return It->second;
  Routine Scratch;
  Options All = Opts; // (its ensures name variables too)
  All.ChecksOnly = All.Strict = false;
  std::set<std::pair<unsigned, std::string>> Unknown;
  Encoder E(SM, Directives, LangOpts, All, Here, Scratch, F);
  E.Reaches = Reaches;
  E.Hidden = Hidden;
  E.Objects = Objects;
  E.Reasons = &Unknown;
  E.Scouting = true;
  E.run();
  It->second = std::move(E.Mine);
  It->second.Done = true;
  if (!Unknown.empty() || !Scratch.Unsupported.empty())
    It->second.Partly = It->second.PartlyModified = true;
  return It->second;
}

/// Notes what is taken for granted of the routine Name, which is not
/// understood, and D or its field.
void Encoder::taken(const std::string &Name, const char *Does,
                    const VarDecl *D, const FieldDecl *Field) {
  std::string Trust =
      Name + ", not all of which is understood, does not " + Does + " '" +
      (Field ? Field->getName() : D->getName()).Spelling.str() +
      "' by its own name";
  if (!llvm::is_contained(Trusted, Trust))
    Trusted.push_back(Trust);
}

/// Can F get the variable D, or its field (of Self), by reference: does nothing
/// in it speak of that by its own name? What was proved of F took the parameter
/// for a variable of its own (O6), so it does not hold of one that is not.
bool Encoder::apart(RoutineDecl *F, const std::string &Name, const VarDecl *D,
                    const FieldDecl *Field, Receiver On) {
  if (Scouting) // (what F names is asked for by the parameters, in passOn)
    return true;
  bool Own = Field || D->getOwner() || Hidden->contains(D);
  if (!Here.contains(F)) { // (a routine of another unit)
    if (!Field || On != Receiver::None)
      return !Field && Own;
    std::string Trust = Name + " does not use the field '" +
                        Field->getName().Spelling.str() +
                        "' of an object that it can reach";
    if (!llvm::is_contained(Trusted, Trust))
      Trusted.push_back(Trust);
    return true;
  }
  const Reach &R = reachOf(F);
  if (!R.Done || R.Round || (R.Others && !Own) ||
      R.Named.contains(Field ? static_cast<const Decl *>(Field) : D))
    return false;
  if (R.Partly)
    taken(Name, "use", D, Field);
  return true;
}

/// F gets a var parameter of this routine by reference (Changing: as a var
/// argument), or is nested in a routine that has some: see Reach.
void Encoder::passOn(RoutineDecl *F, Receiver On, bool Changing) {
  if (!Scouting || F == Cur)
    return;
  bool Lists = false;
  if (!Changing)
    for (const RoutineDecl::Contract &C : F->getContracts())
      if (C.Modifies) {
        Lists = true;
        if (const Decl *D = modified(C))
          Mine.Named.insert(D);
      }
  if (Lists)
    return;
  if (!Here.contains(F)) {
    (On == Receiver::None ? Mine.Others : Mine.Partly) = true;
    return;
  }
  const Reach &R = reachOf(F);
  Mine.Round |= !R.Done || (Changing ? R.Round : R.All);
  Mine.Partly |= Changing ? R.Partly : R.PartlyModified;
  Mine.Others |= R.Others;
  for (const Decl *D : Changing ? R.Named : R.Modified)
    Mine.Named.insert(D);
}

/// This routine calls F, which has no modifies clause.
void Encoder::mayReach(const RoutineDecl *F) {
  if (!Scouting || F == Cur)
    return;
  if (!Here.contains(F)) {
    Mine.All = true;
    return;
  }
  const Reach &R = reachOf(const_cast<RoutineDecl *>(F));
  Mine.All |= !R.Done || R.All;
  Mine.PartlyModified |= R.PartlyModified;
  Mine.Modified.insert(R.Modified.begin(), R.Modified.end());
}

/// Does F call this routine, or one that does?
bool Encoder::comesBack(RoutineDecl *F) {
  if (Scouting) // (only what is named and changed is asked for)
    return false;
  std::vector<RoutineDecl *> Met{F};
  for (size_t I = 0; I < Met.size(); ++I) {
    if (Met[I] == Cur)
      return true;
    if (Here.contains(Met[I]))
      for (RoutineDecl *G : reachOf(Met[I]).Calls)
        if (!llvm::is_contained(Met, G))
          Met.push_back(G);
  }
  return false;
}

/// Does F leave the variable D, or its field, as it is while it runs?
bool Encoder::leaves(RoutineDecl *F, const std::string &Name, const VarDecl *D,
                     const FieldDecl *Field) {
  if (Scouting)
    return true;
  if (!Here.contains(F))
    return false;
  const Reach &R = reachOf(F);
  if (!R.Done || R.All ||
      R.Modified.contains(Field ? static_cast<const Decl *>(Field) : D))
    return false;
  if (R.PartlyModified)
    taken(Name, "change", D, Field);
  return true;
}

/// The call of Name changes the field E of some object: which one is not known.
bool Encoder::changesAny(FieldExpr *E, const std::string &Name,
                         SourceLocation L) {
  FieldDecl *F = objectField(E, /*Write=*/true);
  if (!F) {
    unsupported(fieldText(E, /*Write=*/true), L);
    return false;
  }
  unsigned I = heap(F, Objects->variable(F, llvm::cast<ClassType>(
                                                E->getBase()->getType())));
  llvm::SmallVector<int, 4> All{static_cast<int>(I), Vars[I].Length};
  if (VarDecl *Self = Cur->getSelfVar(); isSelf(Self))
    if (llvm::ArrayRef<FieldDecl *> Fields = allFieldsOf(Self->getType());
        llvm::is_contained(Fields, F)) {
      int Own = fields(Self, L)[static_cast<size_t>(llvm::find(Fields, F) -
                                                    Fields.begin())];
      if (Own >= 0) {
        All.push_back(Own);
        All.push_back(Vars[static_cast<unsigned>(Own)].Length);
      }
    }
  Mine.Named.insert(F);
  Mine.Modified.insert(F);
  if (llvm::any_of(Cur->getContracts(), [](const RoutineDecl::Contract &C) {
        return C.Modifies;
      }))
    check("false",
          "calls '" + Name + "', which changes '" +
              F->getName().Spelling.str() + "' of an object",
          L, false);
  for (int V : All)
    if (V >= 0)
      change(static_cast<unsigned>(V), Name, L);
  return !failed();
}

/// Forgets what F may change by name; false if that is not understood. New: F
/// makes an object, and the fields it names are that one's.
bool Encoder::mayChange(const RoutineDecl *F, const std::string &Name,
                        Receiver On, bool New, SourceLocation L,
                        llvm::ArrayRef<unsigned> Fields) {
  bool Lists = false;
  for (unsigned I : Fields) {
    mayModify(I, L);
    change(I, Name, L);
    if (int Length = Vars[I].Length; Length >= 0)
      change(static_cast<unsigned>(Length), Name, L);
  }
  for (const RoutineDecl::Contract &C : F->getContracts()) {
    if (!C.Modifies)
      continue;
    Lists = true;
    if (auto *E = llvm::dyn_cast<FieldExpr>(C.Cond)) {
      if (New && !changesAny(E, Name, L))
        return false;
      continue;
    }
    auto *Named = llvm::cast<NameRefExpr>(C.Cond);
    if (auto *Field = llvm::dyn_cast_or_null<FieldDecl>(Named->getDecl())) {
      if (New)
        continue;
      int I = On == Receiver::None ? -1 : selfField(Field, Named->getName(), L);
      if (On == Receiver::None)
        unsupported("a call of '" + Name + "', which changes a field", L);
      if (failed())
        return false;
      mayModify(Vars[static_cast<unsigned>(I)].D, L, Field);
      change(static_cast<unsigned>(I), Name, L);
      if (int Length = Vars[static_cast<unsigned>(I)].Length; Length >= 0)
        change(static_cast<unsigned>(Length), Name, L);
      continue;
    }
    auto *D = llvm::cast_or_null<VarDecl>(Named->getDecl());
    if (!D) // `modifies nothing`
      continue;
    llvm::SmallVector<int, 4> Indices;
    if (recordOf(D->getType()))
      Indices.assign(fields(D, L).begin(), fields(D, L).end());
    else
      Indices.push_back(variable(D, L));
    if (failed())
      return false;
    mayModify(D, L);
    for (int I : Indices) {
      if (I < 0)
        continue;
      change(static_cast<unsigned>(I), Name, L);
      if (int Length = Vars[static_cast<unsigned>(I)].Length; Length >= 0)
        change(static_cast<unsigned>(Length), Name, L);
    }
  }
  if (!Lists) { // anything outside it
    ChangesAll = true;
    mayReach(F);
    for (unsigned I = 0; I < Vars.size(); ++I) {
      const VarDecl *D = Vars[I].D;
      if (Vars[I].IsCell)
        continue;
      if (D->getOwner() != Cur || D->isCaptured() || D->isVarParam() ||
          D->isTypedConst() || isSelf(D) || Kept.contains(D))
        change(I, Name, L);
    }
    if (llvm::any_of(Cur->getContracts(), [](const RoutineDecl::Contract &C) {
          return C.Modifies;
        }))
      check("false",
            "calls '" + Name + "', which has no modifies clause", L, false);
  }
  // A dynamic array may be shared: what was called may have written one, unless
  // it is only that of a variable that nothing else can reach. (A routine with a
  // modifies clause writes none that is shared, but may share one.)
  for (unsigned I = 0; I < Vars.size(); ++I) {
    if (!Vars[I].IsArray || !Vars[I].A.Dyn || Vars[I].IsCell)
      continue;
    const VarDecl *D = Vars[I].D;
    if (sole(static_cast<int>(I)) && D->getOwner() == Cur &&
        !D->isCaptured() && !D->isVarParam() && !D->isTypedConst() &&
        !isSelf(D))
      continue;
    if (!Lists)
      change(I, Name, L);
    setSole(I, false);
  }
  return !failed();
}

std::string Encoder::invoke(RoutineDecl *Written,
                            llvm::ArrayRef<Expr *> Args, SourceLocation L,
                            ArrayTerm *Text, Receiver On,
                            std::vector<std::string> *Record) {
  RoutineDecl *F = Written->getCanonical() ? Written->getCanonical() : Written;
  std::string Name = Written->getName().Spelling.str();
  llvm::ArrayRef<VarDecl *> Params = F->getParams();
  if (On != Receiver::None && !callable(F, On == Receiver::Inherited, L))
    return "0";
  if (InClause)
    return expand(F, Name, Args, L, Text, On);
  if ((On == Receiver::None &&
       (F->getClass() || F->getClassName().isValid())) ||
      F->isAsync() ||
      F->isIterator() || F->isVarArgs() || Args.size() != Params.size()) {
    unsupported("a call of '" + Name + "'" + callText(F), L);
    return "0";
  }
  llvm::DenseMap<const VarDecl *, std::string> Values_, Lengths;
  struct VarArg {
    const VarDecl *P;
    const FieldDecl *Field;
    unsigned I;
  };
  std::vector<VarArg> ByVar, ByDyn;
  llvm::SmallVector<unsigned, 2> ByConst;
  FieldTerms Fields;
  Reads Held(*this);
  // A const argument is not copied: what the routine changes under another
  // name must not be it.
  // (Field: of Self, which is what a modifies clause names)
  // (one that changes nothing: what is wrong only if it cannot be looked into)
  const bool Looks = looksInto(F);
  std::string Late;
  SourceLocation LateAt;
  std::vector<ArrayTerm> Shared;
  if (F->getParent())
    passOn(F, On, true);
  auto ByReference = [&](const VarDecl *D, const FieldDecl *Field,
                         SourceLocation At) {
    if (D->isVarParam())
      passOn(F, On, false);
    const bool OfObject = Objects->fieldOf(D);
    const Decl *Named =
        isSelf(D) || OfObject ? static_cast<const Decl *>(Field) : D;
    bool Outside = D->getOwner() != Cur || D->isTypedConst() || isSelf(D);
    bool Changes = false, Lists = false;
    for (const RoutineDecl::Contract &C : F->getContracts())
      if (C.Modifies) {
        Lists = true;
        Changes |= modified(C) == Named;
      }
    if (((Outside && (Changes || !Lists)) ||
         (D->getOwner() == Cur && D->isCaptured() && F->getParent())) &&
        !leaves(F, Name, D, isSelf(D) || OfObject ? Field : nullptr)) {
      std::string What = "passing '" + D->getName().Spelling.str() +
                         (OfObject ? "." + Field->getName().Spelling.str()
                                   : std::string()) +
                         "' by reference to '" + Name +
                         "', which may also change it";
      if (Looks) {
        if (Late.empty()) {
          Late = What;
          LateAt = At;
        }
        return true;
      }
      unsupported(What, At);
      return false;
    }
    return true;
  };
  // Can the variables A and B be the same place?
  auto Same = [&](unsigned A, unsigned B) {
    auto In = [&](int V, unsigned I) {
      return V >= 0 && (V == static_cast<int>(I) || V == Vars[I].Heap ||
                        V == Vars[I].Own);
    };
    return In(static_cast<int>(A), B) || In(Vars[A].Heap, B) ||
           In(Vars[A].Own, B);
  };
  auto ByName = [&](const VarDecl *P, const FieldDecl *Field, unsigned I,
                    SourceLocation At) {
    const VarDecl *D = Vars[I].D;
    if (D->isVarParam())
      passOn(F, On, true);
    const bool OfObject = Vars[I].IsCell;
    const FieldDecl *Of = isSelf(D) || OfObject ? Vars[I].Field : nullptr;
    if ((isSelf(D) || OfObject) && !apart(F, Name, D, Of, On)) {
      unsupported("passing the field '" + Vars[I].Field->getName().Spelling.str() +
                      (OfObject ? "' of an object" : "' of Self") +
                      " as a var parameter",
                  At);
      return false;
    }
    if (!isSelf(D) && !OfObject &&
        (D->getOwner() != Cur || D->isTypedConst()) &&
        !apart(F, Name, D, nullptr, On)) {
      unsupported("passing the global '" + D->getName().Spelling.str() +
                      "' as a var parameter",
                  At);
      return false;
    }
    // (a nested routine reaches it by its own name too)
    if (D->isCaptured() && F->getParent() && !apart(F, Name, D, nullptr, On)) {
      unsupported("passing '" + D->getName().Spelling.str() +
                      "', which the routine also sees, as a var parameter",
                  At);
      return false;
    }
    for (const VarArg &Other : ByVar)
      if (Same(Other.I, I)) {
        unsupported("the same variable for two var parameters", At);
        return false;
      }
    ByVar.push_back({P, Field, I});
    return true;
  };
  for (size_t K = 0; K < Args.size(); ++K) {
    const VarDecl *P = Params[K];
    Values PV = valuesOf(P->getType());
    Expr *A = Args[K];
    if (P->isConstRefParam()) { // (another name for a variable)
      unsupported("a constref parameter", A->getBeginLoc());
      return "0";
    }
    if (P->isOwned()) { // (the callee frees it)
      unsupported("an argument of this type: " + typeText(P->getType()) +
                      " (owned)",
                  A->getBeginLoc());
      return "0";
    }
    if (RecordType *R = recordOf(P->getType()); R && plain(R)) {
      VarDecl *V = recordName(A);
      if (std::vector<std::string> Made;
          !V && !P->isVarParam() && madeRecord(A, P->getType(), Made)) {
        for (size_t J = 0; J < Made.size(); ++J) // (no variable: no alias)
          Fields[{P, allFieldsOf(R)[J]}] = Made[J];
        continue;
      }
      if (failed())
        return "0";
      if (!V || V->getType() != P->getType()) {
        unsupported("this record argument", A->getBeginLoc());
        return "0";
      }
      llvm::SmallVector<int, 4> Indices(fields(V, A->getBeginLoc()));
      if (failed())
        return "0";
      if (P->isConstParam() && !ByReference(V, nullptr, A->getBeginLoc()))
        return "0";
      for (size_t J = 0; J < Indices.size(); ++J) {
        unsigned I = static_cast<unsigned>(Indices[J]);
        const FieldDecl *Field = allFieldsOf(R)[J];
        handOver(I, A->getBeginLoc());
        if (P->isVarParam()) {
          if (!ByName(P, Field, I, A->getBeginLoc()))
            return "0";
          continue;
        }
        if (P->isConstParam())
          ByConst.push_back(I);
        Held.add(Indices[J]);
        Fields[{P, Field}] = current(I);
      }
      continue;
    }
    ArrayInfo PA;
    bool IsArray = PV.Sort.empty() && arrayOf(P->getType(), PA);
    if ((PV.Sort.empty() && !IsArray) ||
        (IsArray && PA.Dyn && P->isOutParam())) {
      unsupported("an argument of this type: " + typeText(P->getType()),
                  A->getBeginLoc());
      return "0";
    }
    ArrayTerm Arg;
    if (IsArray) {
      bool Text = PA.String && !P->isVarParam();
      ArrayTerm Like;
      Like.A = PA;
      // (a static array that a function returns is a copy, that nothing else is;
      // a dynamic one may be another variable's too)
      ArrayInfo AI;
      bool Copied = !P->isVarParam() && arrayOf(A->getType(), AI) && AI.Static;
      if (Text ? !stringValue(A, PA.Capacity, Arg)
          : PA.Dyn && !P->isVarParam() ? !dynValue(A, Like, Arg)
          : Copied                     ? !arrayValue(A, Arg)
          : P->isVarParam()            ? !place(A, Arg)
                                       : !array(A, Arg))
        return "0";
      // An open array takes another array as 0..length-1; a static one the
      // same type; a var string one of its capacity. (A dynamic array that
      // another variable may be can only be read through an open one.)
      if (!fits(PA, Arg, P) || (PA.Dyn && Arg.Heap >= 0)) {
        unsupported("passing this array", A->getBeginLoc());
        return "0";
      }
      handOver(Arg, A->getBeginLoc());
      if (!PA.Static)
        Lengths[P] = Arg.A.Static ? unum(static_cast<uint64_t>(Arg.A.Hi + 1))
                                  : Arg.Length;
      if (PA.Dyn) { // (the parameter is the same array)
        if (Looks)
          Shared.push_back(Arg);
        else
          share(Arg);
        if (!P->isVarParam() && Arg.Index >= 0)
          ByDyn.push_back({P, nullptr, static_cast<unsigned>(Arg.Index)});
      }
    }
    if (IsArray && P->isConstParam() && Arg.Index >= 0) {
      if (!ByReference(Arg.D, Vars[static_cast<unsigned>(Arg.Index)].Field,
                       A->getBeginLoc()))
        return "0";
      ByConst.push_back(static_cast<unsigned>(Arg.Index));
    }
    if (IsArray && P->isConstParam() && Arg.Heap >= 0) {
      if (!ByReference(Vars[static_cast<unsigned>(Arg.Heap)].D,
                       Vars[static_cast<unsigned>(Arg.Heap)].Field,
                       A->getBeginLoc()))
        return "0";
      ByConst.push_back(static_cast<unsigned>(Arg.Heap));
      if (Arg.Own >= 0)
        ByConst.push_back(static_cast<unsigned>(Arg.Own));
    }
    if (P->isVarParam()) {
      int I = IsArray ? Arg.Index : target(A);
      if (I < 0) {
        if (!failed())
          unsupported("assigning to this: " + exprText(A), A->getBeginLoc());
        return "0";
      }
      if (!IsArray)
        handOver(static_cast<unsigned>(I), A->getBeginLoc());
      if (!ByName(P, nullptr, static_cast<unsigned>(I), A->getBeginLoc()))
        return "0";
      if (Vars[static_cast<unsigned>(I)].IsCell) // (it is not read again)
        Held.addVar(static_cast<unsigned>(I));
    } else if (IsArray) {
      Held.add(Arg);
      Values_[P] = Arg.Term;
    } else {
      std::string V = expr(A);
      if (failed())
        return "0";
      Values_[P] = convert(V, valuesOf(A->getType()), PV, A->getBeginLoc());
    }
  }
  Held.release();
  // What the var arguments hold now, for the callee's contract to speak of.
  auto Pass = [&] {
    for (const VarArg &V : ByVar) {
      if (V.Field) {
        Fields[{V.P, V.Field}] = current(V.I);
        continue;
      }
      Values_[V.P] = current(V.I);
      if (int Length = Vars[V.I].Length; Length >= 0)
        Lengths[V.P] = current(static_cast<unsigned>(Length));
    }
    for (const VarArg &V : ByDyn) // (the elements that the call left there)
      Values_[V.P] = current(V.I);
  };
  Pass();
  for (const VarArg &V : ByVar)
    if (llvm::any_of(ByConst, [&](unsigned I) { return Same(V.I, I); })) {
      unsupported("the same variable for a var and a const parameter", L);
      return "0";
    }

  auto Clause = [&](const RoutineDecl::Contract &C) {
    Quiet = InClause = true;
    Bound = Values_;
    BoundLength = Lengths;
    BoundField = Fields;
    std::string Goal = expr(C.Cond);
    Bound.clear();
    BoundLength.clear();
    BoundField.clear();
    Quiet = InClause = false;
    return Goal;
  };
  calls(F);
  if (Looks) {
    Bound = Values_;
    BoundLength = Lengths;
    BoundField = Fields;
    std::string Result;
    if (lookInto(F, Name, L, Text, Result)) {
      mayRaise(Name, L);
      return Result;
    }
    if (!Late.empty()) {
      unsupported(Late, LateAt);
      return "0";
    }
    for (const ArrayTerm &Arg : Shared)
      share(Arg);
  }
  std::vector<const RoutineDecl::Contract *> Changes;
  const RoutineDecl::Contract *Smaller = nullptr;
  bool Promises = false;
  for (const RoutineDecl::Contract &C : F->getContracts()) {
    if (C.Modifies) {
      Changes.push_back(&C);
    } else if (C.Decreases) {
      Smaller = &C;
    } else if (C.Ensures) {
      Promises = true;
    } else {
      std::string Goal = Clause(C);
      if (failed())
        return "0";
      check(Goal,
            "requires of " + Name + " (line " +
                std::to_string(SM.getPresumedLoc(C.Loc).Line) + ")",
            L);
    }
  }
  // A call that comes back to this routine: the measure is smaller there, and
  // is never negative, so there is a last one.
  bool Back = Smaller && !Measure.empty() && (F == Cur || comesBack(F));
  if (Back) {
    std::string Then = Clause(*Smaller);
    if (failed())
      return "0";
    check(app(">=", Then, "0"),
          "decreases may be negative: the recursion may not end", L);
    check(app("<", Then, Measure),
          "decreases may not get smaller: the recursion may not end", L);
    Measured.insert(F);
  } else if (F == Cur) {
    mayNotEnd("a recursive call");
  }

  // What the routine changes.
  auto Change = [&](unsigned I) { change(I, Name, L); };
  State Before = Now;
  llvm::DenseMap<const VarDecl *, std::string> Passed = Values_,
                                               PassedLengths = Lengths;
  FieldTerms PassedFields = Fields;
  llvm::SmallVector<unsigned, 4> OfObjects; // (as they are at the call)
  for (const RoutineDecl::Contract *C : Changes) {
    auto *E = llvm::dyn_cast<FieldExpr>(C->Cond);
    if (!E)
      continue;
    FieldDecl *Field = objectField(E, /*Write=*/true);
    if (!Field) {
      unsupported(fieldText(E, /*Write=*/true), L);
      return "0";
    }
    Quiet = InClause = true;
    Bound = Values_;
    BoundLength = Lengths;
    BoundField = Fields;
    int I = -1;
    if (ArrayTerm T; !valuesOf(Field->getType()).Sort.empty())
      I = scalarPlace(E, Field);
    else if (place(E, T))
      I = T.Index;
    Bound.clear();
    BoundLength.clear();
    BoundField.clear();
    Quiet = InClause = false;
    if (I < 0)
      return "0";
    OfObjects.push_back(static_cast<unsigned>(I));
  }
  if (!mayChange(F, Name, On, false, L, OfObjects))
    return "0";
  if (mayKeep(F)) {
    for (const VarArg &V : ByVar)
      keep(Vars[V.I].D);
    // (a const record or array too is the variable itself; a string is not)
    for (unsigned I : ByConst)
      if (!Vars[I].A.String)
        keep(Vars[I].D);
  }
  for (const VarArg &V : ByVar) {
    mayModify(V.I, L);
    Change(V.I);
    if (int Length = Vars[V.I].Length; Length >= 0 && !Vars[V.I].A.Static)
      if (!V.P->getType() || !llvm::isa<OpenArrayType>(V.P->getType()))
        forget(static_cast<unsigned>(Length)); // (an open one keeps it)
  }
  Pass();
  mayRaise(Name, L);

  std::string Result;
  std::vector<std::pair<std::string, std::string>> Made; // (for a report)
  if (F->isFunction()) {
    Values V = valuesOf(F->getResultType());
    ArrayInfo Info;
    bool Whole = V.Sort.empty() && arrayOf(F->getResultType(), Info) &&
                 (Info.String || ((Info.Dyn || Info.Static) && Text));
    std::string Base = F->getName().Name.str();
    RecordType *Rec =
        V.Sort.empty() && !Whole ? recordOf(F->getResultType()) : nullptr;
    if (Rec && plain(Rec)) { // (its fields one by one)
      for (const FieldDecl *Field : allFieldsOf(Rec)) {
        Values FV = valuesOf(Field->getType());
        ArrayInfo FA;
        bool IsArray = fieldArray(Field->getType(), FA);
        std::string C = declare(Base + "." + Field->getName().Name.str(),
                                IsArray ? FA.sort() : FV.Sort);
        if (FV.Sort == "Int")
          assume(within(C, FV));
        if (F->getResultVar())
          Fields[{F->getResultVar(), Field}] = C;
        if (Record)
          Record->push_back(C);
        Made.push_back({Name + "." + Field->getName().Spelling.str() +
                            (IsArray ? "[]" : ""),
                        C});
      }
    } else if (V.Sort.empty() && !Whole) {
      unsupported("the result of '" + Name + "': " +
                      typeText(F->getResultType()),
                  L);
      return "0";
    } else {
    Result = declare(Base, Whole ? Info.sort() : V.Sort);
    Made.push_back({Name + (Whole ? "[]" : ""), Result});
    if (V.Sort == "Int")
      assume(within(Result, V));
    if (Whole && Info.Static) {
      *Text = ArrayTerm();
      Text->A = Info;
      Text->Term = Result;
    } else if (Whole) {
      std::string Length = declare(Base + ".len", "Int");
      Made.push_back({"Length(" + Name + ")", Length});
      assume(app("and", app("<=", "0", Length),
                 app("<=", Length, num(Info.Capacity))));
      if (F->getResultVar())
        Lengths[F->getResultVar()] = Length;
      if (Text) {
        *Text = ArrayTerm();
        Text->A = Info;
        Text->Term = Result;
        Text->Length = Length;
      }
    }
    if (F->getResultVar())
      Values_[F->getResultVar()] = Result;
    }
  }
  // (what is verified here is not proved if nothing can satisfy it)
  bool Given = Promises && !Here.contains(F);
  if (Given)
    reach("before " + Name, L);
  size_t Mark = R.Commands.size();
  for (const RoutineDecl::Contract &C : F->getContracts()) {
    if (!C.Ensures || Path == "false")
      continue;
    OldState = Before;
    OldBound = Passed;
    OldBoundLength = PassedLengths;
    OldBoundField = PassedFields;
    std::string Goal = Clause(C);
    OldState.clear();
    OldBound.clear();
    OldBoundLength.clear();
    OldBoundField.clear();
    if (failed())
      return "0";
    assume(implies(Path, Goal));
  }
  if (Given)
    reach("after " + Name, L);
  chosen("call " + Name, L, Before, Made, Mark);
  // (that this one ends rests on the others that it calls ending)
  if (F != Cur && (Promises || !Changes.empty() || Back) &&
      !llvm::is_contained(R.Relied, F))
    R.Relied.push_back(F);
  std::string Trust = Promises || !Changes.empty()
                          ? "the contract of " + Name + " holds, and it returns"
                          : Name + " returns";
  if (!llvm::is_contained(Trusted, Trust))
    Trusted.push_back(Trust);
  return Result;
}

std::string Encoder::call(CallExpr *E) {
  if (auto *F = llvm::dyn_cast_or_null<RoutineDecl>(E->getDecl());
      F && !E->getWith())
    return invoke(F, E->getArgs(), E->getBeginLoc());
  auto *B = llvm::dyn_cast_or_null<BuiltinDecl>(E->getDecl());
  if (B && B->getBuiltinKind() == BuiltinKind::ForAll)
    return forAll(E);
  if (B && B->getBuiltinKind() == BuiltinKind::Permutation)
    return permutation(E);
  if (B && B->getBuiltinKind() == BuiltinKind::SizeOf) { // (not evaluated)
    Type *T = E->getArgs()[0]->getType();
    if (std::optional<int64_t> N = sizeOf(T))
      return num(*N);
    auto *O = llvm::dyn_cast<OpenArrayType>(T);
    std::optional<int64_t> N = O ? sizeOf(O->getElementType()) : std::nullopt;
    ArrayTerm A;
    if (N && array(E->getArgs()[0], A) && !A.A.Static)
      return *N == 1 ? A.Length : app("*", A.Length, num(*N));
    unsupported("'SizeOf' of this", E->getBeginLoc());
    return "0";
  }
  if (B && B->getBuiltinKind() == BuiltinKind::Pos)
    return position(E);
  if (B && E->getArgs().size() == 1) {
    BuiltinKind Kind = B->getBuiltinKind();
    ArrayInfo Info;
    if (Type *T = E->getArgs()[0]->getType();
        T && Kind == BuiltinKind::Length && (T->isChar() || T->isStringLiteral())) {
      ArrayTerm Text;
      return stringValue(E->getArgs()[0], AnyLength, Text) ? Text.Length : "0";
    }
    if ((Kind == BuiltinKind::Length || Kind == BuiltinKind::Low ||
         Kind == BuiltinKind::High) &&
        arrayOf(E->getArgs()[0]->getType(), Info) &&
        (Kind == BuiltinKind::Length || !Info.String)) {
      if (Info.Static) {
        Values Ix = range(Info.Lo, Info.Hi);
        if (Kind == BuiltinKind::Low)
          return Ix.Lo;
        if (Kind == BuiltinKind::High)
          return Ix.Hi;
        return unum(static_cast<uint64_t>(Info.Hi - Info.Lo + 1));
      }
      if (Kind == BuiltinKind::Low)
        return "0";
      ArrayTerm T;
      if (Info.String ? !stringValue(E->getArgs()[0], AnyLength, T)
                      : !array(E->getArgs()[0], T))
        return "0";
      return Kind == BuiltinKind::Length ? T.Length : app("-", T.Length, "1");
    }
  }
  if (llvm::isa_and_nonnull<TypeDecl>(E->getDecl()) &&
      E->getArgs().size() == 1) { // an integer as another: it wraps
    Values From = valuesOf(E->getArgs()[0]->getType());
    Values To = valuesOf(E->getType());
    if (From.Sort == "Int" && To.Sort == "Int" && To.Bits) {
      std::string V = expr(E->getArgs()[0]);
      if (failed())
        return "0";
      return From.Min >= To.Min && From.Max <= To.Max ? V : wrap(V, To);
    }
    if (isFloat(To.Sort) && (isFloat(From.Sort) || From.Sort == "Int")) {
      std::string V = expr(E->getArgs()[0]); // (Single(d): rounded)
      return failed() ? "0" : toFp(V, From, To.Sort);
    }
    // (a pointer as another: the same address, not checked)
    if (From.Sort == Ptr && E->getType()->getKind() == Type::TK_Pointer)
      return expr(E->getArgs()[0]);
    // an integer as a subrange or an enumeration: not checked, and cut to the
    // host type (T7): a LongInt or an Int64, a LongInt for an enumeration
    Values Host;
    if (auto *S = llvm::dyn_cast<SubrangeType>(E->getType()))
      Host = valuesOf(S->getHost());
    else if (llvm::isa<EnumType>(E->getType()))
      Host = integerValues(32, true);
    if (From.Sort == "Int" && To.Sort == "Int" && Host.Sort == "Int" && Host.Bits) {
      std::string V = expr(E->getArgs()[0]);
      if (failed())
        return "0";
      return From.Min >= Host.Min && From.Max <= Host.Max ? V : wrap(V, Host);
    }
  }
  if (!B || E->getArgs().size() != 1) {
    unsupported("a call of '" + E->getCallee().Spelling.str() + "'" +
                    callText(E->getDecl()),
                E->getBeginLoc());
    return "0";
  }
  Values A = valuesOf(E->getArgs()[0]->getType());
  if (A.Sort.empty()) {
    unsupported("'" + E->getCallee().Spelling.str() + "' of this type: " +
                    typeText(E->getArgs()[0]->getType()),
                E->getBeginLoc());
    return "0";
  }
  std::string V = expr(E->getArgs()[0]);
  if (failed())
    return "0";
  Values T = valuesOf(E->getType());
  SourceLocation At = E->getBeginLoc();
  switch (B->getBuiltinKind()) {
  case BuiltinKind::Assigned:
    if (A.Sort == Ptr)
      return app("not", app("=", V, "0"));
    break;
  case BuiltinKind::Ord:
    return A.Sort == "Bool" ? "(ite " + V + " 1 0)" : V;
  case BuiltinKind::Chr:
    check(within(V, range(0, 255)), "'chr' argument out of range", At);
    return V;
  case BuiltinKind::UpCase:
    if (A.Sort == "Int" && E->getType()->getBase()->isChar())
      return "(let ((pas_x " + V + ")) (ite (and (<= 97 pas_x) (<= pas_x 122)) "
             "(- pas_x 32) pas_x))";
    break;
  case BuiltinKind::Odd:
    return app("=", app("mod", V, "2"), "1");
  case BuiltinKind::Sqrt:
    if (isFloat(T.Sort) && (isFloat(A.Sort) || A.Sort == "Int")) {
      std::string X = toFp(V, A); // (that of a Single is taken as a Double)
      check(app("not", app("fp.lt", X, "(_ +zero 11 53)")),
            "'sqrt' of a negative number", At);
      Values Double;
      Double.Sort = FP64;
      return toFp("(fp.sqrt RNE " + X + ")", Double, T.Sort);
    }
    break;
  case BuiltinKind::Trunc:
  case BuiltinKind::Round:
    if (T.Sort == "Int" && T.Bits && isFloat(A.Sort))
      return truncated(toFp(V, A), T, B->getBuiltinKind() == BuiltinKind::Round,
                       E->getType()->getName(), At);
    break;
  case BuiltinKind::Ln:
  case BuiltinKind::Exp:
  case BuiltinKind::Sin:
  case BuiltinKind::Cos:
  case BuiltinKind::Arctan:
    // Any Double or Single (F6): the last bits are the library's, or the compiler's
    // where it computes a constant. In a `forall` it would be one for all.
    if (isFloat(T.Sort) && (isFloat(A.Sort) || A.Sort == "Int") &&
        Quantified.empty()) {
      if (B->getBuiltinKind() == BuiltinKind::Ln)
        check(app("fp.gt", toFp(V, A), "(_ +zero 11 53)"),
              "'ln' of zero or a negative number", At);
      return declare("real", T.Sort);
    }
    break;
  case BuiltinKind::Abs:
    if (isFloat(T.Sort) && A.Sort == T.Sort)
      return app("fp.abs", V);
    if (T.Sort == "Int" && T.Bits)
      return result("(ite (>= " + V + " 0) " + V + " (- " + V + "))", T,
                    "overflow in Abs", At);
    break;
  case BuiltinKind::Sqr:
    if (isFloat(T.Sort) && A.Sort == T.Sort)
      return "(fp.mul RNE " + V + " " + V + ")";
    if (T.Sort == "Int" && T.Bits)
      return result(app("*", V, V), T, "overflow in Sqr", At);
    break;
  case BuiltinKind::Succ:
  case BuiltinKind::Pred:
    if (A.Sort == "Int") {
      bool Up = B->getBuiltinKind() == BuiltinKind::Succ;
      std::string N = app(Up ? "+" : "-", V, "1");
      if (wraps(At) && A.Bits)
        return wrap(N, A);
      check(within(N, A), Up ? "Succ past the last value"
                             : "Pred before the first value",
            At);
      return N;
    }
    break;
  default:
    break;
  }
  unsupported("'" + E->getCallee().Spelling.str() + "'", At);
  return "0";
}

/// Trunc or Round of the Double X, as a T (F6).
std::string Encoder::truncated(const std::string &X, const Values &T,
                               bool Round, llvm::StringRef Name,
                               SourceLocation At) {
  std::string Mode =
      !Round ? "RTZ" : LangOpts.Mode == LangMode::ISO ? "RNA" : "RNE";
  std::string Whole = Round ? "(fp.roundToIntegral " + Mode + " " + X + ")" : X;
  // (the bounds are exact; a NaN is not between them)
  std::string Fits =
      T.Bits == 64
          ? app("and", app("fp.leq", fpLiteral(-9223372036854775808.0), Whole),
                app("fp.lt", Whole, fpLiteral(9223372036854775808.0)))
          : app("and", app("fp.lt", fpLiteral(-2147483649.0), Whole),
                app("fp.lt", Whole, fpLiteral(2147483648.0)));
  check(Fits,
        std::string(Round ? "'round'" : "'trunc'") +
            " result does not fit in " + Name.str(),
        At);
  // The facts hold on every path, so also where X does not fit (and the bits
  // are any): the number is one of T there, but has no sign.
  std::string Term = wrap("(bv2nat ((_ fp.to_sbv " + std::to_string(T.Bits) +
                              ") " + Mode + " " + X + "))",
                          T);
  return opaque(Term, T, [&](const std::string &C) {
    const std::string Zero = "(_ +zero 11 53)";
    return app("=>", Fits,
               app("and",
                   app("=>", app("fp.leq", Zero, X), app("<=", "0", C)),
                   app("=>", app("fp.leq", X, Zero), app("<=", C, "0"))));
  });
}

int Encoder::target(Expr *E) {
  if (FieldDecl *F = namedField(E, /*Write=*/true))
    if (ArrayInfo A; !selfArray(F->getType(), A))
      return selfField(F, F->getName(), E->getBeginLoc());
  if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
    FieldDecl *Of = recordName(F->getBase())
                        ? nullptr
                        : objectField(F, /*Write=*/true);
    return Of && !valuesOf(Of->getType()).Sort.empty()
               ? scalarPlace(F, Of)
               : field(F, /*Write=*/true);
  }
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    if (auto *V = llvm::dyn_cast_or_null<VarDecl>(N->getDecl());
        V && !N->getWith()) {
      int I = variable(V, E->getBeginLoc());
      if (I < 0 || !Vars[static_cast<unsigned>(I)].IsArray)
        return I;
    }
  unsupported("assigning to this: " + exprText(E), E->getBeginLoc());
  return -1;
}

void Encoder::ensures(SourceLocation L) {
  if (Opts.Strict && Cur->isFunction() && Cur->getResultVar() &&
      partial(valuesOf(Cur->getResultType())))
    if (int I = variable(Cur->getResultVar(), L); I >= 0)
      handOver(static_cast<unsigned>(I), L);
  if (RecordType *R = recordOf(Cur->getResultType());
      Opts.Strict && Cur->isFunction() && Cur->getResultVar() && R && plain(R)) {
    llvm::SmallVector<int, 4> Indices(fields(Cur->getResultVar(), L));
    for (int I : Indices)
      handOver(static_cast<unsigned>(I), L);
  }
  if (Opts.ChecksOnly)
    return;
  ParamsRead.clear();
  for (const RoutineDecl::Contract &C : Cur->getContracts()) {
    if (!C.Ensures)
      continue;
    InEnsures = InClause = true;
    std::string Goal = expr(C.Cond);
    InEnsures = InClause = false;
    PresumedLoc P = SM.getPresumedLoc(C.Loc);
    if (Reasons)
      stops();
    check(Goal, "ensures (line " + std::to_string(P.Line) + ")", L);
  }
  // A caller puts its argument where an ensures names a value parameter.
  for (unsigned I : ParamsRead)
    if (current(I) != Vars[I].Initial)
      check(app("=", current(I), Vars[I].Initial),
            "value parameter '" + Vars[I].D->getName().Spelling.str() +
                "' is changed, and an ensures names it",
            L);
}

std::optional<int64_t> Encoder::sizeOf(Type *T) {
  if (LangOpts.DataLayout.empty() || !hasConstantSize(T))
    return std::nullopt;
  llvm::LLVMContext Context;
  llvm::DataLayout DL(LangOpts.DataLayout);
  return static_cast<int64_t>(TypeLayout(Context, DL).sizeOf(T));
}

/// Where FillChar or Move starts: E, an array of numbers (its first element)
/// or an element of one. T, the array; Start, the element; Room, how many there
/// are from it on; Size, of each in bytes.
bool Encoder::bytes(Expr *E, ArrayTerm &T, std::string &Start,
                    std::string &Room, int64_t &Size, bool Write) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  Type *Array = E->getType();
  if (ArrayInfo A; arrayOf(E->getType(), A)) {
    if (A.Dyn) { // (its bytes are the pointer to the elements)
      unsupported("the bytes of a dynamic array variable", E->getBeginLoc());
      return false;
    }
    if (!(Write ? place(E, T) : array(E, T)))
      return false;
    Start = T.A.Static ? range(T.A.Lo, T.A.Hi).Lo : "0";
  } else if (auto *X = llvm::dyn_cast<IndexExpr>(E);
             X && !X->getProperty()) {
    if (!(Write ? place(X->getBase(), T) : array(X->getBase(), T)))
      return false;
    Start = element(T, X->getIndex(), X->getIndex()->getBeginLoc());
    Array = X->getBase()->getType();
  } else {
    unsupported("the bytes of this", E->getBeginLoc());
  }
  if (failed())
    return false;
  Type *Elem = nullptr;
  if (auto *S = llvm::dyn_cast<ArrayType>(Array))
    Elem = S->isBitPacked() ? nullptr : S->getElementType();
  else if (auto *O = llvm::dyn_cast<OpenArrayType>(Array))
    Elem = O->getElementType();
  else if (auto *D = llvm::dyn_cast<DynArrayType>(Array))
    Elem = D->getElementType();
  std::optional<int64_t> Bytes = Elem ? sizeOf(Elem) : std::nullopt;
  if (!Bytes || !T.A.Inner.empty()) {
    unsupported("the bytes of this", E->getBeginLoc());
    return false;
  }
  Size = *Bytes;
  Room = T.A.Static
             ? folded(app("-", app("+", range(T.A.Lo, T.A.Hi).Hi, "1"), Start))
         : Start == "0" ? T.Length
                        : app("-", T.Length, Start);
  return true;
}

/// The array of T with N elements from Start on being With or, if that is
/// empty, those of From from FromStart on. A few are stores; else, it is a new
/// constant with a quantifier.
std::string Encoder::overwrite(const ArrayTerm &T, const std::string &Start,
                               const std::string &N, const std::string &With,
                               const std::string &From,
                               const std::string &FromStart) {
  if (int64_t Few; constantTerm(N, Few) && Few <= 16) {
    std::string Term = T.Term;
    for (int64_t I = 0; I < Few; ++I) {
      std::string At = num(I);
      std::string V =
          With.empty()
              ? app("select", From, folded(app("+", FromStart, At)))
              : With;
      Term = "(store " + Term + " " + folded(app("+", Start, At)) + " " + V +
             ")";
    }
    return Term;
  }
  std::string Place =
      FromStart == Start ? "pas_i"
                         : app("+", app("-", "pas_i", Start), FromStart);
  std::string Value = With.empty() ? app("select", From, Place) : With;
  std::string C = declare(baseName(static_cast<unsigned>(T.Index)), T.A.sort());
  std::string Sel = app("select", C, "pas_i");
  std::string In = app("and", app("<=", Start, "pas_i"),
                       app("<", "pas_i", Start == "0" ? N : app("+", Start, N)));
  assume("(forall ((pas_i Int)) (! (= " + Sel + " (ite " + In + " " + Value +
         " " + app("select", T.Term, "pas_i") + ")) :pattern (" + Sel + ")))");
  return C;
}

/// FillChar(x, n, v). A whole variable of zeros, or n bytes of an array.
void Encoder::fillChar(ProcCallStmt *S) {
  Expr *X = S->getArgs()[0];
  while (auto *P = llvm::dyn_cast<ParenExpr>(X))
    X = P->getInner();
  SourceLocation At = X->getBeginLoc();
  if (valuesOf(S->getArgs()[2]->getType()).Sort != "Int") {
    unsupported("a FillChar with this value", At);
    return;
  }
  auto Zero = [&](const Values &V) -> std::string {
    if (isFloat(V.Sort))
      return fpLiteral(0, V.Sort);
    if (V.Sort == "Bool")
      return "false";
    if (V.Min > 0 || V.Max < 0)
      unsupported("a FillChar with 0 of a type that does not hold it", At);
    return "0";
  };
  auto Zeros = [&](const ArrayInfo &A) {
    return constArray(A, Zero(A.Elem));
  };

  RecordType *Rec = recordOf(X->getType());
  ArrayInfo A;
  bool Nested = arrayOf(X->getType(), A) && !A.Inner.empty();
  if (Rec || Nested ||
      (llvm::isa<NameRefExpr, FieldExpr>(X) &&
       !valuesOf(X->getType()).Sort.empty())) { // all of it, with 0
    ArrayTerm T;
    VarDecl *V = Rec ? recordName(X) : nullptr;
    int I = -1;
    if (Rec) {
      if (!V || !plain(Rec)) {
        unsupported("a FillChar of this record", At);
        return;
      }
      fields(V, At);
    } else if (Nested) {
      if (!place(X, T))
        return;
      I = T.Index;
    } else {
      I = target(X);
    }
    if (failed())
      return;
    Reads Held(*this);
    if (I >= 0 && Vars[static_cast<unsigned>(I)].IsCell)
      Held.addVar(static_cast<unsigned>(I));
    std::string N = folded(expr(S->getArgs()[1]));
    std::string With = folded(expr(S->getArgs()[2]));
    if (failed())
      return;
    std::optional<int64_t> Size = sizeOf(X->getType());
    int64_t Count = 0;
    if (!Size || !constantTerm(N, Count) || Count != *Size || With != "0" ||
        T.Shared || (!Rec && I < 0)) {
      unsupported("a FillChar of a part of this, or not with 0", At);
      return;
    }
    if (!Rec) {
      unsigned K = static_cast<unsigned>(I);
      std::string Z = Nested ? Zeros(A) : Zero(Vars[K].V);
      if (failed())
        return;
      mayModify(K, At);
      assign(K, Nested ? put(current(K), T.Path, 0, Z) : Z);
      return;
    }
    mayModify(V, At);
    llvm::SmallVector<int, 4> Indices(fields(V, At));
    for (int Field : Indices) {
      unsigned K = static_cast<unsigned>(Field);
      std::string Z = Vars[K].IsArray ? Zeros(Vars[K].A) : Zero(Vars[K].V);
      if (failed())
        return;
      assign(K, Z);
    }
    return;
  }

  ArrayTerm T;
  std::string Start, Room;
  int64_t Size = 0;
  if (!bytes(X, T, Start, Room, Size, /*Write=*/true))
    return;
  Reads Held(*this);
  Held.add(T);
  std::string N = folded(expr(S->getArgs()[1]));
  std::string With = folded(expr(S->getArgs()[2]));
  if (failed())
    return;
  if (T.Shared || T.Index < 0 || T.A.String) {
    unsupported("a FillChar of this", At);
    return;
  }
  if (!multipleOf(N, Size)) {
    unsupported("a FillChar whose size is not a number of elements",
                S->getArgs()[1]->getBeginLoc());
    return;
  }
  if (With == "0") {
    With = Zero(T.A.Elem);
  } else if (Size == 1 && T.A.Elem.Sort == "Int" && T.A.Elem.Min == 0 &&
             T.A.Elem.Max == 255) { // (a byte of any value)
    int64_t B = 0;
    if (!constantTerm(With, B) || B < 0 || B > 255)
      With = app("mod", With, "256");
  } else {
    unsupported("a FillChar of these elements, not with 0", At);
  }
  if (failed())
    return;
  unsigned I = static_cast<unsigned>(T.Index);
  std::string Count = quotient(N, Size);
  check(app("<=", Count, Room), "FillChar writes past the end",
        S->getBeginLoc());
  mayModify(I, At);
  // (all of a static array: a constant one, which needs no quantifier)
  std::string C =
      T.A.Static && Count == Room && Start == range(T.A.Lo, T.A.Hi).Lo
          ? "((as const " + T.A.sort() + ") " + With + ")"
          : overwrite(T, Start, Count, With, "", "");
  assign(I, put(current(I), T.Path, 0, C));
}

/// Move(a, b, n): n bytes, between arrays of the same elements. (The source
/// is what it was before: the two may overlap.)
void Encoder::moveBytes(ProcCallStmt *S) {
  ArrayTerm From, To;
  std::string FromStart, FromRoom, ToStart, ToRoom;
  int64_t FromSize = 0, ToSize = 0;
  if (!bytes(S->getArgs()[1], To, ToStart, ToRoom, ToSize, /*Write=*/true))
    return;
  Reads Held(*this);
  Held.add(To);
  std::string N = folded(expr(S->getArgs()[2]));
  if (failed() ||
      !bytes(S->getArgs()[0], From, FromStart, FromRoom, FromSize,
             /*Write=*/false))
    return;
  SourceLocation At = S->getBeginLoc();
  if (To.Shared || To.Index < 0 || To.A.String || From.A.String) {
    unsupported("a Move of this", At);
    return;
  }
  if (FromSize != ToSize || From.A.Elem.Sort != To.A.Elem.Sort ||
      From.A.Elem.Min != To.A.Elem.Min || From.A.Elem.Max != To.A.Elem.Max) {
    unsupported("a Move between arrays of different elements", At);
    return;
  }
  if (!multipleOf(N, ToSize)) {
    unsupported("a Move whose size is not a number of elements",
                S->getArgs()[2]->getBeginLoc());
    return;
  }
  std::string Count = quotient(N, ToSize);
  check(app("<=", Count, FromRoom), "Move reads past the end", At);
  check(app("<=", Count, ToRoom), "Move writes past the end", At);
  unsigned I = static_cast<unsigned>(To.Index);
  mayModify(I, At);
  handOver(From, At);
  std::string C = overwrite(To, ToStart, Count, "", From.Term, FromStart);
  assign(I, put(current(I), To.Path, 0, C));
}

void Encoder::call(ProcCallStmt *S) {
  if (S->getAsm()) {
    unsupported("an asm block", S->getBeginLoc());
    return;
  }
  if (auto *F = llvm::dyn_cast_or_null<RoutineDecl>(S->getDecl());
      F && (!S->getWith() || selfOf(S->getWith()))) {
    invoke(F, S->getArgs(), S->getBeginLoc(), nullptr,
           S->getWith() ? Receiver::Self : Receiver::None);
    return;
  }
  auto *B = llvm::dyn_cast_or_null<BuiltinDecl>(S->getDecl());
  std::string Name = S->getCallee().Spelling.str();
  if (!B) {
    unsupported("a call of '" + Name + "'" + callText(S->getDecl()),
                S->getBeginLoc());
    return;
  }
  llvm::ArrayRef<Expr *> Args = S->getArgs();
  SourceLocation At = S->getBeginLoc();
  switch (B->getBuiltinKind()) {
  case BuiltinKind::FillChar:
    fillChar(S);
    return;
  case BuiltinKind::Move:
    moveBytes(S);
    return;
  case BuiltinKind::Break:
  case BuiltinKind::Continue:
    if (Loops.empty()) {
      unsupported("'" + Name + "' here", At);
      return;
    }
    (B->getBuiltinKind() == BuiltinKind::Break ? Loops.back().Breaks
                                               : Loops.back().Continues)
        .push_back(flow());
    Path = "false";
    return;
  case BuiltinKind::LoopInvariant: // (with their loop)
  case BuiltinKind::LoopDecreases:
    return;
  case BuiltinKind::Exit: {
    if (!Args.empty()) {
      VarDecl *Res = Cur->getResultVar();
      if (Res && recordOf(Res->getType())) {
        setRecord(Res, At, Args[0]);
        if (failed())
          return;
        leave(At);
        return;
      }
      int I = Res ? variable(Res, At) : -1;
      if (I >= 0 && Vars[static_cast<unsigned>(I)].A.String) {
        ArrayTerm To, From;
        To.Index = I;
        if (!stringValue(Args[0], Vars[static_cast<unsigned>(I)].A.Capacity,
                         From))
          return;
        setText(To, From, At);
        leave(At);
        return;
      }
      if (I >= 0 && Vars[static_cast<unsigned>(I)].A.Dyn) {
        unsigned R = static_cast<unsigned>(I);
        ArrayTerm To, From;
        To.A = Vars[R].A;
        To.Term = current(R);
        if (!dynValue(Args[0], To, From))
          return;
        if (From.A.sort() != To.A.sort() || From.A.Inner != To.A.Inner ||
            !From.A.Dyn) {
          unsupported("this Exit", At);
          return;
        }
        handOver(From, Args[0]->getBeginLoc());
        assign(R, From.Term);
        assign(static_cast<unsigned>(Vars[R].Length), From.Length);
        share(From);
        setSole(R, false);
        leave(At);
        return;
      }
      if (I < 0 || Vars[static_cast<unsigned>(I)].IsArray) {
        unsupported("this Exit", At);
        return;
      }
      std::string V = expr(Args[0]);
      if (failed())
        return;
      store(static_cast<unsigned>(I), V, valuesOf(Args[0]->getType()),
            Args[0]->getBeginLoc());
    }
    leave(At);
    return;
  }
  case BuiltinKind::SetLength:
  case BuiltinKind::Delete:
  case BuiltinKind::Insert:
    editText(S, B->getBuiltinKind());
    return;
  case BuiltinKind::Write:
  case BuiltinKind::Writeln:
    write(S);
    return;
  case BuiltinKind::Halt: // (the program ends: nothing to ensure)
    for (Expr *A : Args)
      expr(A);
    Path = "false";
    return;
  case BuiltinKind::Assert: {
    std::string V = expr(Args[0]);
    check(V, "assertion", At);
    return;
  }
  case BuiltinKind::Inc:
  case BuiltinKind::Dec: {
    bool Up = B->getBuiltinKind() == BuiltinKind::Inc;
    int I = target(Args[0]);
    if (I < 0)
      return;
    // (the variable first, as the compiled program reads it)
    std::string Old = current(static_cast<unsigned>(I));
    Reads Held(*this);
    if (Vars[static_cast<unsigned>(I)].IsCell)
      Held.addVar(static_cast<unsigned>(I));
    std::string By = Args.size() > 1 ? folded(expr(Args[1])) : "1";
    if (failed())
      return;
    Values To = Vars[static_cast<unsigned>(I)].V;
    if (To.Sort != "Int") {
      unsupported("'" + Name + "' of this type: " +
                      typeText(Args[0]->getType()),
                  At);
      return;
    }
    if (Args.size() > 1 &&
        unsignedWithSigned(To, Old,
                           valuesOf(Args[1]->getType()), By)) {
      unsupported("'" + Name + "' of a QWord and a signed number", At);
      return;
    }
    std::string N = app(Up ? "+" : "-", Old, By);
    // ({$Q-} alone leaves the range check of a narrower type: A13. A subrange
    // that goes out of its range holds a value that is not followed)
    if (!overflowChecks(At) &&
        (To.Bits == 64 ||
         (To.Bits && !Directives.isEnabled(CheckDirectives::Range, At,
                                           Opts.RangeChecks))))
      N = wrap(N, To);
    else
      check(within(N, To), std::string("overflow in ") + (Up ? "Inc" : "Dec"),
            At);
    mayModify(static_cast<unsigned>(I), At);
    assign(static_cast<unsigned>(I), N);
    return;
  }
  default:
    unsupported("a call of '" + Name + "'", At);
  }
}

/// if Cond then ThenS else ElseS; where the else part is, for a case statement
/// (Case non-null), its arms from Next on.
void Encoder::branch(const std::string &Cond, Stmt *ThenS, Stmt *ElseS,
                     const CaseStmt *Case, const std::string &Sel, size_t Next) {
  std::string Before = Path;
  std::string C = declare("cond", "Bool");
  assume(app("=", C, Cond));
  State Start = Now;
  Path = both(Before, C);
  stmt(ThenS);
  State Then = Now;
  std::string ThenEnd = Path;
  Now = Start;
  Path = both(Before, app("not", C));
  if (Case)
    caseArms(Case, Sel, Next);
  else
    stmt(ElseS);
  State Else = Now;
  std::string ElseEnd = Path;
  if (failed())
    return;
  // Where the branches meet: a variable either changed is one or the other.
  Now = ThenEnd == "false" ? Else : Then;
  if (ThenEnd == "false") {
    Path = ElseEnd;
  } else if (ElseEnd == "false") {
    Path = ThenEnd;
  } else {
    for (unsigned I = 0; I < Vars.size(); ++I) {
      if (Vars[I].IsCell)
        continue;
      auto At = [&](const State &St) {
        return I < St.size() && !St[I].empty() ? St[I] : Vars[I].Initial;
      };
      std::string T = At(Then), F = At(Else);
      if (T == F)
        continue;
      std::string N = declare(baseName(I), Vars[I].Sort);
      assume(app("=", N, "(ite " + C + " " + T + " " + F + ")"));
      setCurrent(I, N);
    }
    // (neither left: here if and only if we were before)
    if (ThenEnd == both(Before, C) && ElseEnd == both(Before, app("not", C))) {
      Path = Before;
    } else {
      std::string P = declare("path", "Bool");
      assume(app("=", P, app("or", ThenEnd, ElseEnd)));
      Path = P;
    }
  }
}

/// The arms of a case statement from Next on: each is the else part of the
/// one before it; no label matching the selector runs the else part, and is an
/// error (ISO 7185 6.8.3.5) if there is none.
void Encoder::caseArms(const CaseStmt *K, const std::string &Sel, size_t Next) {
  if (failed())
    return;
  if (Next >= K->getArms().size()) {
    if (K->hasElse()) {
      for (Stmt *Sub : K->getElseBody())
        stmt(Sub);
    } else if (LangOpts.Mode == LangMode::ISO) {
      check("false", "no 'case' label matches the selector value", K->getBeginLoc());
    }
    return;
  }
  const CaseArm *Arm = K->getArms()[Next];
  Values V = valuesOf(K->getSelector()->getType());
  auto Label = [&](int64_t X) { // (a QWord's labels are kept as int64)
    return V.Max > INT64_MAX && X < 0 ? unum(static_cast<uint64_t>(X)) : num(X);
  };
  std::string Test = "false";
  for (const CaseLabel *L : Arm->getLabels()) {
    std::string T =
        L->LoValue == L->HiValue
            ? app("=", Sel, Label(L->LoValue))
            : app("and", app("<=", Label(L->LoValue), Sel),
                  app("<=", Sel, Label(L->HiValue)));
    Test = Test == "false" ? T : app("or", Test, T);
  }
  std::string C = declare("label", "Bool");
  assume(app("=", C, Test));
  branch(C, Arm->getBody(), nullptr, K, Sel, Next + 1);
}

void Encoder::caseStmt(const CaseStmt *K) {
  Values V = valuesOf(K->getSelector()->getType());
  if (K->getLowered() || V.Sort != "Int") {
    unsupported("a 'case' on this type", K->getBeginLoc());
    return;
  }
  for (const CaseArm *Arm : K->getArms())
    if (Arm->getGuard() || !Arm->getBindings().empty()) {
      unsupported("a 'case' on a union", K->getBeginLoc());
      return;
    }
  std::string Value = expr(K->getSelector());
  if (failed())
    return;
  std::string Sel = declare("selector", "Int");
  assume(app("=", Sel, Value));
  caseArms(K, Sel, 0);
}

void Encoder::note() {
  Reasons->insert({UnsupportedLine, R.Unsupported});
  R.Unsupported.clear();
  // (what a clause or a call was in the middle of)
  Quiet = InClause = InEnsures = InOld = false;
  Quantified.clear();
  Bound.clear();
  OldBound.clear();
  BoundLength.clear();
  OldBoundLength.clear();
  BoundField.clear();
  OldBoundField.clear();
  Names.clear();
  Expanding.clear();
  Reading.clear();
}

/// Something in E, or around it, is unsupported: notes what else is in it. A
/// part without a value of its own here (an array, an object) is looked at
/// through its parts.
void Encoder::probe(Expr *E) {
  if (!E)
    return;
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E);
      N && llvm::isa_and_nonnull<TypeDecl>(N->getDecl()))
    return; // (the class in TFoo.Create)
  bool Value = E->getType() && !valuesOf(E->getType()).Sort.empty();
  if (Value || (E->getType() && isText(E))) {
    ArrayTerm T;
    if (Value)
      expr(E);
    else
      stringTerm(E, T);
    if (!failed())
      return;
    note();
  }
  parts(E);
}

void Encoder::probeClause(Expr *E) {
  Quiet = InClause = true;
  expr(E);
  Quiet = InClause = false;
  stops();
}

void Encoder::parts(Expr *E) {
  if (auto *P = llvm::dyn_cast<ParenExpr>(E)) {
    probe(P->getInner());
  } else if (auto *U = llvm::dyn_cast<UnaryExpr>(E)) {
    probe(U->getOperand());
  } else if (auto *B = llvm::dyn_cast<BinaryExpr>(E)) {
    if (B->getConstRef())
      return;
    probe(B->getLHS());
    probe(B->getRHS());
  } else if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    for (Expr *A : C->getArgs())
      probe(A);
  } else if (auto *I = llvm::dyn_cast<IndirectCallExpr>(E)) {
    parts(I->getCallee()); // (what is called has no value here)
    for (Expr *A : I->getArgs())
      probe(A);
  } else if (auto *F = llvm::dyn_cast<FormattedExpr>(E)) {
    probe(F->getValue());
    probe(F->getWidth());
    probe(F->getPrecision());
  } else if (auto *T = llvm::dyn_cast<TemplateExpr>(E)) {
    for (Expr *Part : T->getParts())
      probe(Part);
  } else if (auto *X = llvm::dyn_cast<IndexExpr>(E)) {
    probe(X->getBase());
    probe(X->getIndex());
  } else if (auto *S = llvm::dyn_cast<SliceExpr>(E)) {
    probe(S->getBase());
    probe(S->getLo());
    probe(S->getHi());
  } else if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
    probe(F->getBase());
  } else if (auto *D = llvm::dyn_cast<DerefExpr>(E)) {
    probe(D->getBase());
  } else if (auto *C = llvm::dyn_cast<CondExpr>(E)) {
    probe(C->getCond());
    probe(C->getThen());
    probe(C->getElse());
  }
}

void Encoder::parts(Stmt *S) {
  auto All = [&](llvm::ArrayRef<Stmt *> Body) {
    for (Stmt *Sub : Body)
      stmt(Sub);
  };
  auto Loop = [&](llvm::ArrayRef<Stmt *> Body) {
    std::vector<Stmt *> Subs(Body.begin(), Body.end());
    if (Subs.size() == 1)
      if (auto *C = llvm::dyn_cast<CompoundStmt>(Subs[0]))
        Subs.assign(C->getBody().begin(), C->getBody().end());
    for (ProcCallStmt *C : clauses(Subs))
      probeClause(C->getArgs()[0]);
    Loops.push_back({});
    All(Subs);
    Loops.pop_back();
  };
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    probe(A->getValue());
    parts(A->getTarget()); // (which is written, not read)
  } else if (auto *If = llvm::dyn_cast<IfStmt>(S)) {
    probe(If->getCond());
    stmt(If->getThen());
    stmt(If->getElse());
  } else if (auto *K = llvm::dyn_cast<CaseStmt>(S)) {
    probe(K->getSelector());
    for (const CaseArm *Arm : K->getArms())
      stmt(Arm->getBody());
    All(K->getElseBody());
  } else if (auto *C = llvm::dyn_cast<ProcCallStmt>(S)) {
    if (!C->getAsm())
      for (Expr *A : C->getArgs())
        probe(A);
  } else if (auto *C = llvm::dyn_cast<IndirectCallStmt>(S)) {
    parts(C->getCall());
  } else if (auto *W = llvm::dyn_cast<WhileStmt>(S)) {
    probe(W->getCond());
    Loop(W->getBody());
  } else if (auto *Rp = llvm::dyn_cast<RepeatStmt>(S)) {
    probe(Rp->getCond());
    Loop(Rp->getBody());
  } else if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
    probe(F->getInit());
    probe(F->getFinal());
    Loop(F->getBody());
  } else if (auto *In = llvm::dyn_cast<ForInStmt>(S)) {
    probe(In->getCollection());
    Loop(In->getBody());
  } else if (auto *L = llvm::dyn_cast<LabeledStmt>(S)) {
    stmt(L->getBody());
  } else if (auto *T = llvm::dyn_cast<TryStmt>(S)) {
    All(T->getBody());
    for (const ExceptHandler *H : T->getHandlers())
      stmt(H->getBody());
    All(T->getExceptBody());
  } else if (auto *Rs = llvm::dyn_cast<RaiseStmt>(S)) {
    if (Rs->getObject())
      parts(Rs->getObject()); // (the exception's arguments)
  } else if (auto *V = llvm::dyn_cast<VarDeclStmt>(S)) {
    probe(V->getInit());
  } else if (auto *D = llvm::dyn_cast<DestructureStmt>(S)) {
    probe(D->getValue());
  } else if (auto *Sc = llvm::dyn_cast<ScopeStmt>(S)) {
    All(Sc->getBody());
  }
  // (not with: what its names are is not known without it)
}

void Encoder::stmt(Stmt *S) {
  Cells.clear(); // (the one before is done with them)
  if (!Reasons) {
    encode(S);
    return;
  }
  if (!S || !Seen.insert(S).second)
    return;
  size_t Outer = Recording.size(), Around = Loops.size(), In = Tries.size();
  Flow Before = flow();
  encode(S);
  if (!failed())
    return;
  note();
  Recording.resize(Outer);
  Loops.resize(Around);
  Tries.resize(In);
  resume(Before);
  parts(S);
  resume(Before);
}

void Encoder::encode(Stmt *S) {
  if (failed() || !S)
    return;
  if (llvm::isa<EmptyStmt>(S))
    return;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S)) {
    for (Stmt *Sub : C->getBody())
      stmt(Sub);
    return;
  }
  if (auto *A = llvm::dyn_cast<AssignStmt>(S)) {
    if (assignObject(A))
      return;
    if (assignOwned(A))
      return;
    if (ArrayInfo Info; arrayOf(A->getTarget()->getType(), Info)) {
      assignArray(A);
      return;
    }
    if (auto *X = llvm::dyn_cast<IndexExpr>(A->getTarget())) {
      assignElement(A, X);
      return;
    }
    if (llvm::isa_and_nonnull<RecordType>(A->getTarget()->getType())) {
      assignRecord(A);
      return;
    }
    // (the value first, as the compiled program does)
    std::string V = expr(A->getValue());
    if (failed())
      return;
    int I = target(A->getTarget());
    if (I >= 0)
      store(static_cast<unsigned>(I), V, valuesOf(A->getValue()->getType()),
            A->getValue()->getBeginLoc());
    return;
  }
  if (auto *If = llvm::dyn_cast<IfStmt>(S)) {
    std::string Cond = expr(If->getCond());
    if (failed())
      return;
    branch(Cond, If->getThen(), If->getElse(), nullptr, "", 0);
    return;
  }
  if (auto *K = llvm::dyn_cast<CaseStmt>(S)) {
    caseStmt(K);
    return;
  }
  if (auto *C = llvm::dyn_cast<ProcCallStmt>(S)) {
    call(C);
    return;
  }
  if (auto *C = llvm::dyn_cast<IndirectCallStmt>(S)) {
    if (freeObject(C))
      return;
    llvm::ArrayRef<Expr *> Args;
    Receiver On;
    if (RoutineDecl *M = methodOf(C->getCall(), Args, On)) {
      invoke(M, Args, C->getBeginLoc(), nullptr, On);
      return;
    }
    auto *I = llvm::dyn_cast<InheritedExpr>(C->getCall()->getCallee());
    if (I && !I->getMethod() && isSelf(Cur->getSelfVar()))
      return; // (nothing to call: it does nothing)
  }
  if (llvm::isa<WhileStmt>(S) || llvm::isa<RepeatStmt>(S)) {
    loop(S);
    return;
  }
  if (auto *F = llvm::dyn_cast<ForStmt>(S)) {
    forLoop(F);
    return;
  }
  if (auto *Rs = llvm::dyn_cast<RaiseStmt>(S)) {
    raise(Rs);
    return;
  }
  if (auto *T = llvm::dyn_cast<TryStmt>(S)) {
    tryStmt(T);
    return;
  }
  std::string What = llvm::isa<WithStmt>(S) ? "a 'with' statement"
                                            : "this statement: " + stmtText(S);
  unsupported(What, S->getBeginLoc());
}

void Encoder::join(llvm::ArrayRef<Flow> Flows) {
  std::vector<const Flow *> Live;
  for (const Flow &F : Flows)
    if (F.Path != "false")
      Live.push_back(&F);
  if (Live.empty()) {
    Path = "false";
    return;
  }
  resume(*Live.back());
  if (Live.size() == 1)
    return;
  auto At = [&](const State &St, unsigned I) {
    return I < St.size() && !St[I].empty() ? St[I] : Vars[I].Initial;
  };
  for (unsigned I = 0; I < Vars.size(); ++I) {
    if (Vars[I].IsCell)
      continue;
    std::string Term = At(Live.back()->Now, I);
    bool Same = true;
    for (const Flow *F : Live)
      Same &= At(F->Now, I) == Term;
    if (Same || Vars[I].IsSole) {
      setCurrent(I, Same ? Term : "false");
      continue;
    }
    for (size_t K = Live.size() - 1; K-- > 0;)
      Term = "(ite " + Live[K]->Path + " " + At(Live[K]->Now, I) + " " + Term +
             ")";
    std::string N = declare(baseName(I), Vars[I].Sort);
    assume(app("=", N, Term));
    setCurrent(I, N);
  }
  std::string Any = Live[0]->Path;
  for (size_t K = 1; K < Live.size(); ++K)
    Any = app("or", Any, Live[K]->Path);
  std::string P = declare("path", "Bool");
  assume(app("=", P, Any));
  Path = P;
}

/// Evaluates E, whose value does not matter: what can fail in it is checked,
/// and what it changes is forgotten. To: the type of the parameter it is for, or
/// null for a value that is written as text.
bool Encoder::evaluate(Expr *E, Type *To) {
  Expr *In = E;
  while (auto *P = llvm::dyn_cast<ParenExpr>(In))
    In = P->getInner();
  if (auto *F = llvm::dyn_cast<FormattedExpr>(In))
    return evaluate(F->getValue(), nullptr) && evaluate(F->getWidth(), nullptr) &&
           (!F->getPrecision() || evaluate(F->getPrecision(), nullptr));
  Values From = valuesOf(In->getType()), V = To ? valuesOf(To) : From;
  if (!V.Sort.empty() && (To || V.Sort != Ptr)) {
    std::string Term = expr(E);
    if (!failed())
      convert(Term, From, V, E->getBeginLoc());
    return !failed();
  }
  auto *List = llvm::dyn_cast<SetCtorExpr>(In);
  if (List && To && !recordOf(To)) { // (an array of const)
    for (const SetElement &Item : List->getElements()) {
      if (Item.Hi) {
        unsupported("this argument", E->getBeginLoc());
        return false;
      }
      if (!evaluate(Item.Lo, nullptr))
        return false;
    }
    return true;
  }
  ArrayInfo A;
  if (V.Sort == Ptr || (To && !(arrayOf(To, A) && A.String))) {
    unsupported(To ? "an argument of this type: " + typeText(To)
                   : "the text that a pointer points to",
                E->getBeginLoc());
    return false;
  }
  ArrayTerm T;
  return stringValue(E, AnyLength, T); // (cut to fit or not)
}

/// Write and WriteLn: the values are evaluated, and nothing that is followed
/// changes. (An input or output error is another way to end.)
void Encoder::write(ProcCallStmt *S) {
  llvm::ArrayRef<Expr *> Args = S->getArgs();
  SourceLocation At = S->getBeginLoc();
  if (auto *F = Args.empty() || !Args[0]->getType()
                    ? nullptr
                    : llvm::dyn_cast<FileType>(Args[0]->getType())) {
    Expr *In = Args[0];
    while (auto *P = llvm::dyn_cast<ParenExpr>(In))
      In = P->getInner();
    auto *N = llvm::dyn_cast<NameRefExpr>(In);
    auto *D = N && !N->getWith() ? llvm::dyn_cast_or_null<VarDecl>(N->getDecl())
                                 : nullptr;
    if (!F->isText() || !D) { // (a field cannot be a file)
      unsupported(F->isText() ? "writing to this file: " + exprText(In)
                              : "writing to a file that is not a text file",
                  At);
      return;
    }
    // (Output and the like have no place in a modifies clause)
    if (D->getLocation().isValid())
      mayModify(D, At);
    Args = Args.drop_front();
  }
  for (Expr *A : Args)
    if (!evaluate(A, nullptr))
      return;
  std::string Trust = "Write and WriteLn have no output error";
  if (!llvm::is_contained(Trusted, Trust))
    Trusted.push_back(Trust);
}

/// TFoo.Create(...), of which only that it is an object is needed. False if E is
/// something else.
bool Encoder::newObject(Expr *E) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  SourceLocation L = E->getBeginLoc();
  llvm::ArrayRef<Expr *> Args;
  if (auto *C = llvm::dyn_cast<IndirectCallExpr>(E)) {
    Args = C->getArgs();
    E = C->getCallee();
  }
  auto *Call = llvm::dyn_cast<FieldExpr>(E);
  auto *Class = Call ? llvm::dyn_cast<NameRefExpr>(Call->getBase()) : nullptr;
  auto *Written = Class && llvm::isa_and_nonnull<TypeDecl>(Class->getDecl())
                      ? llvm::dyn_cast_or_null<RoutineDecl>(Call->getMember())
                      : nullptr;
  if (!Written || !Written->isConstructor())
    return false;
  RoutineDecl *F = Written->getCanonical() ? Written->getCanonical() : Written;
  std::string Name = Written->getName().Spelling.str();
  bool Lists = false;
  for (const RoutineDecl::Contract &C : F->getContracts()) {
    if (!C.Modifies && !C.Ensures && !C.Decreases) {
      unsupported("a constructor with a requires: '" + Name + "'", L);
      return true;
    }
    Lists |= C.Modifies;
  }
  if (Args.size() != F->getParams().size()) {
    unsupported("a call of '" + Name + "'", L);
    return true;
  }
  for (size_t K = 0; K < Args.size(); ++K) {
    const VarDecl *P = F->getParams()[K];
    if (P->isVarParam() || P->isConstRefParam() || P->isOwned()) {
      unsupported("a var parameter of a constructor", Args[K]->getBeginLoc());
      return true;
    }
    if (!evaluate(Args[K], P->getType()))
      return true;
  }
  if (F->getBuiltin() != TObjectMethod::None)
    return true; // (TObject's and Exception's own: they change nothing else)
  calls(F);
  if (!mayChange(F, Name, Receiver::None, /*New=*/true, L) || !Lists)
    return true;
  if (!llvm::is_contained(R.Relied, F))
    R.Relied.push_back(F);
  std::string Trust = "the contract of " + Name + " holds, and it returns";
  if (!llvm::is_contained(Trusted, Trust))
    Trusted.push_back(Trust);
  return true;
}

/// The way ends here, or goes on in the other part of the try around it.
void Encoder::raise(RaiseStmt *S) {
  if (S->getAddress()) {
    unsupported("a 'raise' at an address", S->getBeginLoc());
    return;
  }
  if (Expr *E = S->getObject(); E && !newObject(E)) {
    if (valuesOf(E->getType()).Sort != Ptr) {
      unsupported("raising this: " + exprText(E), E->getBeginLoc());
      return;
    }
    std::string V = expr(E);
    if (failed())
      return;
    check(app("not", app("=", V, "0")), "'raise' of a nil object",
          S->getBeginLoc());
  }
  if (failed())
    return;
  if (!Tries.empty())
    Tries.back().push_back(flow());
  Path = "false";
}

/// An exception may leave a call of Name, which has done anything it may do and
/// nothing that it ensures. (Outside a try the routine then ends: nothing more
/// is asked of it. Another run-time error ends the program, or is a check.)
void Encoder::mayRaise(const std::string &Name, SourceLocation L) {
  if (Tries.empty() || Path == "false")
    return;
  ++Raises;
  std::string Raised = declare("raised", "Bool");
  std::string Before = Path;
  Path = both(Path, Raised);
  Tries.back().push_back(flow());
  Command C{Command::Chosen,
            "raise " + Name + ": raised=" + Raised + "; free:; when: " + Path, ""};
  C.Line = SM.getPresumedLoc(L).Line;
  R.Commands.push_back(C);
  Path = namedPath(both(Before, app("not", Raised)));
}

/// The routine ends here, after the finally parts around it.
void Encoder::leave(SourceLocation L) {
  for (size_t K = Loops.size(); K-- > 0;)
    if (Loops[K].Finally) {
      Loops[K].Exits.push_back({flow(), L});
      Path = "false";
      return;
    }
  ensures(L);
  Path = "false";
}

/// try: the other part starts where an exception left the try part (see
/// mayRaise), and a finally part also where the try part ends or is left.
void Encoder::tryStmt(TryStmt *S) {
  for (const ExceptHandler *H : S->getHandlers())
    if (H->getVar() && objectOf(H->getVar()->getType())) {
      unsupported("an exception of a class without a constructor", H->getOnLoc());
      return;
    }
  Tries.push_back({});
  if (S->isFinally()) {
    Loops.push_back({});
    Loops.back().Finally = true;
  }
  for (Stmt *Sub : S->getBody())
    stmt(Sub);
  LoopFlows Left;
  if (S->isFinally()) {
    Left = std::move(Loops.back());
    Loops.pop_back();
  }
  std::vector<Flow> Raised = std::move(Tries.back());
  Tries.pop_back();
  if (failed())
    return;
  Flow Done = flow();
  join(Raised);

  if (S->isFinally()) {
    Flow Thrown = flow();
    std::vector<Flow> All{Thrown, Done};
    for (const auto &[F, L] : Left.Exits)
      All.push_back(F);
    All.insert(All.end(), Left.Breaks.begin(), Left.Breaks.end());
    All.insert(All.end(), Left.Continues.begin(), Left.Continues.end());
    join(All);
    for (Stmt *Sub : S->getFinallyBody())
      stmt(Sub);
    if (failed())
      return;
    // Each goes on where it was going.
    Flow End = flow();
    auto After = [&](const Flow &F) {
      return Flow{F.Path == End.Path ? F.Path : both(End.Path, F.Path), End.Now};
    };
    if (!Tries.empty())
      Tries.back().push_back(After(Thrown));
    for (const auto &[F, L] : Left.Exits) {
      resume(After(F));
      if (Path != "false")
        leave(L);
    }
    for (const Flow &F : Left.Breaks)
      Loops.back().Breaks.push_back(After(F));
    for (const Flow &F : Left.Continues)
      Loops.back().Continues.push_back(After(F));
    resume(After(Done));
    return;
  }

  // Which handler it is, is not followed: any, or none of them.
  Flow Caught = flow();
  std::vector<Flow> Ends{Done};
  for (const ExceptHandler *H : S->getHandlers()) {
    std::string On = declare("on", "Bool");
    resume({both(Caught.Path, On), Caught.Now});
    Caught.Path = both(Caught.Path, app("not", On));
    if (VarDecl *E = H->getVar()) {
      int I = variable(E, H->getOnLoc());
      if (I < 0)
        return;
      forget(static_cast<unsigned>(I));
      assume(implies(Path,
                     app("not", app("=", current(static_cast<unsigned>(I)), "0"))));
    }
    stmt(H->getBody());
    if (failed())
      return;
    Ends.push_back(flow());
  }
  if (S->getHandlers().empty() || S->hasElse()) {
    resume(Caught);
    for (Stmt *Sub : S->getExceptBody())
      stmt(Sub);
    if (failed())
      return;
    Ends.push_back(flow());
  } else if (!Tries.empty()) {
    Tries.back().push_back(Caught);
  }
  join(Ends);
}

/// E as it could be written, where it is made only of numbers, variables, fields
/// of Self and of records, Length, High, `+` and `-`; else empty.
std::string Encoder::plainText(Expr *E) {
  if (E->getConversion() || E->getLoweredCode())
    return "";
  if (auto *P = llvm::dyn_cast<ParenExpr>(E))
    return plainText(P->getInner());
  if (auto *I = llvm::dyn_cast<IntegerLiteralExpr>(E))
    return std::to_string(I->getValue());
  if (auto *N = llvm::dyn_cast<NameRefExpr>(E))
    return (llvm::isa_and_nonnull<VarDecl, ConstDecl>(N->getDecl()) &&
            !N->getWith()) ||
                   namedField(E, /*Write=*/false)
               ? N->getName().Spelling.str()
               : "";
  if (auto *F = llvm::dyn_cast<FieldExpr>(E)) {
    auto *B = llvm::dyn_cast<NameRefExpr>(F->getBase());
    return B && llvm::isa_and_nonnull<VarDecl>(B->getDecl()) &&
                   !B->getWith() && llvm::isa_and_nonnull<FieldDecl>(F->getMember())
               ? B->getName().Spelling.str() + "." + F->getField().Spelling.str()
               : "";
  }
  if (auto *C = llvm::dyn_cast<CallExpr>(E)) {
    auto *B = llvm::dyn_cast_or_null<BuiltinDecl>(C->getDecl());
    if (!B || C->getArgs().size() != 1 ||
        (B->getBuiltinKind() != BuiltinKind::Length &&
         B->getBuiltinKind() != BuiltinKind::High) ||
        llvm::isa<IntegerLiteralExpr>(C->getArgs()[0]))
      return "";
    std::string Of = plainText(C->getArgs()[0]);
    return Of.empty() ? ""
                      : (B->getBuiltinKind() == BuiltinKind::Length ? "Length("
                                                                    : "High(") +
                            Of + ")";
  }
  auto *B = llvm::dyn_cast<BinaryExpr>(E);
  if (!B || B->getOperator() ||
      (B->getOp() != BinaryOp::Add && B->getOp() != BinaryOp::Sub) ||
      valuesOf(E->getType()).Sort != "Int")
    return "";
  std::string L = plainText(B->getLHS()), R = plainText(B->getRHS());
  if (L.empty() || R.empty())
    return "";
  if (R.find(' ') != std::string::npos)
    R = "(" + R + ")";
  return L + (B->getOp() == BinaryOp::Add ? " + " : " - ") + R;
}

/// Is variable I a number that the search looks at?
bool Encoder::counts(unsigned I) const {
  const Var &V = Vars[I];
  if (V.IsArray || V.IsLive || V.IsFreed || V.IsOwner || V.IsSole || V.IsCell ||
      V.V.Sort != "Int" || V.V.Character)
    return false;
  if (V.IsLength)
    return true;
  Type *T = V.Field ? V.Field->getType() : V.D->getType();
  return T && T->getBase()->isInteger();
}

/// Does Loop write variable I?
bool Encoder::changes(const Stmt *Loop, unsigned I) const {
  auto It = Known->find(Loop);
  return It != Known->end() && It->second.count({Vars[I].D, Vars[I].Part});
}

/// The Pascal that has the value of Term all through Loop, or empty.
std::string Encoder::termText(const std::string &Term, const Stmt *Loop) {
  if (int64_t N; constantTerm(Term, N))
    return std::to_string(N);
  for (unsigned I = 0; I < Vars.size(); ++I)
    if (counts(I) && current(I) == Term && !changes(Loop, I))
      return shown(Vars[I]);
  char Op;
  std::string A, B;
  if (operands(Term, Op, A, B) && (Op == '+' || Op == '-') && !B.empty())
    if (int64_t N; constantTerm(B, N) && N >= 0)
      if (std::string Text = termText(A, Loop); !Text.empty())
        return Text + " " + Op + " " + std::to_string(N);
  return "";
}

/// C as it is now; empty if it cannot be said (or would add to the script).
std::string Encoder::claimOf(const Candidate &C) {
  size_t Before = R.Commands.size(), Met = Vars.size(), Reads = ReadCommands;
  std::string SelfWas = SelfRef;
  Quiet = InClause = true;
  std::string L = C.Left ? expr(C.Left) : current(static_cast<unsigned>(C.LeftVar));
  std::string Right = failed()          ? ""
                      : C.Right         ? expr(C.Right)
                      : C.RightVar >= 0 ? current(static_cast<unsigned>(C.RightVar))
                                        : C.Term;
  Quiet = InClause = false;
  bool No = failed();
  if (No)
    R.Unsupported.clear();
  if (Vars.size() != Met)
    return "";
  // (what a field of an object is may be said, though)
  if (R.Commands.size() != Before + (ReadCommands - Reads)) {
    R.Commands.resize(Before);
    SelfRef = SelfWas;
    FieldReads.clear();
    RangedReads.clear();
    ShownReads.clear();
    return "";
  }
  if (No)
    return "";
  if (C.Offset)
    Right = app(C.Offset < 0 ? "-" : "+", Right, std::to_string(std::abs(C.Offset)));
  return app(C.Op.c_str(), L, Right);
}

/// What is written after a term to add Offset.
static std::string offsetText(int64_t Offset) {
  return !Offset ? ""
                 : (Offset < 0 ? " - " : " + ") +
                       std::to_string(std::abs(Offset));
}

/// The comparisons of numbers in E, a condition: those that are true when it
/// is (Negate: when it is not). Weaken: as they are one step later.
void Encoder::compare(Expr *E, bool Negate, bool Weaken,
                      std::vector<Candidate> &Out) {
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  auto *B = llvm::dyn_cast<BinaryExpr>(E);
  if (!B || B->getOperator())
    return;
  if (B->getOp() == (Negate ? BinaryOp::Or : BinaryOp::And)) {
    compare(B->getLHS(), Negate, Weaken, Out);
    compare(B->getRHS(), Negate, Weaken, Out);
    return;
  }
  auto IsNumber = [&](Expr *X) {
    Type *T = X->getType();
    return T && T->getBase()->isInteger() && valuesOf(T).Sort == "Int";
  };
  if (!IsNumber(B->getLHS()) || !IsNumber(B->getRHS()))
    return;
  std::string L = plainText(B->getLHS()), R = plainText(B->getRHS());
  if (L.empty() || R.empty())
    return;
  int64_t Number;
  bool Fits = constantTerm(R, Number);
  auto Add = [&](const char *Op, int64_t Offset) {
    Candidate C;
    C.Left = B->getLHS();
    C.Right = B->getRHS();
    C.Op = Op;
    C.Offset = Offset;
    C.Text = L + " " + Op + " " +
             (Fits ? std::to_string(Number + Offset) : R + offsetText(Offset));
    Out.push_back(std::move(C));
  };
  BinaryOp Op = B->getOp();
  if (Op == BinaryOp::Eq || Op == BinaryOp::Ne) {
    if ((Op == BinaryOp::Eq) != Negate) {
      if (!Weaken)
        Add("=", 0);
      return;
    }
    Add("<=", 0);
    Add(">=", 0);
    return;
  }
  bool Less = Op == BinaryOp::Lt || Op == BinaryOp::Le;
  bool Strict = Op == BinaryOp::Lt || Op == BinaryOp::Gt;
  if (!Less && Op != BinaryOp::Gt && Op != BinaryOp::Ge)
    return;
  if (Negate) {
    Less = !Less;
    Strict = !Strict;
  }
  if (Strict && !Weaken)
    Add(Less ? "<" : ">", 0);
  else
    Add(Less ? "<=" : ">=", Strict || !Weaken ? 0 : Less ? 1 : -1);
}

/// What may be an invariant of Loop, which starts now: a number that it changes
/// only grows, or only gets smaller; its condition, as it is a step later (Until:
/// not Cond); what the routine requires and ensures; two numbers change alike.
/// Counter: the variable of a for, which starts at From.
Encoder::Guesses Encoder::guess(const Stmt *Loop, Expr *Cond, bool Until,
                                int Counter, const std::string &From,
                                bool Down) {
  Guesses G;
  G.First = static_cast<unsigned>(R.Guesses.size());
  if (!Known || Quiet || failed() || Path == "false" || !Quantified.empty())
    return G;
  std::vector<Candidate> All;
  std::vector<unsigned> Written;
  std::vector<std::string> Start; // its first value, as it is written
  auto First = [&](const std::string &Constant) {
    std::string Is = "(= " + Constant + " ";
    for (size_t K = R.Commands.size(); K-- > 0;)
      if ((R.Commands[K].K == Command::Assume ||
           R.Commands[K].K == Command::Exact) &&
          llvm::StringRef(R.Commands[K].Text).starts_with(Is))
        return R.Commands[K].Text.substr(Is.size(),
                                         R.Commands[K].Text.size() - Is.size() - 1);
    return Constant;
  };
  auto Pair = [&](unsigned I, const char *Op, int J, const std::string &Term,
                  int64_t Offset, const std::string &Text, bool Exact) {
    Candidate C;
    C.LeftVar = static_cast<int>(I);
    C.Op = Op;
    C.RightVar = J;
    C.Term = Term;
    C.Offset = Offset;
    C.Text = shown(Vars[I]) + " " + Op + " " + Text;
    C.Exact = Exact;
    All.push_back(std::move(C));
  };
  for (unsigned I = 0; I < Vars.size(); ++I)
    if (static_cast<int>(I) != Counter && counts(I) && changes(Loop, I))
      Written.push_back(I);
  for (unsigned I : Written) {
    Start.push_back(First(current(I)));
    std::string Text = termText(Start.back(), Loop);
    bool Exact = !Text.empty();
    if (!Exact && !Own && current(I) == Vars[I].Initial && !Vars[I].IsLength &&
        (Vars[I].D->isParam() || Vars[I].D->getOwner() != Cur)) {
      Text = "old(" + shown(Vars[I]) + ")";
      Exact = true;
    }
    if (Text != "0" && Vars[I].V.Lo != "0" && !Vars[I].IsLength)
      Pair(I, ">=", -1, "0", 0, "0", true);
    if (!Exact)
      Text = "its value before the loop";
    if (Text != "0" || Vars[I].V.Lo != "0")
      Pair(I, ">=", -1, current(I), 0, Text, Exact);
    Pair(I, "<=", -1, current(I), 0, Text, Exact);
  }
  if (Cond)
    compare(Cond, Until, !Until, All);
  for (const RoutineDecl::Contract &C : Cur->getContracts())
    if (!C.Modifies)
      compare(C.Cond, /*Negate=*/false, /*Weaken=*/false, All);
  // (each pair twice: which of them is ahead is not known)
  auto Alike = [&](unsigned I, unsigned J, const std::string &A,
                   const std::string &B) {
    int64_t X, Y;
    if (!constantTerm(A, X) || !constantTerm(B, Y))
      return;
    int64_t Offset = X - Y;
    std::string Text = shown(Vars[J]) + offsetText(Offset);
    Pair(I, "<=", static_cast<int>(J), "", Offset, Text, true);
    Pair(I, ">=", static_cast<int>(J), "", Offset, Text, true);
  };
  if (Written.size() <= 5)
    for (size_t K = 0; K < Written.size(); ++K) {
      if (Counter >= 0 && !Down)
        Alike(Written[K], static_cast<unsigned>(Counter), Start[K], First(From));
      for (size_t N = K + 1; N < Written.size(); ++N)
        Alike(Written[K], Written[N], Start[K], Start[N]);
    }
  // Those that can be said, and are about something that the loop changes.
  State Saved = Now;
  std::set<std::string> Seen;
  for (Candidate &C : All) {
    std::string Here = claimOf(C);
    for (unsigned I = 0; I < Vars.size(); ++I)
      if (static_cast<int>(I) == Counter || changes(Loop, I))
        setCurrent(I, "?");
    std::string There = Here.empty() ? "" : claimOf(C);
    Now = Saved;
    if (Here.empty() || There.empty() || Here == There ||
        !Seen.insert(There).second)
      continue;
    R.Guesses.push_back(
        {C.Text, SM.getPresumedLoc(Loop->getBeginLoc()).Line, C.Exact});
    G.List.push_back(std::move(C));
  }
  return G;
}

/// Says the guesses as they are now. Where: see Command::Guess. Given: when
/// they have to hold.
void Encoder::guessed(const Guesses &G, const char *Where,
                      const std::string &Given) {
  if (failed() || Path == "false")
    return;
  for (size_t K = 0; K < G.List.size(); ++K) {
    std::string Claim = claimOf(G.List[K]);
    // (never so: what could be said at the start can be here. It is not kept
    // then, and nothing is known from it.)
    if (Claim.empty())
      Claim = Where == llvm::StringRef("asked") ? "false" : "true";
    Command C{Command::Guess, implies(Path, implies(Given, Claim)), Where};
    C.Index = G.First + static_cast<unsigned>(K);
    R.Commands.push_back(std::move(C));
  }
}

/// while and repeat. The invariant is checked on entry and where the loop
/// goes round again; between, everything the loop writes is anything the
/// invariant allows.
void Encoder::loop(Stmt *S) {
  auto *While = llvm::dyn_cast<WhileStmt>(S);
  auto *Repeat = llvm::dyn_cast<RepeatStmt>(S);
  Expr *Cond = While ? While->getCond() : Repeat->getCond();
  std::vector<Stmt *> Body;
  if (Repeat)
    Body.assign(Repeat->getBody().begin(), Repeat->getBody().end());
  else if (auto *C = llvm::dyn_cast<CompoundStmt>(While->getBody()))
    Body.assign(C->getBody().begin(), C->getBody().end());
  else
    Body.push_back(While->getBody());
  std::vector<ProcCallStmt *> Cs = clauses(Body);
  HasLoops = true;
  if (llvm::none_of(Cs, isMeasure))
    mayNotEnd("a loop without decreases (line " +
              std::to_string(SM.getPresumedLoc(S->getBeginLoc()).Line) + ")");

  // A clause as a term; the checks inside it are made where it is run.
  auto Value = [&](ProcCallStmt *C) {
    Quiet = InClause = true;
    std::string V = expr(C->getArgs()[0]);
    Quiet = InClause = false;
    return V;
  };
  auto Invariants = [&](const char *Message) {
    for (ProcCallStmt *C : Cs)
      if (!isMeasure(C)) {
        std::string V = Value(C);
        check(V, Message, C->getBeginLoc());
      }
  };

  Invariants("the invariant may not hold on entry");
  Guesses Maybe = guess(S, Cond, Repeat != nullptr, -1, "", false);
  guessed(Maybe, "asked", "true");
  enter(S);
  State Before = Now;
  // Some iteration: what the loop writes is anything.
  if (Known) {
    auto It = Known->find(S);
    if (It != Known->end())
      for (unsigned I = 0; I < Vars.size(); ++I)
        if (It->second.count({Vars[I].D, Vars[I].Part}))
          forget(I);
  }
  auto Assumed = [&] {
    for (ProcCallStmt *C : Cs)
      if (!isMeasure(C)) {
        std::string V = Value(C);
        assume(implies(Path, V));
      }
  };
  size_t Mark = R.Commands.size();
  Assumed();
  chosen("loop", S->getBeginLoc(), Before, {}, Mark);
  guessed(Maybe, "given", "true");

  Flow Out{"false", {}};
  if (While) {
    std::string V = expr(Cond);
    if (failed())
      return;
    std::string C = declare("cond", "Bool");
    assume(app("=", C, V));
    Out = {both(Path, app("not", C)), Now};
    Path = both(Path, C);
  }

  // An iteration starts: the clauses are run.
  std::vector<std::pair<ProcCallStmt *, std::string>> Measures;
  for (ProcCallStmt *C : Cs) {
    InClause = true;
    std::string V = expr(C->getArgs()[0]);
    InClause = false;
    if (failed())
      return;
    if (!isMeasure(C))
      continue;
    std::string M = declare("measure", "Int");
    assume(app("=", M, V));
    check(app(">=", M, "0"), "decreases may be negative: the loop may not end",
          C->getBeginLoc());
    Measures.push_back({C, M});
  }

  Loops.push_back({});
  for (Stmt *Sub : Body)
    stmt(Sub);
  LoopFlows Flows = std::move(Loops.back());
  Loops.pop_back();
  if (failed())
    return;
  Flows.Continues.push_back(flow());
  join(Flows.Continues);

  if (Repeat) {
    std::string V = expr(Cond);
    if (failed())
      return;
    std::string C = declare("cond", "Bool");
    assume(app("=", C, V));
    Out = {both(Path, C), Now};
    Path = both(Path, app("not", C));
  }
  Recording.pop_back();

  // Round again.
  Invariants("the invariant may not be kept by the loop");
  guessed(Maybe, "asked", "true");
  for (auto &[C, Before] : Measures) {
    std::string V = Value(C);
    check(app("<", V, Before),
          "decreases may not get smaller: the loop may not end",
          C->getBeginLoc());
  }
  Flows.Breaks.push_back(Out);
  join(Flows.Breaks);
}

/// for: the same, the counter one of the values between the bounds. After the
/// last iteration, the state is the one it leaves.
void Encoder::forLoop(ForStmt *S) {
  HasLoops = true;
  SourceLocation At = S->getBeginLoc();
  std::string From = expr(S->getInit());
  if (failed())
    return;
  std::string To = expr(S->getFinal());
  if (failed())
    return;
  int Var = target(S->getVar());
  if (Var < 0)
    return;
  unsigned I = static_cast<unsigned>(Var);
  VarDecl *D = Vars[I].D;
  Values V = Vars[I].V;
  if (V.Sort != "Int" || valuesOf(S->getInit()->getType()).Sort != "Int" ||
      valuesOf(S->getFinal()->getType()).Sort != "Int") {
    unsupported("a 'for' loop over these values", At);
    return;
  }
  mayModify(D, At);
  std::string A = declare("from", "Int"), B = declare("to", "Int");
  assume(app("=", A, From));
  assume(app("=", B, To));
  const char *Le = S->isDownto() ? ">=" : "<=";
  std::string Runs = declare("runs", "Bool");
  assume(app("=", Runs, app(Le, A, B)));

  Flow Skipped{both(Path, app("not", Runs)), Now};
  Path = both(Path, Runs);
  Values FromV = valuesOf(S->getInit()->getType());
  Values ToV = valuesOf(S->getFinal()->getType());
  bool Always = Opts.Strict && partial(V);
  if (FromV.Min < V.Min || FromV.Max > V.Max || Always)
    check(within(A, V), "value out of range", S->getInit()->getBeginLoc());
  if (ToV.Min < V.Min || ToV.Max > V.Max || Always)
    check(within(B, V), "value out of range", S->getFinal()->getBeginLoc());

  std::vector<Stmt *> Body;
  if (auto *C = llvm::dyn_cast<CompoundStmt>(S->getBody()))
    Body.assign(C->getBody().begin(), C->getBody().end());
  else
    Body.push_back(S->getBody());
  std::vector<ProcCallStmt *> Cs = clauses(Body);
  // The invariants with the counter at Counter.
  auto Invariants = [&](const std::string &Counter, const std::string &Given,
                        const char *Message) {
    for (ProcCallStmt *C : Cs) {
      Quiet = InClause = true;
      Bound[D] = Counter;
      std::string T = expr(C->getArgs()[0]);
      Bound.clear();
      Quiet = InClause = false;
      if (Message)
        check(implies(Given, T), Message, C->getBeginLoc());
      else
        assume(implies(Path, T));
    }
  };

  Invariants(A, "true", "the invariant may not hold on entry");
  Guesses Maybe = guess(S, nullptr, false, Var, A, S->isDownto());
  auto Guessed = [&](const std::string &Counter, const char *Where,
                     const std::string &Given) {
    State Saved = Now;
    setCurrent(I, Counter);
    guessed(Maybe, Where, Given);
    Now = Saved;
  };
  Guessed(A, "asked", "true");
  enter(S);
  State Before = Now;
  if (Known) {
    auto It = Known->find(S);
    if (It != Known->end())
      for (unsigned J = 0; J < Vars.size(); ++J)
        if (J != I && It->second.count({Vars[J].D, Vars[J].Part}))
          forget(J);
  }
  std::string K = declare(D->getName().Name.str(), "Int");
  // (only where it runs: between bounds the wrong way round is nothing)
  assume(implies(Path, app("and", app(Le, A, K), app(Le, K, B))));
  setCurrent(I, K);
  size_t Mark = R.Commands.size();
  Invariants(K, "true", nullptr);
  chosen("loop", At, Before, {}, Mark, static_cast<int>(I));
  Guessed(K, "given", "true");
  for (ProcCallStmt *C : Cs) { // (run as an iteration starts)
    InClause = true;
    expr(C->getArgs()[0]);
    InClause = false;
  }

  Loops.push_back({});
  for (Stmt *Sub : Body)
    stmt(Sub);
  LoopFlows Flows = std::move(Loops.back());
  Loops.pop_back();
  Recording.pop_back();
  if (failed())
    return;
  if (current(I) != K ||
      (Known && Known->count(S) && Known->find(S)->second.count({D, 0}))) {
    unsupported("a 'for' loop whose body changes its counter", At);
    return;
  }
  Flows.Continues.push_back(flow());
  join(Flows.Continues);

  std::string Next = app(S->isDownto() ? "-" : "+", K, "1");
  Invariants(Next, app("not", app("=", K, B)),
             "the invariant may not be kept by the loop");
  Guessed(Next, "asked", app("not", app("=", K, B)));
  Flow Done{both(Path, app("=", K, B)), Now};
  Flows.Breaks.push_back(Done);
  Flows.Breaks.push_back(Skipped);
  join(Flows.Breaks);
  // (the counter is not to be relied on after the loop)
  forget(I);
}

void Encoder::run() {
  Block *Body = Cur->getBody();
  for (const RoutineDecl *F = Cur; F; F = F->getParent())
    if (F->isGeneric() || F->isTemplateMember() ||
        (F->isLambda() && !F->isLambdaDone())) {
      // (Sema has not looked at it: nothing in it has a type)
      unsupported("a generic routine, which has types only where it is used",
                  Cur->getLocation());
      return;
    }
  if (Cur->isAsync() || Cur->isIterator()) {
    unsupported("an async routine or iterator", Cur->getLocation());
    if (stops())
      return;
  }
  for (VarDecl *P : Cur->getParams()) {
    if (P->isVarParam())
      HasVarParams = true;
    if (ArrayInfo A; P->isConstParam() && (arrayOf(P->getType(), A) ||
                                           recordOf(P->getType())))
      HasRefArrays = true;
    // (those of other types are reported where they are used)
    if (P->isOwned())
      continue;
    ArrayInfo Info;
    if (!valuesOf(P->getType()).Sort.empty() || arrayOf(P->getType(), Info) ||
        recordOf(P->getType()))
      meet(P, Cur->getLocation());
  }
  for (VarDecl *D : Preload)
    meet(D, Cur->getLocation());
  if (Reasons)
    stops();
  // Locals with an initial value. (Of a program: see startOf.)
  for (Decl *D : Own ? llvm::ArrayRef<Decl *>() : Body->getDecls())
    if (auto *V = llvm::dyn_cast<VarDecl>(D); V && V->isInitializedVar()) {
      int I = variable(V, V->getLocation());
      if (I < 0) {
        if (stops())
          return;
        continue;
      }
      const ConstValue &C = V->getInitValue();
      if (C.K != ConstValue::Ordinal) {
        unsupported("this initial value", V->getLocation());
        if (stops())
          return;
        continue;
      }
      assign(static_cast<unsigned>(I),
             Vars[static_cast<unsigned>(I)].V.Sort == "Bool"
                 ? (C.Int ? "true" : "false")
                 : num(C.Int));
    }
  SourceLocation Required; // (the last one)
  for (const RoutineDecl::Contract &C : Cur->getContracts())
    if (!C.Ensures) {
      if (C.Modifies && llvm::isa<FieldExpr>(C.Cond))
        Mine.Named.insert(modified(C));
      if (C.Modifies || C.Decreases)
        continue;
      InClause = true;
      std::string Cond = expr(C.Cond);
      InClause = false;
      if (stops())
        return;
      assume(implies(Path, Cond));
      Required = C.Loc;
    }
  if (!Counting.empty()) // (the entry cannot check it)
    notElidable("a 'requires' has a 'permutation'");
  if (Required.isValid())
    reach("requires", Required);
  for (const RoutineDecl::Contract &C : Cur->getContracts())
    if (C.Decreases) {
      InClause = true;
      std::string V = expr(C.Cond);
      InClause = false;
      if (stops())
        return;
      Measure = declare("measure", "Int");
      assume(app("=", Measure, V));
    }
  stmt(Body->getBody());
  if (Path != "false" || Reasons) {
    SourceLocation End = Body->getBody()->getRange().getEnd();
    ensures(End.isValid() ? End.getLocWithOffset(-3) : Cur->getLocation());
  }
  if (Opts.Strict)
    elidability();
  R.Assumptions.push_back("parameters and globals start with values of their "
                          "types");
  if (HasVarParams)
    R.Assumptions.push_back("var parameters are different variables");
  if (HasRefArrays)
    R.Assumptions.push_back("what is passed by reference does not change "
                            "while the routine runs");
  if (UsesNonLocals)
    R.Assumptions.push_back("no other thread changes globals");
  if (UsesSelf)
    R.Assumptions.push_back("Self is an object that no call frees and no other "
                            "thread changes");
  if (UsesObjects) {
    R.Assumptions.push_back("an object that is not nil is not a freed one, its "
                            "fields hold values of their types, and no other "
                            "thread changes them");
    if (HasVarParams)
      R.Assumptions.push_back("var parameters are not fields of the objects "
                              "that are used");
  }
  for (const std::string &A : Trusted)
    R.Assumptions.push_back(A);
  if (NoEnd.empty() && !failed() && !Reasons)
    for (const RoutineDecl *F : R.Callees)
      if (F != Cur && !Measured.contains(F) &&
          comesBack(const_cast<RoutineDecl *>(F))) {
        mayNotEnd("a recursive call through '" + F->getName().Spelling.str() +
                  "'");
        break;
      }
  if (!NoEnd.empty())
    R.Ends = NoEnd;
  else if (HasLoops || !Measured.empty())
    R.Ends = "yes";
}

/// The same for the method Cur: the object is one more thing that it is given.
/// Its fields are what the entry looks at, so all that the proof takes for
/// granted must be of them, and not of another object that they lead to.
void Encoder::methodElidability() {
  VarDecl *Self = Cur->getSelfVar();
  if (!isSelf(Self) || Cur->getClass()->hasSelfByReference()) {
    notElidable("it is not a method of an object");
    return;
  }
  if (!SelfRef.empty())
    notElidable("it uses Self as a value");
  const Reach &All = reachOf(Cur);
  if (!All.Done || All.All || All.Partly || All.PartlyModified)
    notElidable("it calls a routine that may change any field");
  // Something else may be a dynamic array that it changes: elements that it gets
  // by reference, but also a local variable that is the same array.
  bool Refs = false, Arrays = false;
  for (const VarDecl *P : Cur->getParams())
    Refs |= P->isVarParam() || P->isOutParam() ||
            (P->isConstParam() && valuesOf(P->getType()).Sort.empty() &&
             !P->getType()->isAnsiString());
  for (const Var &V : Vars)
    Arrays |= V.IsArray && V.A.Dyn && !isSelf(V.D);
  for (FieldDecl *F : allFieldsOf(Self->getType())) {
    const bool Changes = All.Modified.contains(F);
    if (!Changes && !All.Named.contains(F))
      continue;
    std::string Name = "the field '" + F->getName().Spelling.str() + "'";
    Values V = valuesOf(F->getType());
    ArrayInfo A;
    const bool Array = V.Sort.empty() && arrayOf(F->getType(), A);
    if (V.Sort == Ptr || (V.Sort.empty() && !Array))
      notElidable(Name + " is of a type that cannot be checked");
    else if (partial(V) && !(getOrdinalBounds(F->getType()).Lo <= 0 &&
                             getOrdinalBounds(F->getType()).Hi >= 0))
      // (a new object has 0 there, until it is set)
      notElidable(Name + " is of a type without 0");
    else if (Array && !A.String && partial(A.Elem))
      notElidable(Name + " is an array of a type with a range");
    if (Array && A.Dyn) {
      Arrays |= Changes;
      if (F->getType()->isOpenArray())
        notElidable(Name + " is of a type that cannot be checked");
    }
    R.Fields.push_back({F, Changes});
  }
  if (Refs && Arrays)
    notElidable("it changes a dynamic array, and gets a parameter by reference");
}

/// Can the proofs of Cur remove its checks? Only if all that they rest on can
/// be checked where code that is not proved calls it: see the entry check in
/// the code generator (emitProofEntry), which knows these kinds of parameters.
void Encoder::elidability() {
  if (Own)
    notElidable("it is not a routine");
  if (Cur->isAsync() || Cur->isIterator() || Cur->isVarArgs())
    notElidable("it is not a plain routine");
  if (Cur->getClass() || Cur->getClassName().isValid())
    methodElidability();
  if (Cur->getParent())
    notElidable("it is a nested routine");
  if (!ObjList.empty())
    notElidable("it uses objects");
  for (const VarDecl *P : Cur->getParams()) {
    std::string Name = "parameter '" + P->getName().Spelling.str() + "'";
    ArrayInfo A;
    RecordType *Rec = recordOf(P->getType());
    if (Values V = valuesOf(P->getType()); V.Sort == Ptr) {
      notElidable(Name + " is of a type that cannot be checked");
    } else if (!V.Sort.empty()) {
      if (P->isOutParam() && partial(V))
        notElidable(Name + " is 'out' and of a type with a range");
    } else if (Rec && plain(Rec)) {
      if (P->isOutParam())
        notElidable(Name + " is an 'out' record");
    } else if (P->getType()->isAnsiString() || P->getType()->isShortString()) {
      // (the entry looks at the characters of the one, see emitEntryTexts, and
      // at the length of the other)
      if (P->isOutParam())
        notElidable(Name + " is an 'out' string");
    } else if (!arrayOf(P->getType(), A) || A.Dyn || A.String) {
      notElidable(Name + " is of a type that cannot be checked");
    } else if (P->isOutParam()) {
      notElidable(Name + " is an 'out' array");
    }
    if (P->isConstRefParam() || P->isCaptured())
      notElidable(Name + " can be reached by another name");
  }
  for (const Var &V : Vars) {
    if (V.IsHeap || V.IsCell) {
      notElidable("it uses the field '" + V.Field->getName().Spelling.str() +
                  "' of an object");
      continue;
    }
    if (V.D->getOwner() == Cur && !V.D->isTypedConst()) {
      if (V.D->isCaptured())
        notElidable("a nested routine uses its variables");
      continue;
    }
    if (V.D->isTypedConst() && V.D->getOwner())
      notElidable("it has the typed constant '" +
                  V.D->getName().Spelling.str() + "' of its own");
    else if (!V.D->isTypedConst())
      notElidable("it uses the variable '" + V.D->getName().Spelling.str() +
                  "' of others");
    else if (!llvm::is_contained(R.Constants, V.D))
      R.Constants.push_back(V.D);
  }
  for (const RoutineDecl::Contract &C : Cur->getContracts())
    if (!C.Ensures && !C.Modifies && !C.Decreases &&
        (!overflowChecks(C.Loc) || wraps(C.Loc) ||
         !Directives.isEnabled(CheckDirectives::Range, C.Loc,
                               Opts.RangeChecks)))
      notElidable("a 'requires' is where checks are off");
}

struct Walker {
  const SourceManager &SM;
  const CheckDirectives &Directives;
  const LangOptions &LangOpts;
  const Options &Opts;
  std::vector<Routine> Out;
  llvm::DenseSet<const RoutineDecl *> Here, Seen;
  /// While the statements of a program or a unit are encoded: see Encoder.
  const llvm::DenseSet<const VarDecl *> *Own = nullptr;
  bool FromZero = false;
  std::map<const RoutineDecl *, Encoder::Reach> Reaches;
  llvm::DenseSet<const VarDecl *> Hidden;
  ObjectFields Objects;

  /// Notes the variables that Ds declares, where no other file sees them.
  void hide(llvm::ArrayRef<Decl *> Ds) {
    for (Decl *D : Ds)
      if (auto *V = llvm::dyn_cast<VarDecl>(D))
        Hidden.insert(V);
  }

  Routine &add(const std::string &Name, SourceLocation L) {
    Routine R;
    R.Name = Name;
    PresumedLoc P = SM.getPresumedLoc(L);
    R.Line = P.Line;
    R.Column = P.Column;
    Out.push_back(std::move(R));
    return Out.back();
  }

  /// The routine that D is, if it has a body.
  static RoutineDecl *withBody(Decl *D) {
    auto *F = llvm::dyn_cast<RoutineDecl>(D);
    if (F && F->getCanonical())
      F = F->getCanonical();
    return F && !F->isExternal() && F->getBody() ? F : nullptr;
  }

  /// Notes in Here the routines that decls will encode.
  void find(llvm::ArrayRef<Decl *> Ds) {
    for (Decl *D : Ds)
      if (RoutineDecl *F = withBody(D); F && Here.insert(F).second)
        find(F->getBody()->getDecls());
  }

  /// Names what each routine rests on, once all are encoded.
  void link() {
    llvm::DenseMap<const RoutineDecl *, std::string> Names;
    for (const Routine &R : Out)
      if (R.Decl)
        Names[R.Decl] = R.Name + " (line " + std::to_string(R.Line) + ")";
    for (Routine &R : Out)
      for (const RoutineDecl *F : R.Relied)
        if (auto It = Names.find(F); It != Names.end())
          R.RestsOn.push_back(It->second);
  }

  void decls(llvm::ArrayRef<Decl *> Ds) {
    for (Decl *D : Ds) {
      RoutineDecl *F = withBody(D);
      if (!F || !Seen.insert(F).second)
        continue;
      auto *Written = llvm::cast<RoutineDecl>(D);
      std::string Name = Written->getName().Spelling.str();
      if (Written->getClassName().isValid())
        Name = Written->getClassName().Spelling.str() + "." + Name;
      Routine &R = add(Name, Written->getLocation());
      R.Decl = F;
      R.Verified = F->hasAttribute("verified");
      encodeAll(R, F);
      decls(F->getBody()->getDecls());
    }
  }

  /// Encodes the body of F as R.
  void encodeAll(Routine &R, RoutineDecl *F) {
    Encoder First(SM, Directives, LangOpts, Opts, Here, R, F);
    setStart(First);
    First.run();
    // A call that changes anything, and a loop, need what is met later:
    // encode again, knowing it.
    auto Clear = [&] {
      R.Commands.clear();
      R.Obligations.clear();
      R.Guesses.clear();
      R.Assumptions.clear();
      R.Ends.clear();
      R.NotElidable.clear();
      R.Callees.clear();
      R.Relied.clear();
      R.Constants.clear();
      R.Fields.clear();
    };
    if ((First.ChangesAll || First.HasLoops) && R.Unsupported.empty()) {
      Clear();
      Encoder Again(SM, Directives, LangOpts, Opts, Here, R, F);
      setStart(Again);
      Again.Preload = First.met();
      Again.Keeps = &First.Writes;
      Again.run();
      if (Again.HasLoops && R.Unsupported.empty()) {
        Clear();
        Encoder Last(SM, Directives, LangOpts, Opts, Here, R, F);
        setStart(Last);
        Last.Preload = Again.met();
        Last.Known = Last.Keeps = &Again.Writes;
        Last.run();
      }
    }
    if (!R.Unsupported.empty()) {
      R.Commands.clear();
      R.Obligations.clear();
      R.Guesses.clear();
      collect(R, F);
    }
  }

  void setStart(Encoder &E) {
    E.Own = Own;
    E.FromZero = FromZero;
    E.Reaches = &Reaches;
    E.Hidden = &Hidden;
    E.Objects = &Objects;
  }

  /// R is unknown: finds all the reasons, by encoding F again as far as what
  /// is unsupported lets it. Only the reasons are kept.
  void collect(Routine &R, RoutineDecl *F) {
    std::set<std::pair<unsigned, std::string>> Reasons;
    std::vector<VarDecl *> Met;
    Encoder::LoopWrites Known;
    for (int Time = 0; Time < 3; ++Time) { // (as in decls)
      Routine Scratch;
      Encoder E(SM, Directives, LangOpts, Opts, Here, Scratch, F);
      setStart(E);
      E.Reasons = &Reasons;
      E.Preload = Met;
      E.Known = Time == 2 ? &Known : nullptr;
      E.Keeps = Time ? &Known : nullptr;
      E.run();
      if (!E.HasLoops && (Time == 1 || !E.ChangesAll))
        break;
      Met = E.met();
      Known = std::move(E.Writes);
    }
    R.Reasons.push_back(R.Unsupported);
    for (const auto &[Line, Why] : Reasons)
      if (Why != R.Unsupported)
        R.Reasons.push_back(Why);
  }

  /// The statements of the program (Main) or of a unit's initialization, with
  /// the declarations of Ds: encoded as a routine without parameters. A unit
  /// that uses this one can have called it before its initialization runs, and
  /// a class constructor runs before the program: then nothing is known of what
  /// the variables hold.
  void block(const std::string &Name, CompoundStmt *Body, bool Main,
             std::initializer_list<llvm::ArrayRef<Decl *>> Ds) {
    if (!Body || llvm::all_of(Body->getBody(), [](const Stmt *S) {
          return llvm::isa<EmptyStmt>(S);
        }))
      return;
    llvm::DenseSet<const VarDecl *> Declared;
    FromZero = Main;
    for (llvm::ArrayRef<Decl *> Some : Ds)
      for (Decl *D : Some) {
        if (auto *V = llvm::dyn_cast<VarDecl>(D))
          Declared.insert(V);
        auto *F = llvm::dyn_cast<RoutineDecl>(D);
        if (F && (F->isClassInit() ||
                  (F->getCanonical() && F->getCanonical()->isClassInit())))
          FromZero = false;
      }
    Own = &Declared;
    Block Statements({}, Body);
    RoutineDecl F(Body->getBeginLoc(), Identifier(), /*IsFunction=*/false, {},
                  /*HasParamList=*/false, nullptr, &Statements,
                  /*IsForward=*/false);
    encodeAll(add(Name, Body->getBeginLoc()), &F);
    Own = nullptr;
  }
};

} // namespace

std::vector<Routine> verify::encode(ProgramDecl *Program, UnitDecl *Unit,
                                    const SourceManager &SM,
                                    const CheckDirectives &Directives,
                                    const LangOptions &LangOpts,
                                    const Options &Opts) {
  Walker W{SM, Directives, LangOpts, Opts, {}, {}, {}, nullptr, false, {}, {}, {}};
  if (Program)
    W.hide(Program->getBlock()->getDecls());
  if (Unit && Unit->getImplementation())
    W.hide(Unit->getImplementation()->getDecls());
  if (Program)
    W.find(Program->getBlock()->getDecls());
  if (Unit && Unit->getInterface())
    W.find(Unit->getInterface()->getDecls());
  if (Unit && Unit->getImplementation())
    W.find(Unit->getImplementation()->getDecls());
  if (Program) {
    W.decls(Program->getBlock()->getDecls());
    W.block("(main program)", Program->getBlock()->getBody(), true,
            {Program->getBlock()->getDecls()});
  }
  if (Unit) {
    if (Unit->getInterface())
      W.decls(Unit->getInterface()->getDecls());
    if (Unit->getImplementation()) {
      W.decls(Unit->getImplementation()->getDecls());
      W.block("(unit initialization)", Unit->getImplementation()->getBody(),
              false,
              {Unit->getInterface() ? Unit->getInterface()->getDecls()
                                    : llvm::ArrayRef<Decl *>(),
               Unit->getImplementation()->getDecls()});
    }
  }
  W.link();
  return std::move(W.Out);
}
