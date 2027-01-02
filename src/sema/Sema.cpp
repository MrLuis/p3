// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- Sema.cpp - Semantic analysis -------------------------------------===//

#include "Checker.h"

using namespace p3;
using namespace p3::detail;


ClassRefType *Checker::classRefOf(ClassType *C){
  ClassRefType *&R = ClassRefs[C];
  if (!R)
    R = Ctx.create<ClassRefType>(C);
  return R;
}


//===--------------------------------------------------------------------===//
// Standard scope
//===--------------------------------------------------------------------===//

Identifier Checker::predeclaredName(llvm::StringRef N){
  llvm::StringRef Interned = Ctx.getStrings().intern(N);
  return {Interned, Interned, SourceLocation()};
}


void Checker::declareStandardScope(){
  auto Ty = [&](llvm::StringRef N, Type *T) {
    Standard.insert(N, Ctx.create<TypeDecl>(SourceLocation(),
                                            predeclaredName(N), T));
  };
  Ty("integer", Ctx.getIntegerType());
  Ty("real", Ctx.getRealType());
  Ty("boolean", Ctx.getBooleanType());
  Ty("char", Ctx.getCharType());
  Ty("text", Ctx.getTextType());
  if (!isISO()) {
    Ty("pointer", Ctx.getUntypedPointerType());
    // Turbo/FPC integer types; longint is integer (32-bit), and double is
    // real.
    Ty("longint", Ctx.getIntegerType());
    Ty("int64", Ctx.getInt64Type());
    // FPC's pointer-sized signed integers (every target is 64-bit).
    Ty("sizeint", Ctx.getInt64Type());
    Ty("ptrint", Ctx.getInt64Type());
    Ty("nativeint", Ctx.getInt64Type());
    Ty("cardinal", Ctx.getCardinalType());
    Ty("longword", Ctx.getCardinalType());
    Ty("dword", Ctx.getCardinalType());
    // Unsigned 64-bit, and FPC's pointer-sized unsigned integers.
    Ty("qword", Ctx.getQWordType());
    Ty("uint64", Ctx.getQWordType());
    Ty("nativeuint", Ctx.getQWordType());
    Ty("ptruint", Ctx.getQWordType());
    Ty("sizeuint", Ctx.getQWordType());
    // FPC's THandle (a file descriptor on Unix): longint.
    Ty("thandle", Ctx.getIntegerType());
    Ty("byte", Ctx.getByteType());
    Ty("word", Ctx.getWordType());
    Ty("shortint", Ctx.getShortIntType());
    Ty("smallint", Ctx.getSmallIntType());
    // Free Pascal's names for the types above by their size.
    Ty("int8", Ctx.getShortIntType());
    Ty("int16", Ctx.getSmallIntType());
    Ty("int32", Ctx.getIntegerType());
    Ty("uint8", Ctx.getByteType());
    Ty("uint16", Ctx.getWordType());
    Ty("uint32", Ctx.getCardinalType());
    Ty("double", Ctx.getRealType());
    Ty("single", Ctx.getSingleType());
    // pchar: a pointer to char, for C strings (external routines).
    auto *PChar = Ctx.create<PointerType>(Ctx.getCharType());
    PChar->setDeclName("pchar");
    Ty("pchar", PChar);
    PCharTy = PChar;
    // Free Pascal's names for the one-byte char (char is AnsiChar there).
    Ty("ansichar", Ctx.getCharType());
    // A 16-bit character code (FPC's widechar; unicodechar is the same).
    Ty("widechar", Ctx.getWideCharType());
    Ty("unicodechar", Ctx.getWideCharType());
    Ty("pansichar", PChar);
    Ty("ansistring", Ctx.getAnsiStringType());
    // Free Pascal's AnsiString(65001) and AnsiString($FFFF).
    Type *UTF8 = Ctx.getAnsiStringType(AnsiStringType::CP_UTF8);
    Type *Raw = Ctx.getAnsiStringType(AnsiStringType::CP_None);
    Ty("utf8string", UTF8);
    Ty("rawbytestring", Raw);
    Ty("shortstring", Ctx.getShortStringType());
    // Free Pascal's pointers to the types above (names of one type are one
    // pointer type).
    auto Ptr = [&](Type *Pointee, std::initializer_list<llvm::StringRef> Names) {
      auto *P = Ctx.create<PointerType>(Pointee);
      P->setDeclName(*Names.begin());
      for (llvm::StringRef N : Names)
        Ty(N, P);
    };
    Ptr(Ctx.getByteType(), {"pbyte", "puint8"});
    Ptr(Ctx.getShortIntType(), {"pshortint", "pint8"});
    Ptr(Ctx.getWordType(), {"pword", "puint16"});
    Ptr(Ctx.getSmallIntType(), {"psmallint", "pint16"});
    Ptr(Ctx.getIntegerType(), {"pinteger", "plongint", "pint32"});
    Ptr(Ctx.getCardinalType(), {"pcardinal", "plongword", "pdword", "puint32"});
    Ptr(Ctx.getInt64Type(), {"pint64", "psizeint", "pptrint", "pnativeint"});
    Ptr(Ctx.getQWordType(),
        {"pqword", "puint64", "psizeuint", "pptruint", "pnativeuint"});
    Ptr(Ctx.getBooleanType(), {"pboolean"});
    Ptr(Ctx.getRealType(), {"pdouble"});
    Ptr(Ctx.getSingleType(), {"psingle"});
    Ptr(Ctx.getWideCharType(), {"pwidechar", "punicodechar"});
    Ptr(Ctx.getAnsiStringType(), {"pansistring"});
    Ptr(UTF8, {"putf8string"});
    Ptr(Raw, {"prawbytestring"});
    Ptr(Ctx.getShortStringType(), {"pshortstring"});
    Ptr(Ctx.getUntypedPointerType(), {"ppointer"});
    Ptr(PChar, {"ppchar", "ppansichar"});
    declareTGUID();
  }

  if (LangOpts.Mode == LangMode::TP)
    declareVarRec();
  if (LangOpts.ObjKeywords) {
    declareTObject();
    declareTMethod();
    declareVarRec();
    declareException();
    declareInterfacedObject();
    declareSharedObject();
  }

  // The standard files (ISO 7185 6.10).
  for (llvm::StringRef N : {"input", "output"}) {
    auto *V = Ctx.create<VarDecl>(predeclaredName(N), nullptr);
    V->setType(Ctx.getTextType());
    Standard.insert(N, V);
  }

  auto Const = [&](llvm::StringRef N, Type *T, int64_t V) {
    Standard.insert(N, Ctx.create<ConstDecl>(SourceLocation(),
                                             predeclaredName(N), T,
                                             ConstValue::ordinal(V)));
  };
  Const("false", Ctx.getBooleanType(), 0);
  Const("true", Ctx.getBooleanType(), 1);
  Const("maxint", Ctx.getIntegerType(), PascalMaxInt);
  if (!isISO()) { // code pages, for AnsiString(N)
    Const("cp_acp", Ctx.getIntegerType(), AnsiStringType::CP_Default);
    Const("cp_utf8", Ctx.getIntegerType(), AnsiStringType::CP_UTF8);
    Const("cp_none", Ctx.getIntegerType(), AnsiStringType::CP_None);
  }

#define BUILTIN_PROC(ID, NAME)                                                 \
if ((!isTPOnly(BuiltinKind::ID) || !isISO()) &&                              \
    (!isObjFPCOnly(BuiltinKind::ID) || LangOpts.ObjKeywords))                \
  Standard.insert(NAME, Ctx.create<BuiltinDecl>(predeclaredName(NAME),       \
                                                BuiltinKind::ID, true));
#define BUILTIN_FUNC(ID, NAME)                                                 \
if ((!isTPOnly(BuiltinKind::ID) || !isISO()) &&                              \
    (!isObjFPCOnly(BuiltinKind::ID) || LangOpts.ObjKeywords))                \
  Standard.insert(NAME, Ctx.create<BuiltinDecl>(predeclaredName(NAME),       \
                                                BuiltinKind::ID, false));
#include "p3/AST/Builtins.def"
}


/// Identifier for a predeclared member: lookup name lowercase, spelled
/// as in Free Pascal.
Identifier Checker::memberName(llvm::StringRef Spelling){
  return {Ctx.getStrings().intern(Spelling.lower()),
          Ctx.getStrings().intern(Spelling), SourceLocation()};
}


/// Turbo/FPC builtins, predeclared only with --mode=tp.
bool Checker::isTPOnly(BuiltinKind K){
  switch (K) {
  case BuiltinKind::Break: case BuiltinKind::Continue: case BuiltinKind::Exit:
  case BuiltinKind::Inc: case BuiltinKind::Dec: case BuiltinKind::Delete:
  case BuiltinKind::Insert: case BuiltinKind::SetLength: case BuiltinKind::Slice:
  case BuiltinKind::Length: case BuiltinKind::Copy:
  case BuiltinKind::Pos: case BuiltinKind::Concat: case BuiltinKind::UpCase:
  case BuiltinKind::GetMem: case BuiltinKind::FreeMem:
  case BuiltinKind::ReallocMem: case BuiltinKind::FillChar:
  case BuiltinKind::Move: case BuiltinKind::Halt: case BuiltinKind::SizeOf:
  case BuiltinKind::Assert:
  case BuiltinKind::LoopInvariant: case BuiltinKind::LoopDecreases:
  case BuiltinKind::OffsetOf: case BuiltinKind::Embed:
  case BuiltinKind::Low: case BuiltinKind::High: case BuiltinKind::Assigned:
  case BuiltinKind::ParamCount: case BuiltinKind::ParamStr:
  case BuiltinKind::Assign: case BuiltinKind::Close: case BuiltinKind::Flush:
  case BuiltinKind::BlockRead: case BuiltinKind::BlockWrite:
  case BuiltinKind::Seek: case BuiltinKind::FilePos:
  case BuiltinKind::FileSize: case BuiltinKind::GetFileHandle:
    return true;
  case BuiltinKind::BEtoN: case BuiltinKind::NtoBE: case BuiltinKind::LEtoN:
  case BuiltinKind::NtoLE: case BuiltinKind::SwapEndian:
  case BuiltinKind::PopCnt: case BuiltinKind::CountTrailingZeros:
  case BuiltinKind::CountLeadingZeros: case BuiltinKind::VectorMask:
  case BuiltinKind::VectorLoad: case BuiltinKind::VectorStore:
  case BuiltinKind::VectorSelect: case BuiltinKind::VectorMin:
  case BuiltinKind::VectorMax: case BuiltinKind::VectorAbs:
  case BuiltinKind::VectorSum: case BuiltinKind::VectorAny:
  case BuiltinKind::VectorAll: case BuiltinKind::VectorSqrt:
  case BuiltinKind::VectorLen: case BuiltinKind::VectorWhile:
  case BuiltinKind::VectorFma: case BuiltinKind::VectorShuffle:
  case BuiltinKind::VectorLookup16: case BuiltinKind::VectorDot:
  case BuiltinKind::TileZero: case BuiltinKind::TileMopa:
  case BuiltinKind::TileMops: case BuiltinKind::TileLoadRow:
  case BuiltinKind::TileStoreRow:
  case BuiltinKind::DoubleToBits: case BuiltinKind::BitsToDouble:
  case BuiltinKind::PointerAddress: case BuiltinKind::SpanToString:
  case BuiltinKind::SpanCopy: case BuiltinKind::SpanFill:
    return true;
  case BuiltinKind::AssignFile: case BuiltinKind::CloseFile:
  case BuiltinKind::ExceptAddr:
    return true; // (and objfpc only: see isObjFPCOnly)
  default:
    return false;
  }
}


/// Free Pascal's objpas built-ins, predeclared only with --mode=objfpc.
bool Checker::isObjFPCOnly(BuiltinKind K){
  return K == BuiltinKind::AssignFile || K == BuiltinKind::CloseFile ||
         K == BuiltinKind::ExceptAddr || K == BuiltinKind::OffsetOf ||
         K == BuiltinKind::Embed ||
         K == BuiltinKind::AddChecked ||
         K == BuiltinKind::SubChecked || K == BuiltinKind::MulChecked ||
         K == BuiltinKind::Wait || K == BuiltinKind::WhenAll ||
         K == BuiltinKind::WhenAny || K == BuiltinKind::IteratorNext ||
         K == BuiltinKind::IteratorValue;
}


//===--------------------------------------------------------------------===//
// Diagnostics helpers
//===--------------------------------------------------------------------===//

/// The visible name closest to Name (edit distance), for "did you mean".
std::string Checker::suggest(llvm::StringRef Name) const{
  // Allow one edit for short names, else a third of the length (at least
  // two, so a swapped pair of letters is found).
  unsigned Best =
      (Name.size() <= 3 ? 1 : std::max<unsigned>(2, Name.size() / 3)) + 1;
  std::string Result;
  // Inner scopes win; within a scope, the closest name, and among equally
  // close ones the alphabetically first (independent of hash order, so
  // the self-hosted compiler can match it).
  for (const Scope *S = Cur; S; S = S->getParent()) {
    unsigned ScopeBest = Best;
    std::string ScopeResult;
    S->forEachName([&](llvm::StringRef Candidate) {
      // (labels; generic routines' keys, F<1>)
      if (Candidate.starts_with("#") || Candidate.ends_with(">") ||
          Candidate == Name)
        return;
      unsigned D = Name.edit_distance(Candidate, true, Best - 1);
      if (D < ScopeBest || (D == ScopeBest && D < Best && Candidate < ScopeResult)) {
        ScopeBest = D;
        ScopeResult = Candidate.str();
      }
    });
    if (ScopeBest < Best) {
      Best = ScopeBest;
      Result = ScopeResult;
    }
  }
  return Result;
}


std::string Checker::didYouMean(llvm::StringRef Name) const{
  std::string S = suggest(Name);
  if (S.empty())
    return "";
  // Show the name as it was declared (Point, not point).
  if (Decl *D = Cur->lookup(S); D && !D->getName().Spelling.empty())
    S = D->getName().Spelling.str();
  return "; did you mean '" + S + "'?";
}


void Checker::diagUndeclared(const Identifier &Id){
  // In a record's static method, the record's instance members.
  for (RoutineDecl *R = CurRoutine; R; R = R->getParent())
    if (R->isStatic() && R->getClass()) {
      if (Decl *D = R->getClass()->findMember(Id.Name)) {
        Diags.error(Id.Loc,
                    (isInstanceMember(D) ? "instance member '"
                                         : "class method '") +
                        Id.Spelling +
                        "' cannot be used in a static class method",
                    {Id.getRange()});
        noteDeclaredHere(D);
        return;
      }
      break;
    }
  if (Id.Name.contains(UnitQualifierSeparator)) {
    size_t Dot = Id.Spelling.rfind('.');
    // unit.name: the unit is used (the parser saw it), the name is not in it
    Diags.error(Id.Loc,
                "'" + Id.Spelling.substr(Dot + 1) + "' is not declared in the "
                "interface of unit '" + Id.Spelling.substr(0, Dot) + "'",
                {Id.getRange()});
    return;
  }
  if (isGenericName(Id.Name)) {
    Diags.error(Id.Loc,
                "'" + Id.Spelling + "' is a generic; give its type "
                "arguments: specialize " + Id.Spelling + "<...>",
                {Id.getRange()});
    return;
  }
  Diags.error(Id.Loc,
              "use of undeclared identifier '" + Id.Spelling + "'" +
                  didYouMean(Id.Name),
              {Id.getRange()});
}


/// A use (named Id) of D: warnings for its hint directives (deprecated,
/// experimental, platform, library, unimplemented), as in Free Pascal.
void Checker::warnHints(Decl *D, const Identifier &Id){
  unsigned char H = D ? D->getHints() : 0;
  if (!H || !Diags.isWarningEnabled("deprecated"))
    return;
  std::string Name = "'" + D->getName().Spelling.str() + "'";
  auto Warn = [&](const std::string &What) {
    Diags.warning("deprecated", Id.Loc, Name + What, {Id.getRange()});
  };
  if (H & Decl::HintDeprecated)
    Warn(" is deprecated" + (D->getHintMessage().empty()
                                 ? std::string()
                                 : ": " + D->getHintMessage().str()));
  if (H & Decl::HintExperimental)
    Warn(" is experimental");
  if (H & Decl::HintPlatform)
    Warn(" is not portable (platform-specific)");
  if (H & Decl::HintLibrary)
    Warn(" belongs to a library");
  if (H & Decl::HintUnimplemented)
    Warn(" is not implemented");
  noteDeclaredHere(D);
}


void Checker::noteDeclaredHere(Decl *D){
  if (!D->isPredeclared())
    Diags.note(D->getLocation(),
               "'" + D->getName().Spelling + "' declared here");
}


void Checker::declare(Decl *D){
  const Identifier &Id = D->getName();
  if (Decl *Prev = Cur->insert(Id.Name, D)) {
    Diags.error(Id.Loc, "redefinition of '" + Id.Spelling + "'",
                {Id.getRange()});
    if (!Prev->isPredeclared())
      Diags.note(Prev->getLocation(), "previous definition is here");
  }
}


/// A routine's calling convention in a message (see CallConv).
const char *Checker::callConvDesc(bool CDecl){
  return CDecl ? "'cdecl'" : "'stdcall' (the default)";
}


/// Type-checks E once (later calls return the cached type).
Type *Checker::check(Expr *E){
  bool Allow = AllowUntyped;
  AllowUntyped = false;
  if (Type *Cached = E->getType())
    return Cached;
  Type *T = visitExpr(E);
  if (RoutineDecl *CT = compiletimeRoutine())
    checkCompiletimeExpr(CT, E, T);
  if (T->isUntyped() && !Allow) {
    auto *N = llvm::dyn_cast<NameRefExpr>(E);
    Diags.error(E->getBeginLoc(),
                "'" + (N ? N->getName().Spelling : llvm::StringRef("?")) +
                    "' is an untyped parameter: use a typecast such as "
                    "longint(" +
                    (N ? N->getName().Spelling : llvm::StringRef("x")) +
                    "), its address, or pass it to an untyped parameter",
                {E->getRange()});
    T = errorType();
  }
  E->setType(T);
  if (isManaged(T))
    markUsesManaged();
  if (llvm::isa<CallExpr>(E) || llvm::isa<IndirectCallExpr>(E)) {
    if (T->isPointer())
      checkArenaCall(E);
    checkArenaEffects(E);
  }
  return T;
}

Type *Checker::checkAllowingUntyped(Expr *E){
  AllowUntyped = true;
  Type *T = check(E);
  AllowUntyped = false;
  return T;
}


/// The current routine has a try statement (see hasTry).
void Checker::markHasTry(){
  if (!CurRoutine)
    return;
  CurRoutine->setHasTry();
  if (RoutineDecl *C = CurRoutine->getCanonical())
    C->setHasTry();
}


/// The current routine computes a managed value (see usesManaged).
void Checker::markUsesManaged(){
  if (!CurRoutine)
    return;
  CurRoutine->setUsesManaged();
  if (RoutineDecl *C = CurRoutine->getCanonical())
    C->setUsesManaged();
}


void Checker::checkBlock(Block &B){
  declareAll(B);
  finishBlock(B, /*WarnUnused=*/true);
}


/// static assert(Cond, 'message'): the condition is a boolean constant, true.
/// Under a failed static assert whose condition is a comparison, the values
/// of its two sides.
void Checker::noteComparedValues(Expr *Cond){
  Expr *E = Cond;
  while (auto *P = llvm::dyn_cast<ParenExpr>(E))
    E = P->getInner();
  auto *B = llvm::dyn_cast<BinaryExpr>(E);
  if (!B)
    return;
  switch (B->getOp()) {
  case BinaryOp::Eq: case BinaryOp::Ne: case BinaryOp::Lt:
  case BinaryOp::Le: case BinaryOp::Gt: case BinaryOp::Ge: break;
  default: return;
  }
  auto L = fold(B->getLHS()), R = fold(B->getRHS());
  if (!L || !R)
    return;
  std::string Left, Right;
  if (L->Value.K == ConstValue::String || R->Value.K == ConstValue::String) {
    // as literals: quotes doubled, control characters as #n
    auto Literal = [&](Expr *Side, std::string &Out) {
      std::string S;
      if (!constantText(Side, S))
        return false;
      bool Open = false;
      for (char C : S) {
        auto U = static_cast<unsigned char>(C);
        bool Control = U < 32 || U == 127;
        if (Control == Open) {
          Out += '\'';
          Open = !Open;
        }
        if (Control)
          Out += "#" + std::to_string(U);
        else
          Out += C == '\'' ? std::string("''") : std::string(1, C);
      }
      if (Open)
        Out += '\'';
      if (S.empty())
        Out = "''";
      return true;
    };
    if (!Literal(B->getLHS(), Left) || !Literal(B->getRHS(), Right))
      return;
  } else {
    auto Text = [&](const Constant &C, int Precision) {
      if (C.Value.K != ConstValue::Real)
        return formatValue(C.Ty, C.Value.Int);
      char Buffer[40];
      std::snprintf(Buffer, sizeof(Buffer), "%.*g", Precision, C.Value.RealVal);
      return std::string(Buffer);
    };
    Left = Text(*L, 15);
    Right = Text(*R, 15);
    // two reals that differ only past 15 digits
    if (Left == Right && asReal(*L) != asReal(*R)) {
      Left = Text(*L, 17);
      Right = Text(*R, 17);
    }
  }
  Diags.note(E->getBeginLoc(),
             "left side is " + Left + ", right side is " + Right,
             {E->getRange()});
}


void Checker::checkStaticAssert(const StaticAssert &A){
  auto C = evaluateConstant(A.Cond, "the condition of a static assert");
  if (!C)
    return;
  if (!C->Ty->isBoolean()) {
    Diags.error(A.Cond->getBeginLoc(),
                "the condition of a static assert must be boolean",
                {A.Cond->getRange()});
    return;
  }
  std::string Msg;
  if (A.Msg) {
    auto M = evaluateConstant(A.Msg, "the message of a static assert");
    if (M && !constantText(A.Msg, Msg)) // a string, or a string of one char
      Diags.error(A.Msg->getBeginLoc(),
                  "the message of a static assert must be a string",
                  {A.Msg->getRange()});
  }
  if (C->Value.Int == 0) {
    Diags.error(A.Loc,
                Msg.empty() ? "static assertion failed"
                            : "static assertion failed: " + Msg,
                {A.Range});
    noteComparedValues(A.Cond);
  }
}


void Checker::checkStaticAsserts(llvm::ArrayRef<StaticAssert> Asserts){
  for (const StaticAssert &A : Asserts)
    checkStaticAssert(A);
}


void Checker::declareAll(Block &B){
  // The static asserts, each where it stands: after the declaration before it.
  llvm::ArrayRef<StaticAssert> Asserts = B.getStaticAsserts();
  llvm::SmallVector<bool, 4> Done(Asserts.size(), false);
  auto RunAfter = [&](const Decl *D) {
    for (size_t I = 0; I < Asserts.size(); ++I)
      if (!Done[I] && Asserts[I].After == D) {
        Done[I] = true;
        checkStaticAssert(Asserts[I]);
      }
  };
  RunAfter(nullptr);
  // `const X = Embed(...)` becomes a variable, put in X's place
  llvm::SmallVector<std::pair<Decl *, Decl *>, 2> Embedded;
  for (Decl *D : B.getDecls()) {
    if (Diags.shouldStop())
      return;
    if (!llvm::isa<TypeDecl>(D)) {
      resolvePendingPointers();
      checkPendingClasses();
    }
    switch (D->getKind()) {
    case Decl::DK_Const: {
      auto *C = llvm::cast<ConstDecl>(D);
      if (CallExpr *E = embedCall(C->getInit())) {
        if (VarDecl *V = declareEmbedded(C, E))
          Embedded.push_back({C, V});
      } else {
        declareConst(C);
      }
      break;
    }
    case Decl::DK_Type:    declareType(llvm::cast<TypeDecl>(D)); break;
    case Decl::DK_Var:     declareVar(llvm::cast<VarDecl>(D)); break;
    case Decl::DK_Routine: declareRoutine(llvm::cast<RoutineDecl>(D)); break;
    case Decl::DK_Label: {
      auto *L = llvm::cast<LabelDecl>(D);
      L->setOwner(CurRoutine);
      if (Decl *Prev = Cur->insert(labelKey(L->getName().Name), L)) {
        Diags.error(L->getLocation(),
                    "label " + L->getName().Name + " is declared twice",
                    {L->getName().getRange()});
        Diags.note(Prev->getLocation(), "previous declaration is here");
      }
      break;
    }
    default: llvm_unreachable("unexpected declaration in block");
    }
    if (!Asserts.empty()) {
      resolvePendingPointers();
      checkPendingClasses();
      RunAfter(D);
    }
  }
  if (!Embedded.empty()) {
    llvm::SmallVector<Decl *, 16> Decls(B.getDecls().begin(),
                                        B.getDecls().end());
    for (auto &[Const, Var] : Embedded)
      std::replace(Decls.begin(), Decls.end(), Const, Var);
    B.setDecls(Ctx.copyArray<Decl *>(Decls));
  }
  resolvePendingPointers();
  checkPendingClasses();
  for (size_t I = 0; I < Asserts.size(); ++I) // (after a declaration not in the block)
    if (!Done[I])
      checkStaticAssert(Asserts[I]);
}


void Checker::finishBlock(Block &B, bool WarnUnused){
  // ISO 7185 6.1.4: every forward declaration needs a definition in the
  // same block.
  for (Decl *D : B.getDecls())
    if (auto *R = llvm::dyn_cast<RoutineDecl>(D);
        R && R->isForward() && isUndefinedHeading(R))
      Diags.error(R->getName().Loc,
                  "'" + R->getName().Spelling +
                      "' is declared forward but never defined",
                  {R->getName().getRange()});
  checkMethodsImplemented(B);
  CompoundStmt *SavedBody = RoutineBody;
  RoutineBody = B.getBody();
  unsigned SavedHandlers = HandlerDepth;
  int SavedFinally = FinallyLoopDepth;
  HandlerDepth = 0;
  FinallyLoopDepth = -1;
  OwnedFlow *SavedFlow = Flow;
  OwnedFlow BlockFlow;
  BlockFlow.S.Valid = LiveBit;
  Flow = &BlockFlow;
  for (Decl *D : B.getDecls())
    if (auto *V = llvm::dyn_cast<VarDecl>(D);
        V && V->isOwned() && !V->isAutoFree())
      ownedDeclare(V);
    else if (auto *PV = llvm::dyn_cast<VarDecl>(D))
      arenaTrackPtr(PV);
  bool SavedNullSafe = NullSafeHere;
  bool SavedNilPointers = NilPointersHere;
  NullSafeHere = B.isNullSafe() && LangOpts.ObjKeywords;
  NilPointersHere = B.isNilPointers() && LangOpts.Mode != LangMode::ISO;
  if (anyNullSafety())
    nullTrackBlock(B);
  std::vector<Decl *> *SavedInline = InlineVars;
  std::vector<Decl *> BlockInline;
  InlineVars = &BlockInline;
  visitStmt(B.getBody());
  if (CurRoutine && CurRoutine->getBody() == &B)
    nullCheckEnd(B.getBody()->getRange().getEnd().getLocWithOffset(-3),
                 /*AtExit=*/false);
  NullSafeHere = SavedNullSafe;
  NilPointersHere = SavedNilPointers;
  InlineVars = SavedInline;
  Flow = SavedFlow;
  if (!BlockInline.empty()) { // they are the block's too, after the others
    BlockInline.insert(BlockInline.begin(), B.getDecls().begin(),
                       B.getDecls().end());
    B.setDecls(Ctx.copyArray<Decl *>(BlockInline));
  }
  HandlerDepth = SavedHandlers;
  FinallyLoopDepth = SavedFinally;
  RoutineBody = SavedBody;

  for (Decl *D : B.getDecls())
    if (auto *V = llvm::dyn_cast<VarDecl>(D); WarnUnused && V && !Used.count(V))
      Diags.warning("unused-variable", V->getLocation(),
                    "variable '" + V->getName().Spelling +
                        "' is declared but never used",
                    {V->getName().getRange()});

  // ISO 7185 6.8.1: every declared label prefixes exactly one statement.
  for (Decl *D : B.getDecls())
    if (auto *L = llvm::dyn_cast<LabelDecl>(D);
        L && !L->getTarget() &&
        Cur->lookupLocal(labelKey(L->getName().Name)) == L) // not a duplicate
      Diags.error(L->getLocation(),
                  "label " + L->getName().Name +
                      " is declared but does not label any statement",
                  {L->getName().getRange()});
}


void Checker::checkGotos(){
  for (PendingGoto &G : PendingGotos) {
    LabelDecl *L = G.S->getDecl();
    if (!L || !L->getTarget())
      continue;
    bool OK;
    if (L->getOwner() == G.From) {
      OK = llvm::is_contained(G.Containers, L->getTarget()) ||
           (L->getSequence() &&
            llvm::is_contained(G.Containers, L->getSequence()));
    } else {
      // A goto out of a nested routine may only target the outermost
      // statement sequence of the enclosing block.
      OK = L->isTopLevel();
      if (OK) {
        L->setNonLocal();
        if (!L->getIndex())
          L->setIndex(++NonLocalLabelCount[L->getOwner()]);
      }
    }
    if (!OK) {
      Diags.error(G.S->getBeginLoc(),
                  "'goto " + L->getName().Name +
                      "' jumps into a statement that does not contain it",
                  {G.S->getRange()});
      Diags.note(L->getTarget()->getBeginLoc(),
                 "label " + L->getName().Name +
                     " is here; it can only be reached from its own "
                     "statement sequence");
    }
  }
}


void Checker::checkProgramParams(ProgramDecl &P){
  llvm::StringMap<SourceLocation> Seen;
  for (const Identifier &Param : P.getParams()) {
    auto [It, Inserted] = Seen.try_emplace(Param.Name, Param.Loc);
    if (!Inserted) {
      Diags.error(Param.Loc,
                  "duplicate program parameter '" + Param.Spelling + "'",
                  {Param.getRange()});
      Diags.note(It->second, "previous occurrence is here");
      continue;
    }
  }
}


/// ISO 7185 6.10: program parameters other than input/output must be
/// declared as file variables in the program block. They are bound to the
/// command-line arguments in order.
void Checker::checkProgramParamDecls(ProgramDecl &P){
  for (const Identifier &Param : P.getParams()) {
    if (Param.Name == "input" || Param.Name == "output")
      continue;
    Decl *D = Cur->lookupLocal(Param.Name);
    auto *V = llvm::dyn_cast_or_null<VarDecl>(D);
    if (V)
      Used.insert(V); // bound to a command-line argument
    if (V && V->getType() && (V->getType()->isFile() || V->getType()->isError()))
      continue;
    Diags.error(Param.Loc,
                "program parameter '" + Param.Spelling +
                    "' must be declared as a file variable in the program",
                {Param.getRange()});
  }
}

Checker::Checker(ASTContext &Ctx, DiagnosticsEngine &Diags, const LangOptions &LO,
        Sema::ReparseFn Reparse,
        Sema::ReparseTypeFn ReparseType,
        const CheckDirectives *Directives)
    : Ctx(Ctx), Diags(Diags), LangOpts(LO), Directives(Directives),
      Reparse(std::move(Reparse)), ReparseType(std::move(ReparseType)) {
  declareStandardScope();
}


std::vector<std::string> Checker::standardNames() const{
  std::vector<std::string> Names;
  Standard.forEachName([&](llvm::StringRef N) { Names.push_back(N.str()); });
  return Names;
}


std::vector<Decl *> Checker::standardDecls() const{
  std::vector<Decl *> Decls;
  Standard.forEachName([&](llvm::StringRef N) {
    if (Decl *D = Standard.lookupLocal(N))
      Decls.push_back(D);
  });
  return Decls;
}


/// Makes the interfaces of the units in Uses visible in S.
void Checker::importUnits(Scope &S, llvm::ArrayRef<Identifier> Uses){
  for (const Identifier &U : Uses) {
    if (Scope *I = UnitInterfaces.lookup(U.Name))
      S.addImport(I);
    // Missing units are reported by the driver.
  }
}


void Checker::addUnits(llvm::ArrayRef<UnitDecl *> Units, bool InterfaceOnly){
  for (UnitDecl *U : Units) {
    UnitState &S = UnitStates[U->getName().Name];
    S.U = U;
    S.InterfaceOnly = InterfaceOnly;
  }
}


/// Declares U's interface, after those it uses, unless it was declared.
/// Early: for another unit, before its implementation is checked.
void Checker::declareUnitInterface(UnitDecl &U, bool Early){
  UnitState &State = UnitStates[U.getName().Name];
  if (State.Impl)
    return;
  auto Iface = std::make_unique<Scope>(&Standard);
  auto Impl = std::make_unique<Scope>(Iface.get());
  State.Impl = Impl.get();
  for (const Identifier &Dep : U.getInterfaceUses())
    if (UnitDecl *D = UnitStates.lookup(Dep.Name).U)
      declareUnitInterface(*D, /*Early=*/true);
  CurModule = &U;
  bool SavedInterfaceOnly = CheckingInterfaceOnly;
  CheckingInterfaceOnly = State.InterfaceOnly;
  Iface->setUnitName(U.getName().Name);
  importUnits(*Iface, U.getInterfaceUses());
  Cur = Iface.get();
  declareAll(*U.getInterface());
  // Interface variables may be used by other units: never "unused".
  for (Decl *D : U.getInterface()->getDecls())
    Used.insert(D);
  if (Early || State.InterfaceOnly) {
    // The definitions of its generic routines, which other units and the
    // program specialize. If U was compiled separately they see its
    // interface only; else they are checked after its implementation
    // (checkInstances), which adds to the same scope.
    Cur = Impl.get();
    CurUnitInterface = Iface.get();
    for (Decl *D : U.getImplementation()->getDecls())
      if (auto *R = llvm::dyn_cast<RoutineDecl>(D); R && R->isGeneric()) {
        declareRoutine(R);
        EarlyGenerics.insert(R);
      }
    CurUnitInterface = nullptr;
  }
  CheckingInterfaceOnly = SavedInterfaceOnly;
  UnitInterfaces[U.getName().Name] = Iface.get();
  UnitScopes.push_back(std::move(Iface));
  UnitScopes.push_back(std::move(Impl));
  Cur = &Standard;
}


/// Checks unit U. If it was compiled separately (S11), only its interface is
/// declared, for the units and program using it.
void Checker::checkUnit(UnitDecl &U){
  declareUnitInterface(U, /*Early=*/false);
  for (const Identifier &Dep : U.getImplementationUses())
    if (UnitDecl *D = UnitStates.lookup(Dep.Name).U)
      declareUnitInterface(*D, /*Early=*/true);
  UnitState &State = UnitStates[U.getName().Name];
  importUnits(*State.Impl, U.getImplementationUses());
  State.Done = true;
  if (State.InterfaceOnly)
    return;
  CurModule = &U;
  Cur = State.Impl;
  CurUnitInterface = UnitInterfaces.lookup(U.getName().Name);
  declareAll(*U.getImplementation());
  for (Decl *D : U.getInterface()->getDecls())
    if (auto *R = llvm::dyn_cast<RoutineDecl>(D);
        R && isUndefinedHeading(R) && !R->isExternal())
      Diags.error(R->getName().Loc,
                  "'" + R->getName().Spelling +
                      "' is declared in the interface of unit '" +
                      U.getName().Spelling + "' but not implemented",
                  {R->getName().getRange()});
  checkMethodsImplemented(*U.getInterface());
  finishBlock(*U.getImplementation(), /*WarnUnused=*/true);
  checkInstances(*U.getImplementation());
  CurUnitInterface = nullptr;
  Cur = &Standard;
}


void Checker::checkProgram(ProgramDecl &P, llvm::ArrayRef<UnitDecl *> Units,
                  bool SeparateUnits){
  addUnits(Units, SeparateUnits);
  for (UnitDecl *U : Units)
    checkUnit(*U);
  checkProgramParams(P);
  CurModule = &P;
  Scope ProgramScope(&Standard);
  importUnits(ProgramScope, P.getUses());
  Cur = &ProgramScope;
  checkBlock(*P.getBlock());
  checkInstances(*P.getBlock());
  checkProgramParamDecls(P);
  checkGotos();
  Cur = &Standard;
}


/// A unit compiled on its own: the units it uses were compiled separately.
void Checker::checkSeparateUnit(UnitDecl &U, llvm::ArrayRef<UnitDecl *> Deps,
                                bool Whole){
  addUnits(&U, /*InterfaceOnly=*/false);
  addUnits(Deps, /*InterfaceOnly=*/!Whole);
  for (UnitDecl *D : Deps)
    checkUnit(*D);
  checkUnit(U);
  checkGotos();
}


bool Sema::check(ProgramDecl &P, llvm::ArrayRef<UnitDecl *> Units,
                 bool SeparateUnits) {
  unsigned ErrorsBefore = Diags.getNumErrors();
  Checker(Ctx, Diags, LangOpts, Reparse, ReparseType, Directives)
      .checkProgram(P, Units, SeparateUnits);
  return Diags.getNumErrors() == ErrorsBefore;
}

std::vector<std::string> Sema::standardNames() {
  return Checker(Ctx, Diags, LangOpts).standardNames();
}

std::vector<Decl *> Sema::standardDecls() {
  return Checker(Ctx, Diags, LangOpts).standardDecls();
}

bool Sema::checkUnit(UnitDecl &U, llvm::ArrayRef<UnitDecl *> Deps, bool Whole) {
  unsigned ErrorsBefore = Diags.getNumErrors();
  Checker C(Ctx, Diags, LangOpts, Reparse, ReparseType, Directives);
  C.checkSeparateUnit(U, Deps, Whole);
  return Diags.getNumErrors() == ErrorsBefore;
}
