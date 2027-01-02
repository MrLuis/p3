// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- SemaBuiltins.cpp - Semantic analysis -------------------------------------===//

#include "Checker.h"

using namespace p3;
using namespace p3::detail;


/// Can E's address be passed for a `constref` parameter: a variable (not
/// a bit field or a property)?
bool Checker::isConstRefAddressable(Expr *E){
  if (auto *F = llvm::dyn_cast<FieldExpr>(E);
      F && !llvm::isa_and_nonnull<FieldDecl>(F->getMember()) &&
      !llvm::isa_and_nonnull<VarDecl>(F->getMember()))
    return false;
  return isVariableReference(E);
}


//===--------------------------------------------------------------------===//
// Built-in procedure calls
//===--------------------------------------------------------------------===//

bool Checker::isWritable(Type *T){
  return T->isIntegerLike() || T->isReal() || T->isCharLike() ||
         T->getBase()->isBoolean() || T->isStringType() || T->isShortString() ||
         T->isAnsiString();
}


/// If the first argument of read/write/... is a file, checks and returns
/// it; otherwise returns null.
FileType *Checker::checkFileArg(ProcCallStmt *S){
  if (S->getArgs().empty() || llvm::isa<FormattedExpr>(S->getArgs()[0]))
    return nullptr;
  Expr *First = S->getArgs()[0];
  Type *T = check(First);
  auto *F = llvm::dyn_cast<FileType>(T);
  if (F && !isVariableReference(First)) {
    Diags.error(First->getBeginLoc(), "file argument must be a variable",
                {First->getRange()});
    return nullptr;
  }
  return F;
}


/// write/read of an untyped file: an error (they use blockwrite and
/// blockread). True if reported.
bool Checker::untypedFileIO(ProcCallStmt *S, FileType *File, bool Write){
  if (!File || !File->isUntyped())
    return false;
  Diags.error(S->getCallee().Loc,
              "'" + S->getCallee().Spelling + "' cannot be used on an untyped " +
                  "file; use '" + (Write ? "blockwrite" : "blockread") + "'",
              {S->getCallee().getRange()});
  return true;
}


void Checker::checkWrite(ProcCallStmt *S, bool IsWriteln){
  const Identifier &Callee = S->getCallee();
  FileType *File = checkFileArg(S);
  if (untypedFileIO(S, File, /*Write=*/true))
    return;
  auto Args = S->getArgs().drop_front(File ? 1 : 0);
  if (!IsWriteln && Args.empty())
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' requires at least one argument",
                {Callee.getRange()});
  if (File && !File->isText()) {
    if (IsWriteln)
      Diags.error(Callee.Loc, "'writeln' requires a text file",
                  {Callee.getRange()});
    for (Expr *Arg : Args) {
      if (auto *F = llvm::dyn_cast<FormattedExpr>(Arg)) {
        Diags.error(F->getWidth()->getBeginLoc(),
                    "field widths are only allowed for text files",
                    {F->getWidth()->getRange()});
        continue;
      }
      Type *T = check(Arg);
      if (!T->isError() && !isAssignable(File->getElementType(), T))
        Diags.error(Arg->getBeginLoc(),
                    "cannot write a value of type " + quoted(T) +
                        " to a " + quoted(File),
                    {Arg->getRange()});
    }
    return;
  }

  for (Expr *Arg : Args)
    checkWritten(Arg, /*Template=*/false);
}


/// A value written to a text file, or put in a template string, with its
/// field width and precision if it has them (a FormattedExpr).
void Checker::checkWritten(Expr *Arg, bool Template){
  Expr *Value = Arg, *Width = nullptr, *Precision = nullptr;
  auto *F = llvm::dyn_cast<FormattedExpr>(Arg);
  if (F) {
    Value = F->getValue();
    Width = F->getWidth();
    Precision = F->getPrecision();
  }

  Type *T = check(Value);
  if (F)
    F->setType(T);
  // Turbo/FPC: an enumeration's value is written as its name, a pchar
  // as the C string it points to.
  if (!T->isError() && !isWritable(T) &&
      (isISO() || !(T->getBase()->isEnum() || isPChar(T)))) {
    if (Template)
      Diags.error(Value->getBeginLoc(),
                  "a value of type " + quoted(T) +
                      " cannot be put in a template string",
                  {Value->getRange()});
    else
      Diags.error(Value->getBeginLoc(),
                  "cannot write a value of type " + quoted(T),
                  {Value->getRange()});
  }

  for (Expr *W : {Width, Precision}) {
    if (!W)
      continue;
    Type *WT = check(W);
    if (!WT->isError() && !WT->isIntegerLike())
      Diags.error(W->getBeginLoc(),
                  llvm::Twine(W == Width ? "field width" : "precision") +
                      " must be an integer, not " + quoted(WT),
                  {W->getRange()});
  }
  // ISO 6.9.3.4: only real values take a fraction-digits argument.
  if (Precision && !T->isError() && !T->isReal())
    Diags.error(Precision->getBeginLoc(),
                "a precision (':n') is only allowed for real values",
                {Precision->getRange()});
}


void Checker::checkRead(ProcCallStmt *S, bool IsReadln){
  const Identifier &Callee = S->getCallee();
  FileType *File = checkFileArg(S);
  if (untypedFileIO(S, File, /*Write=*/false))
    return;
  auto Args = S->getArgs().drop_front(File ? 1 : 0);
  if (!IsReadln && Args.empty())
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' requires at least one argument",
                {Callee.getRange()});
  if (File && !File->isText()) {
    if (IsReadln)
      Diags.error(Callee.Loc, "'readln' requires a text file",
                  {Callee.getRange()});
    for (Expr *Arg : Args) {
      Type *T = check(Arg);
      if (T->isError())
        continue;
      if (!isVariableReference(Arg))
        Diags.error(Arg->getBeginLoc(),
                    "argument to '" + Callee.Spelling + "' must be a variable",
                    {Arg->getRange()});
      else if (!isAssignable(T, File->getElementType()))
        Diags.error(Arg->getBeginLoc(),
                    "cannot read a component of " + quoted(File) +
                        " into a variable of type " + quoted(T),
                    {Arg->getRange()});
      else
        checkNotForControlVar(Arg);
    }
    return;
  }

  for (Expr *Arg : Args) {
    if (auto *F = llvm::dyn_cast<FormattedExpr>(Arg)) {
      Diags.error(F->getWidth()->getBeginLoc(),
                  "field widths are only allowed in 'write' and 'writeln'",
                  {F->getWidth()->getRange()});
      continue;
    }
    Type *T = check(Arg);
    if (T->isError())
      continue;
    if (!isVariableReference(Arg)) {
      Diags.error(Arg->getBeginLoc(),
                  "argument to '" + Callee.Spelling + "' must be a variable",
                  {Arg->getRange()});
      continue;
    }
    if (!T->isIntegerLike() && !T->getBase()->isChar() && !T->isReal() &&
        !T->isShortString() && !T->isAnsiString())
      Diags.error(Arg->getBeginLoc(),
                  "cannot read a value of type " + quoted(T) +
                      " (only integer, real and char)",
                  {Arg->getRange()});
    else if (checkModifiable(Arg))
      checkNotForControlVar(Arg);
  }
}


/// reset/rewrite/get/put(f) and page[(f)].
/// reset, rewrite (an untyped file's: with an optional record size),
/// get, put, page, close, closefile, flush.
void Checker::checkFileProc(ProcCallStmt *S, BuiltinKind K){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  bool IsPage = K == BuiltinKind::Page;
  if (IsPage && Args.empty())
    return; // page(output)
  bool Sized = K == BuiltinKind::Reset || K == BuiltinKind::Rewrite;
  if (Args.size() != 1 && !(Sized && Args.size() == 2)) {
    Diags.error(Callee.Loc, "'" + Callee.Spelling + "' expects 1 file argument",
                {S->getRange()});
    return;
  }
  Type *T = check(Args[0]);
  if (T->isError())
    return;
  auto *F = llvm::dyn_cast<FileType>(T);
  if (!F || !isVariableReference(Args[0]))
    Diags.error(Args[0]->getBeginLoc(),
                "'" + Callee.Spelling + "' expects a file variable, not a " +
                    "value of type " + quoted(T),
                {Args[0]->getRange()});
  else if ((IsPage || K == BuiltinKind::Flush) && !T->isTextFile())
    Diags.error(Args[0]->getBeginLoc(),
                "'" + Callee.Spelling + "' requires a text file",
                {Args[0]->getRange()});
  else if ((K == BuiltinKind::Get || K == BuiltinKind::Put) && F->isUntyped())
    Diags.error(Args[0]->getBeginLoc(),
                "'" + Callee.Spelling + "' cannot be used on an untyped file",
                {Args[0]->getRange()});
  else if (Args.size() == 2 && !F->isUntyped())
    Diags.error(Args[1]->getBeginLoc(),
                "only an untyped file has a record size",
                {Args[1]->getRange()});
  else if (Args.size() == 2)
    checkIntegerArg(Args[1], Callee, "record size");
}


/// An integer argument of built-in Callee (What: its role).
void Checker::checkIntegerArg(Expr *E, const Identifier &Callee, llvm::StringRef What){
  Type *T = check(E);
  if (!T->isError() && !T->isIntegerLike())
    Diags.error(E->getBeginLoc(),
                "the " + What + " of '" + Callee.Spelling +
                    "' must be an integer, not " + quoted(T),
                {E->getRange()});
}


/// A file variable argument of Callee: the file type, or null after a
/// diagnostic. NotText: text files are not allowed.
FileType *Checker::checkFileVarArg(Expr *E, const Identifier &Callee,
                          bool NotText, bool Untyped){
  Type *T = check(E);
  if (T->isError())
    return nullptr;
  auto *F = llvm::dyn_cast<FileType>(T);
  if (!F || !isVariableReference(E)) {
    Diags.error(E->getBeginLoc(),
                "'" + Callee.Spelling + "' expects " +
                    (Untyped ? "an untyped " : "a ") + "file variable, not a " +
                    "value of type " + quoted(T),
                {E->getRange()});
    return nullptr;
  }
  if ((Untyped && !F->isUntyped()) || (NotText && F->isText())) {
    Diags.error(E->getBeginLoc(),
                "'" + Callee.Spelling + "' expects " +
                    (Untyped ? "an untyped file" : "a typed or untyped file") +
                    ", not " + quoted(T),
                {E->getRange()});
    return nullptr;
  }
  return F;
}


/// assign(f, name) / assignfile: f any file variable, name a string, a
/// char or a pchar.
void Checker::checkAssignFile(ProcCallStmt *S){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.size() != 2) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects a file variable and a name",
                {S->getRange()});
    return;
  }
  checkFileVarArg(Args[0], Callee);
  Type *T = check(Args[1]);
  if (!T->isError() && !T->isStringish() && T != PCharTy)
    Diags.error(Args[1]->getBeginLoc(),
                "the file name of '" + Callee.Spelling +
                    "' must be a string, not " + quoted(T),
                {Args[1]->getRange()});
}


/// blockread(f, buf, count [, done]) / blockwrite: f an untyped file, buf
/// any variable, count an integer, done an integer variable.
void Checker::checkBlockIO(ProcCallStmt *S){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.size() != 3 && Args.size() != 4) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects 3 or 4 arguments (file, "
                "buffer, count [, count done])",
                {S->getRange()});
    return;
  }
  checkFileVarArg(Args[0], Callee, /*NotText=*/true, /*Untyped=*/true);
  if (!checkAllowingUntyped(Args[1])->isError() &&
      !isVariableReference(Args[1]))
    Diags.error(Args[1]->getBeginLoc(),
                "the buffer of '" + Callee.Spelling + "' must be a variable",
                {Args[1]->getRange()});
  else if (isBitField(Args[1]))
    diagBitFieldAddress(Args[1]);
  else if (S->getCallee().Name == "blockread")
    checkModifiable(Args[1]);
  checkIntegerArg(Args[2], Callee, "count");
  if (Args.size() == 4) {
    Type *T = check(Args[3]);
    if (T->isError())
      return;
    if (!isVariableReference(Args[3]))
      Diags.error(Args[3]->getBeginLoc(),
                  "the count done by '" + Callee.Spelling +
                      "' goes in a variable",
                  {Args[3]->getRange()});
    else if (!T->isIntegerLike())
      Diags.error(Args[3]->getBeginLoc(),
                  "the count done by '" + Callee.Spelling +
                      "' goes in an integer variable, not " + quoted(T),
                  {Args[3]->getRange()});
    else
      checkModifiable(Args[3]);
  }
}


/// seek(f, n): f a typed or untyped file, n an integer.
void Checker::checkSeek(ProcCallStmt *S){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.size() != 2) {
    Diags.error(Callee.Loc,
                "'seek' expects a file variable and a record number",
                {S->getRange()});
    return;
  }
  checkFileVarArg(Args[0], Callee, /*NotText=*/true);
  checkIntegerArg(Args[1], Callee, "record number");
}


/// pack(a, i, z): z := a[i..]   unpack(z, a, i): a[i..] := z
void Checker::checkPackUnpack(ProcCallStmt *S, bool IsPack){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.size() != 3) {
    Diags.error(Callee.Loc, "'" + Callee.Spelling + "' expects 3 arguments",
                {S->getRange()});
    return;
  }
  Expr *Unpacked = IsPack ? Args[0] : Args[1];
  Expr *Index = IsPack ? Args[1] : Args[2];
  Expr *Packed = IsPack ? Args[2] : Args[0];
  Type *UT = check(Unpacked), *IT = check(Index), *PT = check(Packed);
  if (UT->isError() || IT->isError() || PT->isError())
    return;
  auto *UA = llvm::dyn_cast<ArrayType>(UT);
  auto *PA = llvm::dyn_cast<ArrayType>(PT);
  if (!UA || UA->isPacked() || !isVariableReference(Unpacked)) {
    Diags.error(Unpacked->getBeginLoc(), "expected an unpacked array variable",
                {Unpacked->getRange()});
    return;
  }
  if (!PA || !PA->isPacked() || !isVariableReference(Packed)) {
    Diags.error(Packed->getBeginLoc(), "expected a packed array variable",
                {Packed->getRange()});
    return;
  }
  if (UA->getElementType() != PA->getElementType())
    Diags.error(Packed->getBeginLoc(),
                "packed and unpacked arrays must have the same component type",
                {Packed->getRange()});
  if (!areCompatible(IT, UA->getIndexType()))
    Diags.error(Index->getBeginLoc(),
                "index of type " + quoted(IT) + " does not match " +
                    quoted(UA->getIndexType()),
                {Index->getRange()});
}


/// new(p [, tag constants]) / dispose(p [, tag constants]). The tags
/// select record variants (ISO 6.6.5.3); storage is always allocated for
/// the largest variant, so they are only checked.
/// delete(var s, index, count) / insert(source, var s, index)
void Checker::checkDeleteInsert(ProcCallStmt *S, bool IsInsert){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.size() != 3) {
    Diags.error(Callee.Loc, "'" + Callee.Spelling + "' expects 3 arguments",
                {S->getRange()});
    return;
  }
  Expr *Str = IsInsert ? Args[1] : Args[0];
  for (Expr *A : Args) {
    Type *T = check(A);
    if (T->isError())
      continue;
    if (A == Str) {
      if (!(T->isShortString() || T->isAnsiString()) || !isVariableReference(A))
        Diags.error(A->getBeginLoc(), "expected a string variable",
                    {A->getRange()});
      else
        checkModifiable(A);
    } else if (IsInsert && A == Args[0]) {
      if (!T->isStringish())
        Diags.error(A->getBeginLoc(), "expected a string", {A->getRange()});
    } else if (!T->isIntegerLike()) {
      Diags.error(A->getBeginLoc(), "expected an integer", {A->getRange()});
    }
  }
}


/// setlength(a, n, ...): a a dynamic array variable, one length for each
/// level of arrays of arrays that is set.
void Checker::checkDynSetLength(ProcCallStmt *S){
  auto Args = S->getArgs();
  Type *T = Args[0]->getType();
  if (!isVariableReference(Args[0]))
    Diags.error(Args[0]->getBeginLoc(), "expected a dynamic array variable",
                {Args[0]->getRange()});
  else {
    // (the length of an owned array field is set here: its elements that go
    // are freed)
    Expr *SavedOwnedTarget = OwnedTarget;
    OwnedTarget = Args[0];
    checkModifiable(Args[0]);
    OwnedTarget = SavedOwnedTarget;
  }
  if (Args.size() < 2) {
    Diags.error(S->getCallee().Loc,
                "'" + S->getCallee().Spelling + "' expects a length",
                {S->getRange()});
    return;
  }
  for (size_t I = 1; I < Args.size(); ++I) {
    Type *N = check(Args[I]);
    if (!N->isError() && !N->isIntegerLike())
      Diags.error(Args[I]->getBeginLoc(), "expected an integer",
                  {Args[I]->getRange()});
    if (!T->isDynArray()) {
      Diags.error(Args[I]->getBeginLoc(),
                  "more lengths than levels of dynamic arrays",
                  {Args[I]->getRange()});
      return;
    }
    T = llvm::cast<DynArrayType>(T)->getElementType();
  }
}


/// setlength(s, n): s a string variable, n an integer.
void Checker::checkSetLength(ProcCallStmt *S){
  auto Args = S->getArgs();
  if (!Args.empty() && check(Args[0])->isDynArray())
    return checkDynSetLength(S);
  if (Args.size() != 2) {
    Diags.error(S->getCallee().Loc,
                "'" + S->getCallee().Spelling + "' expects 2 arguments",
                {S->getRange()});
    return;
  }
  Type *T = check(Args[0]);
  Type *N = check(Args[1]);
  if (!T->isError()) {
    if (!(T->isShortString() || T->isAnsiString()) ||
        !isVariableReference(Args[0]))
      Diags.error(Args[0]->getBeginLoc(), "expected a string variable",
                  {Args[0]->getRange()});
    else
      checkModifiable(Args[0]);
  }
  if (!N->isError() && !N->isIntegerLike())
    Diags.error(Args[1]->getBeginLoc(), "expected an integer",
                {Args[1]->getRange()});
}


/// inc(x [, n]) / dec(x [, n]): x an ordinal variable (Turbo/FPC: or a
/// pointer, moved by n of what it points to), n an integer.
void Checker::checkIncDec(ProcCallStmt *S){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.empty() || Args.size() > 2) {
    Diags.error(Callee.Loc, "'" + Callee.Spelling + "' expects 1 or 2 arguments",
                {S->getRange()});
    return;
  }
  Type *T = check(Args[0]);
  if (!T->isError() &&
      (!(T->isOrdinal() || T->isPointer()) || !isVariableReference(Args[0])))
    Diags.error(Args[0]->getBeginLoc(),
                "'" + Callee.Spelling + "' expects an ordinal or pointer variable",
                {Args[0]->getRange()});
  else if (!T->isError() && checkModifiable(Args[0])) {
    checkNotForControlVar(Args[0]);
    if (T->isPointer() && isPointerMathOff(S->getBeginLoc()))
      Diags.error(Callee.Loc,
                  "pointer arithmetic is disabled under {$pointermath off}",
                  {S->getRange()});
    else if (T->isPointer()) {
      if (NilPointersHere)
        requireNotNil(Args[0], "but pointer arithmetic is performed on it");
      if (!isPointerMathChecked(S->getBeginLoc()))
        warnUnsafe(Callee.Loc, "unchecked pointer arithmetic outside 'unsafe'",
                   {S->getRange()});
    }
  }
  if (Args.size() == 2) {
    Type *N = check(Args[1]);
    if (!N->isError() && !N->isIntegerLike())
      Diags.error(Args[1]->getBeginLoc(), "step must be an integer",
                  {Args[1]->getRange()});
  }
}


void Checker::checkNewDispose(ProcCallStmt *S, bool IsNew){
  const Identifier &Callee = S->getCallee();
  if (S->getArgs().empty()) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects a pointer argument",
                {S->getRange()});
    return;
  }
  Expr *Arg = S->getArgs()[0];
  Type *T = check(Arg);
  if (!IsNew && T->isPointer())
    checkArenaFree(Arg);
  if (!T->isError()) {
    if (!T->isPointer())
      Diags.error(Arg->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a pointer " +
                      (IsNew ? "variable" : "") + ", not a value of type " +
                      quoted(T),
                  {Arg->getRange()});
    else if (llvm::cast<PointerType>(T)->isUntyped())
      Diags.error(Arg->getBeginLoc(),
                  "'" + Callee.Spelling + "' needs a typed pointer: " + quoted(T) +
                      " does not say what it points to",
                  {Arg->getRange()});
    else if (IsNew && !isVariableReference(Arg))
      Diags.error(Arg->getBeginLoc(), "argument to 'new' must be a variable",
                  {Arg->getRange()});
    else if (IsNew) {
      if (checkModifiable(Arg) && NilPointersHere)
        if (int I = nullIndexOf(Arg); I >= 0)
          nullSet(static_cast<unsigned>(I), false, true);
    } else if (NilPointersHere) {
      requireNotNil(Arg, "but it is passed to '" + Callee.Spelling.str() + "'");
      if (int I = nullIndexOf(Arg); I >= 0) {
        nullSet(static_cast<unsigned>(I), true, false);
        Flow->MoveLoc[I] = Arg->getBeginLoc();
      }
    }
  }
  for (Expr *Tag : S->getArgs().drop_front())
    evaluateConstant(Tag, "variant selector");
}


//===--------------------------------------------------------------------===//
// Built-in function calls
//===--------------------------------------------------------------------===//

Type *Checker::checkStringFunction(CallExpr *E, BuiltinDecl *BD,
                          llvm::ArrayRef<Type *> ArgTypes){
  const Identifier &Callee = E->getCallee();
  auto Args = E->getArgs();
  for (Type *T : ArgTypes)
    if (T->isError())
      return errorType();
  auto Bad = [&](Expr *A, llvm::StringRef What) {
    Diags.error(A->getBeginLoc(),
                "'" + Callee.Spelling + "' expects " + What, {A->getRange()});
    return errorType();
  };
  auto Arity = [&](size_t N) {
    if (Args.size() == N)
      return true;
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects " + llvm::Twine(N) +
                    " argument" + (N == 1 ? "" : "s"),
                {E->getRange()});
    return false;
  };
  switch (BD->getBuiltinKind()) {
  case BuiltinKind::Length:
    if (!Arity(1))
      return errorType();
    return ArgTypes[0]->isStringish() || ArgTypes[0]->isArrayOfConst() ||
                   ArgTypes[0]->isOpenArray() || ArgTypes[0]->isDynArray() ||
                   ArgTypes[0]->isSpan() || llvm::isa<ArrayType>(ArgTypes[0])
               ? Ctx.getIntegerType()
               : Bad(Args[0], "a string or an array");
  case BuiltinKind::UpCase:
    if (!Arity(1))
      return errorType();
    if (ArgTypes[0]->getBase()->isWideChar())
      return Ctx.getWideCharType(); // only 'a'..'z' change
    return ArgTypes[0]->getBase()->isChar() ? Ctx.getCharType()
                                            : Bad(Args[0], "a char");
  case BuiltinKind::Pos:
    if (!Arity(2))
      return errorType();
    for (size_t I = 0; I < 2; ++I)
      if (!ArgTypes[I]->isStringish())
        return Bad(Args[I], "strings");
    return Ctx.getIntegerType();
  case BuiltinKind::Copy:
    if (!ArgTypes.empty() && ArgTypes[0]->isDynArray()) {
      // copy(a), copy(a, start), copy(a, start, count)
      if (Args.size() > 3) {
        Diags.error(Callee.Loc, "'copy' expects at most 3 arguments", {E->getRange()});
        return errorType();
      }
      for (size_t I = 1; I < Args.size(); ++I)
        if (!ArgTypes[I]->isIntegerLike())
          return Bad(Args[I], "integer index and count");
      return ArgTypes[0];
    }
    if (!Arity(3))
      return errorType();
    if (!ArgTypes[0]->isStringish())
      return Bad(Args[0], "a string");
    if (!ArgTypes[1]->isIntegerLike() || !ArgTypes[2]->isIntegerLike())
      return Bad(Args[1], "integer index and count");
    if (ArgTypes[0]->isAnsiString()) // with its code page
      return ArgTypes[0];
    return ArgTypes[0]->isLongString() ? Ctx.getAnsiStringType()
                                       : Ctx.getShortStringType();
  default: { // Concat
    if (Args.empty()) {
      Diags.error(Callee.Loc, "'concat' expects strings", {E->getRange()});
      return errorType();
    }
    for (size_t I = 0; I < Args.size(); ++I)
      if (!ArgTypes[I]->isStringish())
        return Bad(Args[I], "strings");
    Type *Joined = ArgTypes[0]->isAnsiString()   ? ArgTypes[0]
                   : ArgTypes[0]->isLongString() ? Ctx.getAnsiStringType()
                                                 : Ctx.getShortStringType();
    for (Type *T : llvm::ArrayRef<Type *>(ArgTypes).drop_front())
      Joined = joinedStringType(Joined, T);
    return Joined;
  }
  }
}


bool Checker::isSliceCall(Expr *E){
  auto *C = llvm::dyn_cast<CallExpr>(E);
  return C && C->getCallee().Name == "slice" &&
         llvm::isa_and_nonnull<BuiltinDecl>(Cur->lookup("slice"));
}


Type *Checker::checkSlice(CallExpr *E, llvm::ArrayRef<Type *> ArgTypes){
  auto Args = E->getArgs();
  const Identifier &Callee = E->getCallee();
  bool Allowed = AllowSlice;
  AllowSlice = false;
  if (Args.size() != 2) {
    Diags.error(Callee.Loc, "'" + Callee.Spelling + "' expects 2 arguments",
                {E->getRange()});
    return errorType();
  }
  if (ArgTypes[0]->isError() || ArgTypes[1]->isError())
    return errorType();
  if (!Allowed) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling +
                    "' can only be passed to an open array parameter",
                {E->getRange()});
    return errorType();
  }
  Type *Elem = nullptr;
  if (auto *A = llvm::dyn_cast<ArrayType>(ArgTypes[0]))
    Elem = A->getElementType();
  else if (auto *O = llvm::dyn_cast<OpenArrayType>(ArgTypes[0]))
    Elem = O->getElementType();
  if (!Elem) {
    Diags.error(Args[0]->getBeginLoc(),
                "'" + Callee.Spelling + "' expects an array, not " +
                    quoted(ArgTypes[0]),
                {Args[0]->getRange()});
    return errorType();
  }
  if (!ArgTypes[1]->isIntegerLike()) {
    Diags.error(Args[1]->getBeginLoc(), "expected an integer",
                {Args[1]->getRange()});
    return errorType();
  }
  return Ctx.getOpenArrayType(Elem);
}


/// forall(i, Lo, Hi, P): i is a new Integer, seen only in P.
Type *Checker::checkForAll(CallExpr *E) {
  llvm::ArrayRef<Expr *> Args = E->getArgs();
  for (Expr *Bound : {Args[1], Args[2]}) {
    Type *T = check(Bound);
    if (!T->isError() && !T->isIntegerLike())
      Diags.error(Bound->getBeginLoc(),
                  "'forall' expects integer bounds, not " + quoted(T),
                  {Bound->getRange()});
  }
  auto *Name = llvm::dyn_cast<NameRefExpr>(Args[0]);
  if (!Name) {
    Diags.error(Args[0]->getBeginLoc(), "'forall' expects a variable's name",
                {Args[0]->getRange()});
    return errorType();
  }
  auto *V = Ctx.create<VarDecl>(Name->getName(), nullptr);
  V->setType(Ctx.getIntegerType());
  V->setOwner(CurRoutine);
  Scope Inner(Cur);
  Scope *Saved = Cur;
  Cur = &Inner;
  Cur->insert(V->getName().Name, V);
  bool Was = InForAll;
  InForAll = Was || InContract;
  ForAllVars.push_back(V);
  check(Args[0]);
  Type *T = check(Args[3]);
  ForAllVars.pop_back();
  InForAll = Was;
  Cur = Saved;
  if (!T->isError() && !T->isBoolean())
    Diags.error(Args[3]->getBeginLoc(),
                "'forall' expects a Boolean, not " + quoted(T),
                {Args[3]->getRange()});
  return Ctx.getBooleanType();
}

/// permutation(A, B): two arrays of the same element type.
Type *Checker::checkPermutation(CallExpr *E) {
  llvm::ArrayRef<Expr *> Args = E->getArgs();
  if (Args.size() != 2) {
    for (Expr *Arg : Args)
      check(Arg);
    Diags.error(E->getBeginLoc(), "'permutation' expects two arrays",
                {E->getRange()});
    return errorType();
  }
  Type *Elem[2] = {};
  for (int I = 0; I < 2; ++I) {
    Expr *Inner = Args[I];
    while (auto *P = llvm::dyn_cast<ParenExpr>(Inner))
      Inner = P->getInner();
    const Expr *Saved = OldArray;
    OldArray = Inner;
    Type *T = check(Args[I]);
    OldArray = Saved;
    if (T->isError())
      return errorType();
    if (auto *A = llvm::dyn_cast<ArrayType>(T))
      Elem[I] = A->getElementType();
    else if (auto *O = llvm::dyn_cast<OpenArrayType>(T))
      Elem[I] = O->getElementType();
    else if (auto *D = llvm::dyn_cast<DynArrayType>(T))
      Elem[I] = D->getElementType();
    else {
      Diags.error(Args[I]->getBeginLoc(),
                  "'permutation' expects an array, not " + quoted(T),
                  {Args[I]->getRange()});
      return errorType();
    }
  }
  if (Elem[0] != Elem[1]) {
    Diags.error(E->getBeginLoc(),
                "'permutation' expects arrays of the same element type, not " +
                    quoted(Elem[0]) + " and " + quoted(Elem[1]),
                {E->getRange()});
    return errorType();
  }
  return Ctx.getBooleanType();
}

Type *Checker::checkBuiltinFunction(CallExpr *E, BuiltinDecl *BD,
                           llvm::ArrayRef<Type *> ArgTypes){
  if (BD->getBuiltinKind() == BuiltinKind::Slice)
    return checkSlice(E, ArgTypes);
  const Identifier &Callee = E->getCallee();
  switch (BD->getBuiltinKind()) {
  case BuiltinKind::Length: case BuiltinKind::Copy: case BuiltinKind::Pos:
  case BuiltinKind::Concat: case BuiltinKind::UpCase:
    return checkStringFunction(E, BD, ArgTypes);
  default:
    break;
  }
  if (ArgTypes.size() != 1) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects 1 argument, got " +
                    llvm::Twine(ArgTypes.size()),
                {E->getRange()});
    return errorType();
  }
  Type *T = ArgTypes[0];
  if (T->isError())
    return errorType();
  Expr *Arg = E->getArgs()[0];

  if (BD->getBuiltinKind() == BuiltinKind::FilePos ||
      BD->getBuiltinKind() == BuiltinKind::FileSize) {
    if (!checkFileVarArg(Arg, Callee, /*NotText=*/true))
      return errorType();
    return Ctx.getInt64Type(); // (in records)
  }
  if (BD->getBuiltinKind() == BuiltinKind::GetFileHandle) {
    // any file variable, text too; a THandle (longint, as in FPC on Unix)
    if (!checkFileVarArg(Arg, Callee))
      return errorType();
    return Ctx.getIntegerType();
  }
  if (BD->getBuiltinKind() == BuiltinKind::Eof ||
      BD->getBuiltinKind() == BuiltinKind::Eoln) {
    bool IsEoln = BD->getBuiltinKind() == BuiltinKind::Eoln;
    if (!T->isFile() || !isVariableReference(Arg) ||
        (IsEoln && !T->isTextFile())) {
      Diags.error(Arg->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a " +
                      (IsEoln ? "text " : "") + "file variable, not " +
                      quoted(T),
                  {Arg->getRange()});
      return errorType();
    }
    return Ctx.getBooleanType();
  }

  auto Expect = [&](bool OK, llvm::StringRef What) {
    if (!OK)
      Diags.error(Arg->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects " + What +
                      " argument, not " + quoted(T),
                  {Arg->getRange()});
    return OK;
  };

  switch (BD->getBuiltinKind()) {
  case BuiltinKind::Abs:
  case BuiltinKind::Sqr:
    if (!Expect(T->isNumeric(), "a numeric"))
      return errorType();
    return T->isReal() ? T : promoteInteger(T);
  case BuiltinKind::Odd:
    return Expect(T->isIntegerLike(), "an integer") ? Ctx.getBooleanType()
                                                    : errorType();
  case BuiltinKind::Ord:
    if (!Expect(T->isOrdinal(), "an ordinal"))
      return errorType();
    return T->isIntegerLike() ? promoteInteger(T) : Ctx.getIntegerType();
  case BuiltinKind::Chr:
    return Expect(T->isIntegerLike(), "an integer") ? Ctx.getCharType()
                                                    : errorType();
  case BuiltinKind::Succ:
  case BuiltinKind::Pred:
    if (!Expect(T->isOrdinal(), "an ordinal"))
      return errorType();
    if (auto *En = llvm::dyn_cast<EnumType>(T->getBase()); En && En->hasGaps()) {
      Diags.error(Arg->getBeginLoc(),
                  "'" + Callee.Spelling +
                      "' of a value of type " + quoted(T) +
                      ", whose numbers have gaps",
                  {Arg->getRange()});
      return errorType();
    }
    return T->getBase();
  case BuiltinKind::Sin: case BuiltinKind::Cos: case BuiltinKind::Exp:
  case BuiltinKind::Ln: case BuiltinKind::Sqrt: case BuiltinKind::Arctan:
    // (a single's is a single, computed in double)
    return Expect(T->isNumeric(), "a numeric")
               ? (T->isSingle() ? T : Ctx.getRealType())
               : errorType();
  case BuiltinKind::Trunc:
  case BuiltinKind::Round:
    if (!Expect(T->isNumeric(), "a real"))
      return errorType();
    // Turbo/FPC: the result is an int64.
    return isISO() ? Ctx.getIntegerType() : Ctx.getInt64Type();
  case BuiltinKind::DoubleToBits:
    if (!Expect(T->isNumeric(), "a real"))
      return errorType();
    return Ctx.getQWordType();
  case BuiltinKind::BitsToDouble:
    if (!Expect(T->isIntegerLike(), "an integer"))
      return errorType();
    return Ctx.getRealType();
  case BuiltinKind::PointerAddress:
    if (!Expect(T->isPointer(), "a pointer"))
      return errorType();
    return Ctx.getQWordType();
  case BuiltinKind::SpanToString: {
    Type *RoChar = Ctx.getSpanType(Ctx.getCharType(), true);
    Type *RoByte = Ctx.getSpanType(Ctx.getByteType(), true);
    if (!isAssignable(RoChar, T) && !isAssignable(RoByte, T) &&
        !isCharSpanLiteral(RoChar, Arg)) {
      Diags.error(Arg->getBeginLoc(),
                  "'" + Callee.Spelling +
                      "' expects a span of char or byte, not " + quoted(T),
                  {Arg->getRange()});
      return errorType();
    }
    return Ctx.getAnsiStringType();
  }
  default:
    llvm_unreachable("not a builtin function");
  }
}


/// The type BEtoN and the like work in, for an argument A of type T: T's own,
/// at least 16 bits; an untyped constant has the smallest one that holds it
/// (as Free Pascal chooses the overload: BEtoN($1234) is a smallint).
Type *Checker::byteOrderType(Expr *A, Type *T){
  T = T->getBase();
  while (auto *P = llvm::dyn_cast<ParenExpr>(A))
    A = P->getInner();
  bool Plain = !llvm::isa<CallExpr>(A) && // (not Word(5))
               (T == Ctx.getIntegerType() || T == Ctx.getInt64Type());
  if (auto C = Plain ? fold(A) : std::nullopt;
      C && C->Value.K == ConstValue::Ordinal) {
    int64_t V = C->Value.Int;
    if (V >= INT16_MIN && V <= INT16_MAX)
      return Ctx.getSmallIntType();
    if (V >= 0 && V <= UINT16_MAX)
      return Ctx.getWordType();
    if (V >= INT32_MIN && V <= INT32_MAX)
      return Ctx.getIntegerType();
    if (V >= 0 && V <= UINT32_MAX)
      return Ctx.getCardinalType();
    return T;
  }
  if (T == Ctx.getByteType())
    return Ctx.getWordType();
  return T == Ctx.getShortIntType() ? Ctx.getSmallIntType() : T;
}


/// T(x) (Turbo/FPC): between ordinal types (integer types wrap, nothing
/// is range-checked) and between pointer types.
Type *Checker::checkTypecast(CallExpr *E, TypeDecl *TD){
  Type *T = TD->getType() ? TD->getType() : errorType();
  auto Args = E->getArgs();
  if (Args.size() != 1) {
    Diags.error(E->getCallee().Loc,
                "a typecast to " + quoted(T) + " takes exactly one value",
                {E->getRange()});
    for (Expr *A : Args)
      check(A);
    return errorType();
  }
  Type *AT = T == TMethodTy ? checkComparand(Args[0])
                            : checkAllowingUntyped(Args[0]);
  if (T->isError() || AT->isError())
    return errorType();
  if (T == TMethodTy && isMethodPointer(AT)) { // its code and object
    E->setMethodCast(isVariableReference(Args[0]));
    return T;
  }
  if (isMethodPointer(T) && AT == TMethodTy) // TEv(m)
    return T;
  if (AT->isUntyped()) { // Turbo/FPC: the untyped parameter seen as a T
    E->setVarCast();
    warnUnsafe(E->getBeginLoc(), "typecast of untyped parameter outside 'unsafe'",
               {E->getRange()});
    return T;
  }
  if (T->isAnsiString() && (AT->isStringish() || AT->isPointer()))
    return T; // an untyped pointer is taken to be an ansistring
  if (T->isShortString() && AT->isStringish())
    return T;
  if (isPCharLiteral(T, Args[0])) // PAnsiChar('abc'): a C string constant
    return T;
  // vector[N] of T: lane by lane, between vectors of one length, from
  // ordinal lanes to ordinal or real ones (a mask's booleans become 0 and
  // 1), or between real ones
  if (auto *TV = llvm::dyn_cast<VectorType>(T))
    if (auto *AV = llvm::dyn_cast<VectorType>(AT)) {
      Type *TE = TV->getElementType(), *AE = AV->getElementType();
      if (TV->sameLanes(AV) &&
          ((AE->isOrdinal() && (TE->isOrdinal() || TE->isReal())) ||
           (AE->isReal() && TE->isReal())))
        return T;
    }
  if (T->isReal() && AT->isNumeric()) // Single(d), Double(s), Single(i)
    return T;
  if ((T->isOrdinal() && AT->isOrdinal()) ||
      (T->isPointer() &&
       (AT->isPointer() || AT->isNil() || AT->isClass() || AT->isAnsiString() ||
        AT->isArrayOfConst() || AT->isDynArray())) ||
      (T->isDynArray() && (AT->isDynArray() || AT->isPointer() || AT->isNil())) ||
      (T->isClass() && (AT->isClass() || AT->isPointer() || AT->isNil())) ||
      (T->isClassRef() && (AT->isClassRef() || AT->isNil())) ||
      (T->isInterface() &&
       (AT->isInterface() || AT->isNil() ||
        (AT->isClass() &&
         llvm::cast<ClassType>(AT)->findInterface(llvm::cast<InterfaceType>(T)))))) {
    if ((T->isPointer() &&
         (AT->isClass() || AT->isDynArray() || AT->isArrayOfConst())) ||
        ((T->isClass() || T->isDynArray()) && AT->isPointer()))
      warnUnsafe(E->getBeginLoc(),
                 "unsafe cast from " + quoted(AT) + " to " + quoted(T) +
                     " outside 'unsafe'",
                 {E->getRange()});
    else if (T->isPointer() && AT->isPointer() && !T->isUntyped() &&
             !areCompatible(T, AT))
      warnUnsafe(E->getBeginLoc(),
                 "unsafe pointer cast from " + quoted(AT) + " to " + quoted(T) +
                     " outside 'unsafe'",
                 {E->getRange()});
    return T;
  }
  if (RoutineDecl *Op = findConversion(AT, T, /*Explicit=*/true)) {
    Args[0]->setConversion(Op, T); // a record's Explicit or := operator
    return T;
  }
  Diags.error(E->getBeginLoc(),
              "invalid typecast from " + quoted(AT) + " to " + quoted(T) +
                  (isPChar(T) && AT->isShortString()
                       ? " (a short string has no end marker: use an "
                         "'AnsiString')"
                       : " (only between ordinal types and between pointer "
                         "types)"),
              {E->getRange()});
  return errorType();
}


/// A type name or an expression as the argument of sizeof/low/high:
/// returns its type (also stored on the argument).
Type *Checker::checkTypeOrValue(Expr *Arg){
  if (llvm::isa<FieldExpr>(Arg)) // TOuter.TInner
    if (TypeDecl *TD = typeNamedBy(Arg)) {
      Type *T = TD->getType() ? TD->getType() : errorType();
      Arg->setType(T);
      return T;
    }
  if (auto *N = llvm::dyn_cast<NameRefExpr>(Arg))
    if (auto *TD = llvm::dyn_cast_or_null<TypeDecl>(Cur->lookup(N->getName().Name))) {
      N->setDecl(TD);
      Type *T = TD->getType() ? TD->getType() : errorType();
      N->setType(T);
      return T;
    }
  return check(Arg);
}


unsigned vectorScalarBytes(Type *T) {
  T = T ? T->getBase() : nullptr;
  if (!T)
    return 0;
  if (auto *I = llvm::dyn_cast<IntegerType>(T))
    return I->getBits() / 8;
  if (T->isChar() || T->isBoolean())
    return 1;
  if (T->isWideChar())
    return 2;
  if (T->isReal())
    return llvm::cast<RealType>(T)->getBits() / 8;
  if (T->isEnum())
    return 4;
  return 0;
}

static Type *vectorContainerElem(Type *CT, ASTContext &Ctx, bool NeedWrite,
                                 bool &Writable, const char *&Err) {
  Err = nullptr;
  Writable = true;
  if (auto *SP = llvm::dyn_cast<SpanType>(CT)) {
    Writable = !SP->isReadOnly();
    if (NeedWrite && !Writable)
      Err = "a writable span, array, or string, not a read-only span";
    return SP->getElementType();
  }
  if (auto *DA = llvm::dyn_cast<DynArrayType>(CT))
    return DA->getElementType();
  if (auto *OA = llvm::dyn_cast<OpenArrayType>(CT))
    return OA->getElementType();
  if (auto *AT = llvm::dyn_cast<ArrayType>(CT)) {
    if (AT->isBitPacked()) {
      Err = "a non-bitpacked array";
      return nullptr;
    }
    return AT->getElementType();
  }
  if (CT->isAnsiString())
    return Ctx.getCharType();
  if (!NeedWrite && (CT->isShortString() || CT->isStringLiteral()))
    return Ctx.getCharType();
  Err = "a span, array, or string";
  return nullptr;
}

/// Built-in functions whose arguments are not ordinary values (type
/// names, procedural variables) or that take no arguments. Returns
/// nullopt for the others.
std::optional<Type *> Checker::checkSpecialBuiltin(CallExpr *E, BuiltinDecl *BD){
  const Identifier &Callee = E->getCallee();
  auto Args = E->getArgs();
  auto Arity = [&](size_t N) {
    if (Args.size() == N)
      return true;
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects " + llvm::Twine(N) +
                    " argument" + (N == 1 ? "" : "s"),
                {E->getRange()});
    for (Expr *A : Args)
      check(A);
    return false;
  };
  switch (BD->getBuiltinKind()) {
  case BuiltinKind::Wait:
    return checkWait(Args, Callee, E->getRange(), /*NeedValue=*/true);
  case BuiltinKind::WhenAll:
  case BuiltinKind::WhenAny: {
    if (!Arity(1))
      return errorType();
    TaskType *TT = checkTaskArray(Args[0], Callee);
    if (!TT)
      return errorType();
    if (BD->getBuiltinKind() == BuiltinKind::WhenAny)
      return Ctx.getTaskType(Ctx.getIntegerType());
    return Ctx.getTaskType(TT->getResult() ? Ctx.getDynArrayType(TT->getResult())
                                           : nullptr);
  }
  case BuiltinKind::IteratorNext:
  case BuiltinKind::IteratorValue: { // (it: an iterator)
    if (!Arity(1))
      return errorType();
    Type *T = check(Args[0]);
    if (T->isError())
      return T;
    auto *IT = llvm::dyn_cast<IteratorType>(T);
    if (!IT) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' needs an iterator, not a value "
                  "of type " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (IT->isAsync())
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' cannot read an " + quoted(T) +
                      ", which waits as it yields; use 'for await'",
                  {Args[0]->getRange()});
    markUsesManaged();
    return BD->getBuiltinKind() == BuiltinKind::IteratorNext
               ? Ctx.getBooleanType()
               : IT->getElementType();
  }
  case BuiltinKind::VectorMask: { // the lanes of a vector of booleans
    if (!Arity(1))
      return errorType();
    Type *T = check(Args[0]);
    if (T->isError())
      return T;
    auto *VT = llvm::dyn_cast<VectorType>(T);
    if (!VT || !VT->getElementType()->getBase()->isBoolean()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling +
                      "' expects a vector of booleans (a comparison of "
                      "vectors), not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (VT->isScalable()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' of a scalable vector: its "
                  "lanes are not a fixed number of bits; use VectorAny, "
                  "VectorAll or VectorSelect",
                  {Args[0]->getRange()});
      return errorType();
    }
    return Ctx.getQWordType();
  }
  case BuiltinKind::VectorSelect: // (mask, a, b): a's lane where the mask's is true
  case BuiltinKind::VectorMin:    // (a, b)
  case BuiltinKind::VectorMax:
  case BuiltinKind::VectorAbs:    // (a)
  case BuiltinKind::VectorSqrt:   // (a), real lanes
  case BuiltinKind::VectorFma: {  // (a, b, c), real lanes
    BuiltinKind K = BD->getBuiltinKind();
    bool Sel = K == BuiltinKind::VectorSelect;
    size_t N = (Sel || K == BuiltinKind::VectorFma) ? 3
               : (K == BuiltinKind::VectorAbs || K == BuiltinKind::VectorSqrt) ? 1
                                                                                 : 2;
    if (!Arity(N))
      return errorType();
    Type *Ts[3] = {nullptr, nullptr, nullptr};
    bool Bad = false;
    for (size_t I = 0; I < N; ++I) {
      Ts[I] = check(Args[I]);
      Bad |= Ts[I]->isError();
    }
    if (Bad)
      return errorType();
    size_t First = Sel ? 1 : 0; // the operands that are lanes of the result
    if (Sel) {
      auto *MT = llvm::dyn_cast<VectorType>(Ts[0]);
      if (!MT || !MT->getElementType()->getBase()->isBoolean()) {
        Diags.error(Args[0]->getBeginLoc(),
                    "'" + Callee.Spelling +
                        "' expects a vector of booleans (a comparison of "
                        "vectors) first, not " + quoted(Ts[0]),
                    {Args[0]->getRange()});
        return errorType();
      }
    }
    VectorType *VT = nullptr; // the result: the first operand that is a vector
    for (size_t I = First; I < N && !VT; ++I)
      VT = llvm::dyn_cast<VectorType>(Ts[I]);
    if (!VT) {
      Diags.error(Callee.Loc,
                  "'" + Callee.Spelling + "' expects a vector among its " +
                      (Sel ? "values" : "operands") + ", not " +
                      quoted(Ts[First]),
                  {E->getRange()});
      return errorType();
    }
    Type *Elem = VT->getElementType();
    for (size_t I = First; I < N; ++I) {
      bool Fits;
      if (auto *OV = llvm::dyn_cast<VectorType>(Ts[I]))
        Fits = areCompatible(OV, VT) &&
               OV->getElementType()->isReal() == Elem->isReal();
      else // a scalar that broadcasts to every lane, as beside an operator
        Fits = Elem->isReal() ? Ts[I]->isNumeric() : areCompatible(Elem, Ts[I]);
      if (!Fits) {
        Diags.error(Args[I]->getBeginLoc(),
                    "'" + Callee.Spelling + "' expects " + quoted(VT) +
                        " or a value of its lanes' type here, not " +
                        quoted(Ts[I]),
                    {Args[I]->getRange()});
        return errorType();
      }
    }
    if (Sel && !llvm::cast<VectorType>(Ts[0])->sameLanes(VT)) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a mask of " +
                      std::to_string(VT->getCount()) + " lanes, not " +
                      quoted(Ts[0]),
                  {Args[0]->getRange()});
      return errorType();
    }
    if ((K == BuiltinKind::VectorSqrt || K == BuiltinKind::VectorFma) &&
        !Elem->isReal()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects lanes that are reals, not " +
                      quoted(VT),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (!Sel && Elem->getBase()->isBoolean()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects lanes that are numbers, "
                  "not booleans: " + quoted(VT),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (K == BuiltinKind::VectorAbs && !Elem->isReal() &&
        !Elem->isSignedIntegerLike()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects lanes that are signed "
                  "integers or reals, not " + quoted(VT),
                  {Args[0]->getRange()});
      return errorType();
    }
    return VT;
  }
  case BuiltinKind::VectorShuffle: { // (a, i0..iN-1) or (a, b, i0..iN-1)
    if (Args.size() < 2) {
      Diags.error(Callee.Loc,
                  "'" + Callee.Spelling + "' expects a vector and the lanes "
                  "to take",
                  {E->getRange()});
      for (Expr *A : Args)
        check(A);
      return errorType();
    }
    Type *T = check(Args[0]);
    Type *T1 = check(Args[1]);
    if (T->isError() || T1->isError())
      return errorType();
    auto *VT = llvm::dyn_cast<VectorType>(T);
    if (!VT) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a vector, not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (VT->isScalable()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' of a scalable vector: its "
                  "lanes are not a fixed number",
                  {Args[0]->getRange()});
      return errorType();
    }
    int64_t N = VT->getCount();
    bool Two = T1->isVector();
    if (Two && !areCompatible(T1, VT)) {
      Diags.error(Args[1]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a second vector of " +
                      quoted(VT) + ", not " + quoted(T1),
                  {Args[1]->getRange()});
      return errorType();
    }
    size_t First = Two ? 2 : 1;
    if (static_cast<int64_t>(Args.size() - First) != N) {
      Diags.error(Callee.Loc,
                  "'" + Callee.Spelling + "' expects " + std::to_string(N) +
                      " lane indices (the lanes of " + quoted(VT) + "), not " +
                      std::to_string(Args.size() - First),
                  {E->getRange()});
      return errorType();
    }
    int64_t Limit = Two ? 2 * N : N;
    bool Bad = false;
    for (size_t I = First; I < Args.size(); ++I) {
      auto C = evaluateConstant(Args[I], "a lane index");
      if (!C || C->Value.K != ConstValue::Ordinal) {
        if (C)
          Diags.error(Args[I]->getBeginLoc(),
                      "a lane index must be an integer constant",
                      {Args[I]->getRange()});
        Bad = true;
      } else if (C->Value.Int < 0 || C->Value.Int >= Limit) {
        Diags.error(Args[I]->getBeginLoc(),
                    "lane index " + std::to_string(C->Value.Int) +
                        " is out of range 0.." + std::to_string(Limit - 1),
                    {Args[I]->getRange()});
        Bad = true;
      }
    }
    return Bad ? errorType() : T;
  }
  case BuiltinKind::VectorLen: { // VectorLen(TVector) or (a vector)
    if (!Arity(1))
      return errorType();
    Type *T = checkTypeOrValue(Args[0]);
    if (T->isError())
      return T;
    if (!llvm::isa<VectorType>(T)) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a vector type or a "
                  "vector, not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    return Ctx.getInt64Type();
  }
  case BuiltinKind::VectorWhile: { // VectorWhile(TVector, i, n): the lanes k with i + k < n
    if (!Arity(3))
      return errorType();
    Type *T = checkTypeOrValue(Args[0]);
    Type *I = check(Args[1]), *N = check(Args[2]);
    if (T->isError() || I->isError() || N->isError())
      return errorType();
    auto *VT = llvm::dyn_cast<VectorType>(T);
    if (!VT) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a vector type, not " +
                      quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (!I->isIntegerLike() || !N->isIntegerLike()) {
      Diags.error(Callee.Loc,
                  "'" + Callee.Spelling + "' expects integers for the "
                  "first lane and the end, not " + quoted(I) + " and " +
                      quoted(N),
                  {E->getRange()});
      return errorType();
    }
    return booleanVector(VT->getCount(), VT->isScalable());
  }
  case BuiltinKind::VectorAny:   // (mask): is some lane true / is every lane true
  case BuiltinKind::VectorAll: {
    if (!Arity(1))
      return errorType();
    Type *T = check(Args[0]);
    if (T->isError())
      return T;
    auto *VT = llvm::dyn_cast<VectorType>(T);
    if (!VT || !VT->getElementType()->getBase()->isBoolean()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling +
                      "' expects a vector of booleans (a comparison of "
                      "vectors), not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    return Ctx.getBooleanType();
  }
  case BuiltinKind::VectorLookup16: { // (table, indices): vector[16] of Byte
    if (!Arity(2))
      return errorType();
    Type *T = check(Args[0]);
    Type *I = check(Args[1]);
    if (T->isError() || I->isError())
      return errorType();
    auto *VT = llvm::dyn_cast<VectorType>(T);
    if (!VT || VT->isScalable() || VT->getCount() != 16 ||
        VT->getElementType()->getBase() != Ctx.getByteType()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a table that is a "
                  "vector[16] of Byte, not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (!areCompatible(I, VT)) {
      Diags.error(Args[1]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects indices of " +
                      quoted(VT) + ", not " + quoted(I),
                  {Args[1]->getRange()});
      return errorType();
    }
    return VT;
  }
  case BuiltinKind::VectorDot: { // (a, b): the products of the lanes added
    if (!Arity(2))
      return errorType();
    Type *T = check(Args[0]);
    Type *U = check(Args[1]);
    if (T->isError() || U->isError())
      return errorType();
    auto *VT = llvm::dyn_cast<VectorType>(T);
    if (!VT || !(VT->getElementType()->isIntegerLike() ||
                 VT->getElementType()->isReal()) ||
        VT->getElementType()->getBase()->isBoolean()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects vectors of integers or "
                  "reals, not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (!areCompatible(U, VT)) {
      Diags.error(Args[1]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a second vector of " +
                      quoted(VT) + ", not " + quoted(U),
                  {Args[1]->getRange()});
      return errorType();
    }
    Type *Elem = VT->getElementType();
    if (Elem->isReal())
      return Elem;
    return Elem->isSignedIntegerLike() ? Ctx.getInt64Type() : Ctx.getQWordType();
  }
  case BuiltinKind::VectorSum: { // the lanes added: int64 / qword, or the lane type
    if (!Arity(1))
      return errorType();
    Type *T = check(Args[0]);
    if (T->isError())
      return T;
    auto *VT = llvm::dyn_cast<VectorType>(T);
    if (!VT || !(VT->getElementType()->isIntegerLike() ||
                 VT->getElementType()->isReal())) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a vector of integers or "
                  "reals, not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    Type *Elem = VT->getElementType();
    if (Elem->isReal())
      return Elem;
    return Elem->isSignedIntegerLike() ? Ctx.getInt64Type() : Ctx.getQWordType();
  }
  case BuiltinKind::VectorLoad: { // VectorLoad(TVector, address) or (TVector, container, offset)
    if (Args.size() != 2 && Args.size() != 3) {
      Diags.error(Callee.Loc,
                  "'" + Callee.Spelling + "' expects 2 or 3 arguments",
                  {E->getRange()});
      for (Expr *A : Args)
        check(A);
      return errorType();
    }
    Type *T = checkTypeOrValue(Args[0]);
    Type *C = check(Args[1]);
    Type *Off = Args.size() == 3 ? check(Args[2]) : nullptr;
    if (T->isError() || C->isError() || (Off && Off->isError()))
      return errorType();
    auto *VT = llvm::dyn_cast<VectorType>(T);
    if (!VT) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a vector type, not " +
                      quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    if (VT->getElementType()->isBoolean()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' cannot load a vector of booleans, "
                  "as not every byte is one; comparing vectors gives one",
                  {Args[0]->getRange()});
      return errorType();
    }
    if (VT->isScalable()) { // (T, address) or (T, address, mask)
      if (!C->isPointer()) {
        Diags.error(Args[1]->getBeginLoc(),
                    "'" + Callee.Spelling + "' expects an address, not " +
                        quoted(C),
                    {Args[1]->getRange()});
        return errorType();
      }
      if (Off) {
        auto *MT = llvm::dyn_cast<VectorType>(Off);
        if (!MT || !MT->getElementType()->getBase()->isBoolean() ||
            !MT->sameLanes(VT)) {
          Diags.error(Args[2]->getBeginLoc(),
                      "'" + Callee.Spelling + "' expects a mask of the lanes "
                      "of " + quoted(T) + " (a vector of booleans), not " +
                          quoted(Off),
                      {Args[2]->getRange()});
          return errorType();
        }
      }
      return T;
    }
    if (Args.size() == 2) {
      if (!C->isPointer()) {
        Diags.error(Args[1]->getBeginLoc(),
                    "'" + Callee.Spelling + "' expects an address, not " +
                        quoted(C),
                    {Args[1]->getRange()});
        return errorType();
      }
      return T;
    }
    bool W = false;
    const char *Err = nullptr;
    Type *Elem = vectorContainerElem(C, Ctx, /*NeedWrite=*/false, W, Err);
    if (!Elem) {
      Diags.error(Args[1]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects " + llvm::StringRef(Err) +
                      ", not " + quoted(C),
                  {Args[1]->getRange()});
      return errorType();
    }
    unsigned VBytes = static_cast<unsigned>(VT->getCount()) *
                      vectorScalarBytes(VT->getElementType());
    unsigned EBytes = vectorScalarBytes(Elem);
    if (VBytes == 0 || EBytes == 0 || (VBytes % EBytes) != 0) {
      Diags.error(Args[1]->getBeginLoc(),
                  "vector size does not align cleanly with container element type " +
                      quoted(Elem),
                  {Args[1]->getRange()});
      return errorType();
    }
    if (!Off->isIntegerLike()) {
      Diags.error(Args[2]->getBeginLoc(),
                  "'" + Callee.Spelling + "' offset must be an integer, not " +
                      quoted(Off),
                  {Args[2]->getRange()});
      return errorType();
    }
    return T;
  }
  case BuiltinKind::PopCnt:
  case BuiltinKind::CountTrailingZeros:
  case BuiltinKind::CountLeadingZeros: { // the bits of an integer
    if (!Arity(1))
      return errorType();
    Type *T = check(Args[0]);
    if (T->isError())
      return T;
    if (!T->isIntegerLike()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects an integer, not " +
                      quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    return Ctx.getIntegerType();
  }
  case BuiltinKind::BEtoN:
  case BuiltinKind::NtoBE:
  case BuiltinKind::LEtoN:
  case BuiltinKind::NtoLE:
  case BuiltinKind::SwapEndian: { // in the width of the argument's type
    if (!Arity(1))
      return errorType();
    Type *T = check(Args[0]);
    if (T->isError())
      return T;
    if (!T->isIntegerLike()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects an integer, not " +
                      quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    return byteOrderType(Args[0], T);
  }
  case BuiltinKind::AddChecked:
  case BuiltinKind::SubChecked:
  case BuiltinKind::MulChecked: { // (a op b, ok) in the type of a op b
    if (!Arity(2))
      return errorType();
    Type *L = check(Args[0]), *R = check(Args[1]);
    if (L->isError() || R->isError())
      return errorType();
    if (!L->isIntegerLike() || !R->isIntegerLike()) {
      Diags.error(Callee.Loc,
                  "'" + Callee.Spelling + "' expects integer arguments, not " +
                      quoted(L) + " and " + quoted(R),
                  {E->getRange()});
      return errorType();
    }
    Type *T = integerOperandType(Args[0], L, Args[1], R);
    return getTupleType({T, Ctx.getBooleanType()}, {});
  }
  case BuiltinKind::SizeOf: {
    if (!Arity(1))
      return errorType();
    Type *T = checkTypeOrValue(Args[0]);
    if (T->isError())
      return errorType();
    if (containsFile(T) || T->isStringLiteral() || T->isNil() ||
        (llvm::isa<SetType>(T) && llvm::cast<SetType>(T)->isEmptySet())) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'sizeof' cannot be applied to " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    return Ctx.getInt64Type();
  }
  case BuiltinKind::Embed: // (a constant's value is intercepted: embedCall)
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' can only be the value of a constant "
                "of a program, unit or routine",
                {E->getRange()});
    return errorType();
  case BuiltinKind::OffsetOf: { // OffsetOf(T, Field): T a record or a variable
    if (!Arity(2))
      return errorType();
    Type *T = checkTypeOrValue(Args[0]);
    if (T->isError())
      return errorType();
    auto *RT = llvm::dyn_cast<RecordType>(T);
    if (!RT || RT->isBitPacked()) { // (a bitpacked field may start in a byte)
      Diags.error(Args[0]->getBeginLoc(),
                  RT ? "'offsetof' cannot be applied to a bitpacked record"
                     : "'offsetof' needs a record, not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    auto *N = llvm::dyn_cast<NameRefExpr>(Args[1]); // a name, not looked up
    if (!N) {
      Diags.error(Args[1]->getBeginLoc(), "'offsetof' needs the name of a field",
                  {Args[1]->getRange()});
      return errorType();
    }
    const Identifier &F = N->getName();
    FieldDecl *FD = RT->findField(F.Name);
    if (!FD) {
      Diags.error(F.Loc, "no field named '" + F.Spelling + "' in " + quoted(RT),
                  {F.getRange()});
      return errorType();
    }
    N->setDecl(FD);
    N->setType(FD->getType());
    return Ctx.getInt64Type();
  }
  case BuiltinKind::Length: // of an array type; a value's is below
    if (Args.size() == 1)
      if (TypeDecl *TD = typeNamedBy(Args[0]);
          TD && llvm::isa_and_nonnull<ArrayType>(TD->getType())) {
        checkTypeOrValue(Args[0]);
        return Ctx.getIntegerType();
      }
    return std::nullopt;
  case BuiltinKind::Low:
  case BuiltinKind::High: {
    if (!Arity(1))
      return errorType();
    Type *T = checkTypeOrValue(Args[0]);
    if (T->isError())
      return errorType();
    if (T->isDynArray()) { // of a variable: its length is known at run time
      auto *N = llvm::dyn_cast<NameRefExpr>(Args[0]);
      if (N && llvm::isa_and_nonnull<TypeDecl>(Cur->lookup(N->getName().Name))) {
        Diags.error(Args[0]->getBeginLoc(),
                    "'" + Callee.Spelling + "' needs a dynamic array variable, not a type",
                    {Args[0]->getRange()});
        return errorType();
      }
      return Ctx.getIntegerType();
    }
    if (T->isShortString() || T->isArrayOfConst() || T->isOpenArray() ||
        T->isSpan())
      return Ctx.getIntegerType();
    if (auto *A = llvm::dyn_cast<ArrayType>(T))
      return A->getIndexType();
    if (T->isOrdinal())
      return T;
    Diags.error(Args[0]->getBeginLoc(),
                "'" + Callee.Spelling +
                    "' expects an ordinal type, an array or a string, not " +
                    quoted(T),
                {Args[0]->getRange()});
    return errorType();
  }
  case BuiltinKind::Assigned: {
    if (!Arity(1))
      return errorType();
    Type *T;
    // A procedural variable is tested, not called.
    auto *N = llvm::dyn_cast<NameRefExpr>(Args[0]);
    auto *V = N ? llvm::dyn_cast_or_null<VarDecl>(Cur->lookup(N->getName().Name))
                : nullptr;
    if (V && llvm::isa_and_nonnull<RoutineType>(V->getType())) {
      N->setDecl(V);
      N->setType(V->getType());
      Used.insert(V);
      T = V->getType();
    } else {
      T = check(Args[0]);
    }
    if (T->isError())
      return errorType();
    if (!T->isPointer() && !T->isClass() && !T->isInterface() &&
        !T->isDynArray() && !llvm::isa<RoutineType>(T)) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'assigned' expects a pointer or a procedural variable, not " +
                      quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    return Ctx.getBooleanType();
  }
  case BuiltinKind::ParamCount:
    if (!Arity(0))
      return errorType();
    return Ctx.getIntegerType();
  case BuiltinKind::ExceptAddr: // FPC's CodePointer
    if (!Arity(0))
      return errorType();
    return Ctx.getUntypedPointerType();
  case BuiltinKind::ParamStr: {
    if (!Arity(1))
      return errorType();
    Type *T = check(Args[0]);
    if (!T->isError() && !T->isIntegerLike()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'paramstr' expects an integer, not " + quoted(T),
                  {Args[0]->getRange()});
      return errorType();
    }
    return Ctx.getShortStringType();
  }
  default:
    return std::nullopt;
  }
}


/// getmem(p, n) freemem(p) reallocmem(p, n) fillchar(x, n, v)
/// invariant E; (Boolean) and decreases E; (an integer), of a loop.
void Checker::checkLoopClause(ProcCallStmt *S, bool Decreases){
  Expr *E = S->getArgs()[0];
  InContract = true;
  InInvariant = true;
  ClauseLoc = S->getBeginLoc();
  Type *T = check(E);
  InContract = InInvariant = false;
  if (T->isError())
    return;
  if (Decreases ? !T->isIntegerLike() : !T->isBoolean())
    Diags.error(E->getBeginLoc(),
                std::string(Decreases ? "'decreases' expects an integer, not "
                                      : "'invariant' expects a Boolean, not ") +
                    quoted(T),
                {E->getRange()});
}


/// assert(condition[, message])  (Free Pascal)
void Checker::checkAssert(ProcCallStmt *S){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.empty() || Args.size() > 2) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects 1 or 2 arguments",
                {S->getRange()});
    for (Expr *A : Args)
      check(A);
    return;
  }
  Type *C = check(Args[0]);
  if (!C->isError() && !C->isBoolean())
    Diags.error(Args[0]->getBeginLoc(),
                "'assert' expects a Boolean condition, not " + quoted(C),
                {Args[0]->getRange()});
  if (Args.size() < 2)
    return;
  Type *M = check(Args[1]);
  if (!M->isError() && !M->isStringish() && !M->isCharLike())
    Diags.error(Args[1]->getBeginLoc(),
                "'assert' expects a string message, not " + quoted(M),
                {Args[1]->getRange()});
}


/// move(src, dst, n) halt[(code)]  (Turbo/FPC)
void Checker::checkMemoryProc(ProcCallStmt *S, BuiltinKind K){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  size_t Want = K == BuiltinKind::FreeMem ? 1
                : K == BuiltinKind::GetMem || K == BuiltinKind::ReallocMem ? 2
                                                                          : 3;
  if (K == BuiltinKind::Halt) {
    if (Args.size() > 1)
      Diags.error(Callee.Loc, "'halt' expects at most 1 argument",
                  {S->getRange()});
    else if (Args.size() == 1) {
      Type *T = check(Args[0]);
      if (!T->isError() && !T->isIntegerLike())
        Diags.error(Args[0]->getBeginLoc(),
                    "'halt' expects an integer exit code, not " + quoted(T),
                    {Args[0]->getRange()});
    }
    return;
  }
  if (Args.size() != Want) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects " + llvm::Twine(Want) +
                    " argument" + (Want == 1 ? "" : "s"),
                {S->getRange()});
    for (Expr *A : Args)
      check(A);
    return;
  }
  auto Expect = [&](Expr *A, bool OK, llvm::StringRef What) {
    if (!OK)
      Diags.error(A->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects " + What,
                  {A->getRange()});
  };
  llvm::SmallVector<Type *, 3> T;
  for (size_t I = 0; I < Args.size(); ++I) // (variables: untyped ones too)
    T.push_back((K == BuiltinKind::FillChar && I == 0) ||
                        (K == BuiltinKind::Move && I < 2)
                    ? checkAllowingUntyped(Args[I])
                    : check(Args[I]));
  for (Type *X : T)
    if (X->isError())
      return;
  warnUnsafe(Callee.Loc, "'" + Callee.Spelling + "' used outside 'unsafe'",
             {S->getRange()});
  switch (K) {
  case BuiltinKind::GetMem:
  case BuiltinKind::ReallocMem:
    if (K == BuiltinKind::ReallocMem)
      checkArenaFree(Args[0]);
    Expect(Args[0], T[0]->isPointer() && isVariableReference(Args[0]),
           "a pointer variable");
    Expect(Args[1], T[1]->isIntegerLike(), "an integer size");
    if (T[0]->isPointer() && isVariableReference(Args[0]) &&
        checkModifiable(Args[0]) && NilPointersHere)
      if (int I = nullIndexOf(Args[0]); I >= 0) {
        if (K == BuiltinKind::GetMem) {
          nullSet(static_cast<unsigned>(I), false, true);
        } else if (auto C = fold(Args[1]);
                   C && C->Value.K == ConstValue::Ordinal) {
          if (C->Value.Int > 0)
            nullSet(static_cast<unsigned>(I), false, true);
          else {
            nullSet(static_cast<unsigned>(I), true, false);
            Flow->MoveLoc[I] = Args[0]->getBeginLoc();
          }
        } else {
          nullSet(static_cast<unsigned>(I), true, true);
        }
      }
    return;
  case BuiltinKind::FreeMem:
    checkArenaFree(Args[0]);
    Expect(Args[0], T[0]->isPointer(), "a pointer");
    if (T[0]->isPointer() && NilPointersHere) {
      requireNotNil(Args[0],
                    "but it is passed to '" + Callee.Spelling.str() + "'");
      if (int I = nullIndexOf(Args[0]); I >= 0) {
        nullSet(static_cast<unsigned>(I), true, false);
        Flow->MoveLoc[I] = Args[0]->getBeginLoc();
      }
    }
    return;
  case BuiltinKind::FillChar:
    Expect(Args[0], isVariableReference(Args[0]) && !containsFile(T[0]),
           "a variable");
    Expect(Args[1], T[1]->isIntegerLike(), "an integer count");
    Expect(Args[2], T[2]->isOrdinal(), "an ordinal fill value");
    if (isVariableReference(Args[0]))
      checkModifiable(Args[0]);
    return;
  default: // Move
    Expect(Args[0], isVariableReference(Args[0]) && !containsFile(T[0]),
           "a source variable");
    Expect(Args[1], isVariableReference(Args[1]) && !containsFile(T[1]),
           "a destination variable");
    Expect(Args[2], T[2]->isIntegerLike(), "an integer count");
    if (isVariableReference(Args[1]))
      checkModifiable(Args[1]);
    return;
  }
}


/// VectorStore(address, vector) | VectorStore(container, offset, vector)
void Checker::checkVectorStore(ProcCallStmt *S){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.size() != 2 && Args.size() != 3) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects 2 or 3 arguments",
                {S->getRange()});
    for (Expr *A : Args)
      check(A);
    return;
  }
  Type *C = check(Args[0]);
  Type *Second = Args.size() == 3 ? check(Args[1]) : nullptr;
  if (auto *SV = llvm::dyn_cast_or_null<VectorType>(Second);
      SV && SV->isScalable()) { // VectorStore(address, vector, mask)
    Type *V = Second, *M = check(Args[2]);
    if (C->isError() || V->isError() || M->isError())
      return;
    if (!C->isPointer())
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects an address, not " +
                      quoted(C),
                  {Args[0]->getRange()});
    auto *VT = llvm::cast<VectorType>(V);
    auto *MT = llvm::dyn_cast<VectorType>(M);
    if (!MT || !MT->getElementType()->getBase()->isBoolean() ||
        !MT->sameLanes(VT))
      Diags.error(Args[2]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a mask of the lanes of " +
                      quoted(V) + " (a vector of booleans), not " + quoted(M),
                  {Args[2]->getRange()});
    return;
  }
  if (Args.size() == 2) {
    Type *V = check(Args[1]);
    if (C->isError() || V->isError())
      return;
    if (!C->isPointer())
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects an address, not " +
                      quoted(C),
                  {Args[0]->getRange()});
    if (!V->isVector())
      Diags.error(Args[1]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a vector, not " + quoted(V),
                  {Args[1]->getRange()});
    return;
  }
  Type *Off = Second;
  Type *V = check(Args[2]);
  if (C->isError() || Off->isError() || V->isError())
    return;
  auto *VT = llvm::dyn_cast<VectorType>(V);
  if (!VT) {
    Diags.error(Args[2]->getBeginLoc(),
                "'" + Callee.Spelling + "' expects a vector, not " + quoted(V),
                {Args[2]->getRange()});
    return;
  }
  if (VT->isScalable()) {
    Diags.error(Args[2]->getBeginLoc(),
                "'" + Callee.Spelling + "' of a scalable vector takes an "
                "address (and a mask), not a container and an offset",
                {Args[2]->getRange()});
    return;
  }
  bool W = false;
  const char *Err = nullptr;
  Type *Elem = vectorContainerElem(C, Ctx, /*NeedWrite=*/true, W, Err);
  if (!Elem || !W || Err) {
    Diags.error(Args[0]->getBeginLoc(),
                "'" + Callee.Spelling + "' expects " +
                    llvm::StringRef(Err ? Err : "a writable span, array, or string") +
                    ", not " + quoted(C),
                {Args[0]->getRange()});
    return;
  }
  if (C->isAnsiString()) {
    if (!isVariableReference(Args[0]))
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' requires a string variable",
                  {Args[0]->getRange()});
    else
      checkModifiable(Args[0]);
  } else if (!C->isSpan()) {
    if (VarDecl *CV = constParamRoot(Args[0])) {
      Diags.error(Args[0]->getBeginLoc(),
                  "cannot write to read-only '" + CV->getName().Spelling + "'",
                  {Args[0]->getRange()});
      noteDeclaredHere(CV);
    } else if (C->isArray() && !isVariableReference(Args[0])) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'" + Callee.Spelling + "' requires a variable array",
                  {Args[0]->getRange()});
    }
  }
  unsigned VBytes = static_cast<unsigned>(VT->getCount()) *
                    vectorScalarBytes(VT->getElementType());
  unsigned EBytes = vectorScalarBytes(Elem);
  // The lanes are written unchecked: into elements of which every value is
  // valid, or booleans into booleans.
  bool AnyValue = Elem->isInteger() || Elem->isChar() || Elem->isWideChar() ||
                  Elem->isReal();
  if (VBytes == 0 || EBytes == 0 || (VBytes % EBytes) != 0)
    Diags.error(Args[0]->getBeginLoc(),
                "vector size does not align cleanly with container element type " +
                    quoted(Elem),
                {Args[0]->getRange()});
  else if (!AnyValue &&
           !(Elem->isBoolean() && VT->getElementType()->isBoolean()))
    Diags.error(Args[0]->getBeginLoc(),
                "'" + Callee.Spelling + "' cannot write elements of type " +
                    quoted(Elem) + ", as not every value it stores is valid",
                {Args[0]->getRange()});
  if (!Off->isIntegerLike())
    Diags.error(Args[1]->getBeginLoc(),
                "'" + Callee.Spelling + "' offset must be an integer, not " +
                    quoted(Off),
                {Args[1]->getRange()});
}

/// SpanFill's value of type T is one an element (of type Elem) can be
/// assigned, a constant one within the element's range; or, for elements of
/// type char or byte, a constant of the other one that fits ('a' for bytes,
/// 65 for chars).
void Checker::checkFillValue(Type *Elem, Type *T, Expr *Value){
  auto C = fold(Value);
  bool Constant = C && C->Value.K == ConstValue::Ordinal;
  bool OtherByte = Constant &&
                   ((Elem->isChar() && T->isIntegerLike()) ||
                    (Elem == Ctx.getByteType() && T->isChar()));
  if (!isAssignable(Elem, T) && !OtherByte) {
    Diags.error(Value->getBeginLoc(),
                "'spanfill' cannot fill elements of " + quoted(Elem) +
                    " with a value of type " + quoted(T),
                {Value->getRange()});
    return;
  }
  checkWideToChar(Elem, Value);
  if (Constant && !constantInRange(C->Value.Int, C->Ty, Elem))
    Diags.error(Value->getBeginLoc(),
                "value " + formatValue(C->Ty, C->Value.Int) +
                    " is out of range for " + quoted(Elem),
                {Value->getRange()});
}

void Checker::checkSpanProc(ProcCallStmt *S, BuiltinKind K){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  if (Args.size() != 2) {
    Diags.error(Callee.Loc, "'" + Callee.Spelling + "' expects 2 arguments",
                {S->getRange()});
    for (Expr *A : Args)
      check(A);
    return;
  }
  Type *T0 = check(Args[0]), *T1 = check(Args[1]);
  if (T0->isError() || T1->isError())
    return;
  if (K == BuiltinKind::SpanFill) {
    bool W = false;
    const char *Err = nullptr;
    Type *Elem = vectorContainerElem(T0, Ctx, /*NeedWrite=*/true, W, Err);
    if (!Elem || !W || Err || T0->isAnsiString()) {
      Diags.error(Args[0]->getBeginLoc(),
                  "'spanfill' expects a writable span or byte/char array, not " +
                      quoted(T0),
                  {Args[0]->getRange()});
      return;
    }
    if (!T0->isSpan())
      checkSpanWritable(Ctx.getSpanType(Elem, false), Args[0],
                        Args[0]->getBeginLoc());
    bool ByteElems = vectorScalarBytes(Elem) == 1;
    if (!ByteElems) // the value's byte is written to each element
      Diags.error(Args[0]->getBeginLoc(),
                  "'spanfill' only supports 1-byte elements, not " +
                      quoted(Elem),
                  {Args[0]->getRange()});
    if (!T1->isOrdinal())
      Diags.error(Args[1]->getBeginLoc(),
                  "'spanfill' expects an ordinal fill value, not " + quoted(T1),
                  {Args[1]->getRange()});
    else if (ByteElems)
      checkFillValue(Elem, T1, Args[1]);
    return;
  }
  // SpanCopy(src, dst)
  bool W = false;
  const char *Err = nullptr;
  Type *DstElem = vectorContainerElem(T1, Ctx, /*NeedWrite=*/true, W, Err);
  if (!DstElem || !W || Err || T1->isAnsiString()) {
    Diags.error(Args[1]->getBeginLoc(),
                "'spancopy' destination must be a writable span or array, not " +
                    quoted(T1),
                {Args[1]->getRange()});
    return;
  }
  if (!T1->isSpan())
    checkSpanWritable(Ctx.getSpanType(DstElem, false), Args[1],
                      Args[1]->getBeginLoc());
  Type *RoTarget = Ctx.getSpanType(DstElem, true);
  // chars and bytes copy into each other: into char and byte themselves, not
  // a subrange, which a byte or char need not be in.
  bool ByteCharOk = false;
  if (DstElem->isChar())
    ByteCharOk = isAssignable(Ctx.getSpanType(Ctx.getByteType(), true), T0);
  else if (DstElem == Ctx.getByteType())
    ByteCharOk = isAssignable(Ctx.getSpanType(Ctx.getCharType(), true), T0) ||
                 isCharSpanLiteral(Ctx.getSpanType(Ctx.getCharType(), true), Args[0]);
  if (!isAssignable(RoTarget, T0) && !isCharSpanLiteral(RoTarget, Args[0]) &&
      !ByteCharOk)
    Diags.error(Args[0]->getBeginLoc(),
                "'spancopy' source of type " + quoted(T0) +
                    " is not compatible with destination element type " +
                    quoted(DstElem),
                {Args[0]->getRange()});
}



/// TileZero; TileMopa(t, pa, pb, a, b), TileMops; TileLoadRow(t, k, mask,
/// address), TileStoreRow: the matrix extension's tiles, in a routine that
/// has ZA ([NewZA], [SharesZA]) and, but for TileZero, runs in streaming mode
/// ([Streaming], [LocallyStreaming]).
void Checker::checkTileProc(ProcCallStmt *S, BuiltinKind K){
  const Identifier &Callee = S->getCallee();
  auto Args = S->getArgs();
  size_t Want = K == BuiltinKind::TileZero ? 0
                : (K == BuiltinKind::TileMopa || K == BuiltinKind::TileMops) ? 5
                                                                             : 4;
  if (Args.size() != Want) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' expects " + std::to_string(Want) +
                    (Want == 1 ? " argument" : " arguments"),
                {S->getRange()});
    for (Expr *A : Args)
      check(A);
    return;
  }
  llvm::SmallVector<Type *, 5> Ts;
  for (Expr *A : Args)
    Ts.push_back(check(A));
  for (Type *T : Ts)
    if (T->isError())
      return;
  if (!CurRoutine || !(CurRoutine->hasAttribute("newza") ||
                       CurRoutine->hasAttribute("sharesza"))) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' needs a routine that has ZA: mark "
                "it [NewZA] or [SharesZA]",
                {S->getRange()});
    return;
  }
  if (K != BuiltinKind::TileZero && !CurRoutine->hasAttribute("streaming") &&
      !CurRoutine->hasAttribute("locallystreaming")) {
    Diags.error(Callee.Loc,
                "'" + Callee.Spelling + "' needs a routine in streaming mode: "
                "mark it [Streaming] or [LocallyStreaming]",
                {S->getRange()});
    return;
  }
  if (K == BuiltinKind::TileZero)
    return;
  // the mask: a scalable vector of booleans; its lanes say the element size
  auto MaskOf = [&](size_t I) -> VectorType * {
    auto *MT = llvm::dyn_cast<VectorType>(Ts[I]);
    if (!MT || !MT->isScalable() ||
        !MT->getElementType()->getBase()->isBoolean()) {
      Diags.error(Args[I]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a mask (a scalable "
                  "vector of booleans), not " + quoted(Ts[I]),
                  {Args[I]->getRange()});
      return nullptr;
    }
    return MT;
  };
  auto Tile = [&](VectorType *MT) {
    auto C = fold(Args[0]);
    if (!C || C->Value.K != ConstValue::Ordinal) {
      Diags.error(Args[0]->getBeginLoc(),
                  "the tile of '" + Callee.Spelling + "' must be a constant",
                  {Args[0]->getRange()});
      return;
    }
    int64_t Tiles = 16 / MT->getCount(); // bytes of a lane: 1, 2, 4, 8 tiles
    if (C->Value.Int < 0 || C->Value.Int >= Tiles)
      Diags.error(Args[0]->getBeginLoc(),
                  "tile " + std::to_string(C->Value.Int) + " does not exist: "
                  "with lanes of " + std::to_string(16 / MT->getCount()) +
                  " byte(s) the tiles are 0.." + std::to_string(Tiles - 1),
                  {Args[0]->getRange()});
  };
  if (K == BuiltinKind::TileMopa || K == BuiltinKind::TileMops) {
    VectorType *PA = MaskOf(1), *PB = MaskOf(2);
    auto *A = llvm::dyn_cast<VectorType>(Ts[3]);
    auto *B = llvm::dyn_cast<VectorType>(Ts[4]);
    if (!A || !A->isScalable() || !A->getElementType()->isReal() ||
        !B || !B->isScalable() || !B->getElementType()->isReal() ||
        !A->sameLanes(B) ||
        A->getElementType()->getBase() != B->getElementType()->getBase()) {
      Diags.error(Args[3]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects two scalable vectors of "
                  "the same real type, not " + quoted(Ts[3]) + " and " +
                      quoted(Ts[4]),
                  {Args[3]->getRange()});
      return;
    }
    if (PA && !PA->sameLanes(A))
      Diags.error(Args[1]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a mask of the lanes of " +
                      quoted(Ts[3]) + ", not " + quoted(Ts[1]),
                  {Args[1]->getRange()});
    if (PB && !PB->sameLanes(A))
      Diags.error(Args[2]->getBeginLoc(),
                  "'" + Callee.Spelling + "' expects a mask of the lanes of " +
                      quoted(Ts[4]) + ", not " + quoted(Ts[2]),
                  {Args[2]->getRange()});
    Tile(A);
    return;
  }
  // TileLoadRow / TileStoreRow (t, k, mask, address)
  VectorType *M = MaskOf(2);
  if (!Ts[1]->isIntegerLike())
    Diags.error(Args[1]->getBeginLoc(),
                "the row of '" + Callee.Spelling + "' must be an integer, not " +
                    quoted(Ts[1]),
                {Args[1]->getRange()});
  if (!Ts[3]->isPointer())
    Diags.error(Args[3]->getBeginLoc(),
                "'" + Callee.Spelling + "' expects an address, not " +
                    quoted(Ts[3]),
                {Args[3]->getRange()});
  if (M)
    Tile(M);
}
