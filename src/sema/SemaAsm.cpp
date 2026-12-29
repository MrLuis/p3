// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- SemaAsm.cpp - asm blocks -------------------------------------------===//
//
// `asm ... end ['EAX', ...]` becomes LLVM inline assembly: this file resolves
// the names in the text, says which registers the block changes, and writes
// the template. Code generation emits it; LLVM's assembler checks it.
//
//===----------------------------------------------------------------------===//

#include "Checker.h"
#include "p3/Basic/AsmArm64.h"
#include "p3/Basic/AsmX86.h"
#include "llvm/TargetParser/Triple.h"

#include <set>

using namespace p3;
using namespace p3::detail;

/// An asm block being translated.
struct p3::detail::AsmText {
  bool Arm = false;     ///< ARM64; else x86-64
  bool Apple = false;   ///< its symbols and its calling convention
  bool Intel = false, Whole = false, NoFrame = false;
  bool Windows = false; ///< the calling convention is Win64's
  std::string Template; ///< LLVM's: $$ is a dollar, ${N} operand N
  llvm::SmallVector<SourceLocation, 16> Lines;
  llvm::SmallVector<Expr *, 8> Args, Refs;
  llvm::SmallVector<AsmBlock::OperandKind, 8> Kinds;
  /// Each variable is one operand; so is a field of one, by its offset, on
  /// ARM64, where nothing can be added to an operand, and a symbol.
  std::map<std::pair<Decl *, int64_t>, unsigned> Operand;
  static constexpr int64_t AsSymbol = INT64_MIN;
  bool X32 = false;   ///< 32-bit x86
  int64_t Popped32 = 0; ///< its bytes of parameters that the routine pops
  llvm::StringMap<SourceLocation> Labels; ///< .Lname, @name: as defined
  /// The registers the text uses, in the order they are met, and where (a
  /// whole register, its name as written); those it pushes and pops, those
  /// it stores in memory, and those an instruction has as its destination.
  llvm::SmallVector<std::pair<std::string, AsmPiece>, 8> Used;
  std::set<std::string> Pushed, Popped, Stored, Changed;
  /// Variables and constants whose names are registers', reported.
  std::set<Decl *> Hidden;

  // The whole body of a routine: where its parameters, variables and result
  // are, and the arguments of the call before those that are symbols.
  struct Place {
    std::string Register; ///< empty: at Offset from the frame pointer
    int64_t Offset = 0;
    bool Caller = false;  ///< ARM64: from the end of the frame
  };
  std::map<Decl *, Place> Places;
  int64_t FrameSize = 0;
  bool ResultNamed = false;
  size_t FirstSymbol = 0;

  void use(std::string Whole, AsmPiece P) {
    for (auto &[W, X] : Used)
      if (W == Whole)
        return;
    Used.push_back({std::move(Whole), P});
  }
  void line(const llvm::Twine &Text, SourceLocation Loc) {
    if (!Template.empty())
      Template += "\n\t";
    Template += Text.str();
    Lines.push_back(Loc);
  }
  /// The whole register that Name (lower case) is a part of; see AsmX86.h.
  /// 32-bit x86's have x86-64's names there (eax: rax); see shown.
  std::string whole(llvm::StringRef Name) const {
    if (X32 && !x86::isIn32(Name))
      return "";
    return Arm ? arm64::wholeRegister(Name) : x86::wholeRegister(Name);
  }
  /// The name of the whole register Whole.
  std::string shown(llvm::StringRef Whole) const {
    return X32 && Whole.starts_with("r") ? "e" + Whole.drop_front().str()
                                         : Whole.str();
  }
  /// May a routine leave Whole changed, and may a call change it?
  bool mayChange(llvm::StringRef Whole) const {
    if (Arm)
      return arm64::routineMayChange(Whole) ||
             (Whole == "x30" && !NoFrame); // (the frame has it)
    if (X32)
      return Whole == "rax" || Whole == "rcx" || Whole == "rdx" ||
             !Whole.starts_with("r");
    return x86::routineMayChange(Whole, Windows);
  }
  unsigned pointerBytes() const { return X32 ? 4 : 8; }
  llvm::StringRef processor() const {
    return Arm ? "ARM64" : X32 ? "x86" : "x86-64";
  }
};

/// What a name in the text is.
struct p3::detail::AsmRef {
  enum Kind {
    None,     ///< reported
    Constant, ///< Value
    Operand,  ///< the block's memory operand Index, Value bytes into it
    Slot,     ///< Value bytes from the routine's frame pointer
    Symbol,   ///< the global variable of operand Index, Value bytes into it
    Routine,  ///< the routine of operand Index
    Register  ///< a parameter in register Reg
  } K = None;
  int64_t Value = 0;
  unsigned Index = 0;
  std::string Reg;
  unsigned Bytes = 0;  ///< a scalar's size (a register: of what it holds)
  unsigned Element = 0; ///< the same, or that of an array's elements
  bool Global = false; ///< a variable that is not on the stack
  bool Caller = false; ///< a Slot of ARM64 from the end of the frame
  bool isMemory() const { return K == Operand || K == Slot || K == Symbol; }
};

static bool isNameStart(llvm::StringRef W) {
  return !W.empty() && (llvm::isAlpha(W[0]) || W[0] == '_');
}

static bool isLabelName(llvm::StringRef W) {
  return W.starts_with_insensitive(".l") || W.starts_with("@");
}

/// A label as Labels has it: @Name in any case, .LName as written.
static std::string asmLabelKey(llvm::StringRef W) {
  return W.starts_with("@") ? W.lower() : W.str();
}

/// The assembler's name of label W, which each copy of the block has of its
/// own.
static std::string labelSymbol(llvm::StringRef W) {
  std::string S = "${:private}asm";
  std::string Name = asmLabelKey(W);
  W = Name;
  for (; W.consume_front("@");)
    S += "at";
  W.consume_front_insensitive(".l");
  return S + "_" + W.str() + "_${:uid}";
}

/// The name of the register of parameter R in an instruction that works on
/// Bytes bytes (0: unknown). C's callers extend a smaller one to 32 bits, and
/// Free Pascal calls it by that register: `mov eax, B`.
static std::string asmParameter(const AsmRef &R, unsigned Bytes) {
  return x86::partOf(R.Reg, R.Bytes < 4 && Bytes == 4 ? 4 : R.Bytes);
}

static std::string signedText(int64_t V) {
  return (V < 0 ? "" : "+") + std::to_string(V);
}

/// Name P of the text, `Name` or `Name.Field` (Text: without a leading dot):
/// a variable (Written: the instruction writes it), a routine or a constant,
/// which the offset of a type's field is too: `TPoint.Y`. Symbol: the text
/// wants the address of a global variable.
AsmRef Checker::asmName(const AsmPiece &P, llvm::StringRef Text, bool Written,
                        AsmText &A, bool Symbol) {
  AsmRef R;
  llvm::SmallVector<llvm::StringRef, 4> Path;
  Text.split(Path, '.');
  SourceLocation Loc =
      P.Loc.getLocWithOffset((int)(P.Text.size() - Text.size()));
  Identifier Id{Ctx.getStrings().intern(Path[0].lower()), Path[0], Loc};
  SourceRange All(Loc, Loc.getLocWithOffset((int)Text.size()));
  auto Cannot = [&](const llvm::Twine &What) {
    Diags.error(Loc, What + " cannot be used in an asm block yet: '" + Text +
                         "'",
                {All});
    return AsmRef();
  };
  WithContext *W = nullptr;
  Decl *D = Cur->lookup(Id.Name, &W);
  if (!D) {
    diagUndeclared(Id);
    return R;
  }
  // The offset of the fields Path[1], ... from the start of a T, which
  // becomes the last one's type.
  auto Fields = [&](Type *&T) -> std::optional<int64_t> {
    int64_t Offset = 0;
    for (llvm::StringRef F : llvm::ArrayRef<llvm::StringRef>(Path).drop_front()) {
      auto *RT = llvm::dyn_cast<RecordType>(T);
      if (!RT || RT->isBitPacked()) {
        Cannot(T->isClass() ? "a field of a class"
                            : "a field of type " + quoted(T));
        return std::nullopt;
      }
      FieldDecl *FD = RT->findField(F.lower());
      if (!FD) {
        Diags.error(Loc, "no field named '" + F + "' in " + quoted(RT), {All});
        return std::nullopt;
      }
      if (sizeOfType(RT)) // (lays the record out)
        Offset += (int64_t)Layout->FieldOffsets.lookup(FD);
      T = FD->getType();
    }
    return Offset;
  };
  if (W || llvm::isa<FieldDecl>(D))
    return Cannot("a field");
  if (auto *TD = llvm::dyn_cast<TypeDecl>(D)) {
    Type *T = TD->getType();
    if (Path.size() == 1 || !T || TD->isGeneric())
      return Cannot("this name");
    if (std::optional<int64_t> Offset = Fields(T)) {
      R.K = AsmRef::Constant;
      R.Value = *Offset;
    }
    return R;
  }
  auto *N = Ctx.create<NameRefExpr>(Id);
  if (auto *Fn = llvm::dyn_cast<RoutineDecl>(D)) {
    if (Path.size() > 1 || Fn->isMethod() || Fn->getParent() ||
        Fn->isGeneric() || Fn->isOverloaded() || Fn->isAsync() ||
        Fn->isIterator() || Fn->isLambda())
      return Cannot(Path.size() > 1 || Fn->isOverloaded() ? "this name"
                                                          : "such a routine");
    if (Fn->isExternal())
      return Cannot("an external routine");
    N->setDecl(Fn);
    N->setType(Ctx.getUntypedType());
    A.Refs.push_back(N);
    auto [It, New] =
        A.Operand.try_emplace({D, 0}, A.Args.size() - A.FirstSymbol);
    if (New) {
      auto *At = Ctx.create<AddrOfExpr>(All, N);
      check(At);
      A.Args.push_back(At);
      A.Kinds.push_back(AsmBlock::Routine);
    }
    R.K = AsmRef::Routine;
    R.Index = It->second;
    return R;
  }
  auto *V = llvm::dyn_cast<VarDecl>(D);
  if (!V) {
    if (!llvm::isa<ConstDecl>(D) || Path.size() > 1)
      return Cannot(llvm::isa<BuiltinDecl>(D) ? "a built-in routine" : "this name");
    Type *T = check(N);
    A.Refs.push_back(N);
    std::optional<Constant> C = T->isOrdinal() ? fold(N) : std::nullopt;
    if (!C)
      return T->isError() ? R : Cannot("a constant that is not an ordinal");
    R.K = AsmRef::Constant;
    R.Value = C->Value.Int;
    return R;
  }

  bool Own = V->getOwner() && V->getOwner() == CurRoutine;
  R.Global = !V->getOwner() || V->isTypedConst();
  if (V->getOwner() && !Own && !V->isTypedConst())
    return Cannot("a variable of an enclosing routine");
  if (Symbol && !R.Global) {
    Diags.error(Loc, "'" + Text + "' is not a global variable: it has no "
                     "address of its own in an asm block",
                {All});
    return R;
  }
  bool Result = A.Whole && CurRoutine && V == CurRoutine->getResultVar();
  bool Loop = llvm::any_of(ActiveFors, [&](const ActiveFor &F) {
    return F.Var == V;
  });
  AsmBlock::OperandKind Kind =
      V->isVarParam() || V->isConstRefParam() ? AsmBlock::Address
      : V->isConstParam() || V->isReadOnly() || Loop ? AsmBlock::Copy
                                                     : AsmBlock::Variable;
  Type *T;
  if (Result) { // (the name can also be the function's)
    N->setDecl(V);
    N->setType(T = V->getType());
  } else {
    T = checkAllowingUntyped(N);
  }
  if (T->isError())
    return R;
  A.Refs.push_back(N);
  Type *Var = T;
  if (Path.size() > 1) {
    if (Kind == AsmBlock::Address) {
      Diags.error(Loc, "'" + Path[0] + "' is a variable's address here: load it "
                       "into a register and use the field from there",
                  {All});
      return R;
    }
    std::optional<int64_t> Offset = Fields(T);
    if (!Offset)
      return R;
    R.Value = *Offset;
  }
  auto IsPlain = [&](Type *X) {
    return (X->isRecord() || X->isArray()) && !isManaged(X) &&
           !containsOwned(X);
  };
  bool Scalar = T->isOrdinal() || T->isReal() || T->isPointer();
  std::optional<uint64_t> Bytes =
      Kind == AsmBlock::Address ? A.pointerBytes() : sizeOfType(T);
  if (Scalar || Kind == AsmBlock::Address)
    R.Bytes = Bytes ? (unsigned)*Bytes : 0;
  R.Element = R.Bytes;
  if (auto *Array = llvm::dyn_cast<ArrayType>(T); Array && !R.Bytes) {
    Type *E = Array->getElementType();
    while (auto *Inner = llvm::dyn_cast<ArrayType>(E))
      E = Inner->getElementType();
    if (E->isOrdinal() || E->isReal() || E->isPointer())
      R.Element = (unsigned)sizeOfType(E).value_or(0);
  }

  if (A.Whole || Symbol) {
    if (auto It = A.Places.find(V); It != A.Places.end() && !Result) {
      if (!It->second.Register.empty()) {
        if (Path.size() > 1)
          return Cannot("a field of a parameter in a register");
        R.K = AsmRef::Register;
        R.Reg = It->second.Register;
        if (!R.Bytes)
          R.Bytes = A.pointerBytes();
        return R;
      }
      R.K = AsmRef::Slot;
      R.Value += It->second.Offset;
      R.Caller = It->second.Caller;
      if (!R.Bytes && Path.size() == 1 && V->isParam())
        R.Bytes = R.Element = A.pointerBytes();
      if (A.NoFrame && V->isParam()) {
        Diags.error(Loc, "parameter '" + Text + "' is on the stack: a "
                         "'nostackframe' routine must find it from " +
                             (A.Arm ? "SP" : A.X32 ? "ESP" : "RSP"),
                    {All});
        return AsmRef();
      }
      return R;
    }
    if (!R.Global) {
      if (V->isParam()) // (of a type that was reported)
        return AsmRef();
      if (A.NoFrame) {
        Diags.error(Loc, (Result ? "a 'nostackframe' routine leaves its result "
                                   "in a register: '"
                                 : "a 'nostackframe' routine has no variables "
                                   "of its own: '") +
                             Text + "'",
                    {All});
        return AsmRef();
      }
      if (!Scalar && !IsPlain(Var))
        return Cannot("a variable of type " + quoted(T));
      if (V->getAbsolute() || V->isInitializedVar())
        return Cannot("this variable");
      int64_t Size = std::max<int64_t>(1, sizeOfType(Var).value_or(8));
      int64_t Align = Size >= 16 ? 16 : Size > 4 ? 8 : Size > 2 ? 4 : Size;
      AsmText::Place &Place = A.Places[V];
      if (!Place.Offset && A.Arm) { // (above x29 and x30, which are saved)
        Place.Offset = 16 + (int64_t)llvm::alignTo(A.FrameSize, Align);
        A.FrameSize = Place.Offset - 16 + Size;
      } else if (!Place.Offset) {
        A.FrameSize = llvm::alignTo(A.FrameSize + Size, Align);
        Place.Offset = -A.FrameSize;
      }
      A.ResultNamed |= Result;
      R.K = AsmRef::Slot;
      R.Value += Place.Offset;
      return R;
    }
    if (V->isThreadVar() || V->isExternal() || V->getAbsolute())
      return Cannot("this variable");
  }

  if (!Scalar && !(Kind == AsmBlock::Address && T->isUntyped()) &&
      !IsPlain(Var))
    return Cannot("a variable of type " + quoted(T));
  if (Kind == AsmBlock::Copy && !Var->isOrdinal() && !Var->isReal() &&
      !Var->isPointer()) {
    if (V->isParam())
      return Cannot("a constant parameter of type " + quoted(Var));
    Kind = AsmBlock::Fixed; // (a constant record: itself, not a copy)
  }
  if (Kind != AsmBlock::Variable && Written) {
    if (Kind == AsmBlock::Address)
      Diags.error(Loc, "'" + Text + "' is a variable's address here: load "
                       "it into a register and write through that",
                  {All});
    else if (Loop)
      checkNotForControlVar(N);
    else
      checkModifiable(N);
    return AsmRef();
  }
  if (Kind == AsmBlock::Variable && !checkModifiable(N))
    return AsmRef();
  if (A.Whole || Symbol)
    Kind = AsmBlock::Symbol;
  Expr *Arg = N;
  int64_t Part = Kind == AsmBlock::Symbol ? AsmText::AsSymbol : 0;
  if (A.Arm && Part == 0 && Path.size() > 1) { // the field, as an operand
    Part = R.Value;
    R.Value = 0;
    for (llvm::StringRef F : llvm::ArrayRef<llvm::StringRef>(Path).drop_front())
      Arg = Ctx.create<FieldExpr>(
          All, Arg, Identifier{Ctx.getStrings().intern(F.lower()), F, Loc});
    check(Arg);
  }
  auto [It, New] =
      A.Operand.try_emplace({V, Part}, A.Args.size() - A.FirstSymbol);
  if (New) {
    markAliasedBase(N);
    A.Args.push_back(Arg);
    A.Kinds.push_back(Kind);
  }
  R.K = A.Whole || Symbol ? AsmRef::Symbol : AsmRef::Operand;
  R.Index = It->second;
  return R;
}

/// The number W of an operand in Intel's syntax: 12, 0x1F, $1F (W without
/// the dollar and Hex), 1Fh, 101b.
static std::optional<uint64_t> intelNumber(llvm::StringRef W, bool Hex) {
  uint64_t V;
  std::string L = W.lower();
  llvm::StringRef S = L;
  unsigned Radix = Hex ? 16 : 10;
  if (!Hex) {
    if (S.consume_front("0x") || S.consume_back("h"))
      Radix = 16;
    else if (S.size() > 1 && S.consume_front("%"))
      Radix = 2;
    else if (S.size() > 1 && S.find_first_not_of("01") == S.size() - 1 &&
             S.consume_back("b"))
      Radix = 2;
  }
  if (S.empty() || S.getAsInteger(Radix, V))
    return std::nullopt;
  return V;
}

/// `sizeof(T)` or `type T` at Ps[K]: the size, and K at its last piece.
std::optional<int64_t> Checker::asmSizeOf(llvm::ArrayRef<AsmPiece> Ps,
                                          size_t &K) {
  bool Parens = K + 1 < Ps.size() && Ps[K + 1].Text == "(";
  size_t Name = K + (Parens ? 2 : 1);
  if (Name >= Ps.size() || !isNameStart(Ps[Name].Text) ||
      (Parens && (Name + 1 >= Ps.size() || Ps[Name + 1].Text != ")"))) {
    Diags.error(Ps[K].Loc, "expected the name of a type or variable after '" +
                               Ps[K].Text + "' in an asm block");
    return std::nullopt;
  }
  const AsmPiece &P = Ps[Name];
  Identifier Id{Ctx.getStrings().intern(P.Text.lower()), P.Text, P.Loc};
  Decl *D = Cur->lookup(Id.Name);
  if (!D) {
    diagUndeclared(Id);
    return std::nullopt;
  }
  auto *TD = llvm::dyn_cast<TypeDecl>(D);
  auto *V = llvm::dyn_cast<VarDecl>(D);
  Type *T = TD && !TD->isGeneric() ? TD->getType() : V ? V->getType() : nullptr;
  std::optional<uint64_t> Size =
      T && !T->isError() ? sizeOfType(T) : std::nullopt;
  if (!Size) {
    Diags.error(P.Loc, "this name cannot be used in an asm block yet: '" +
                           P.Text + "'",
                {Id.getRange()});
    return std::nullopt;
  }
  K = Name + (Parens ? 1 : 0);
  return (int64_t)*Size;
}

/// The text of character C, or an error at P.
std::optional<std::string> Checker::asmChar(const AsmPiece &P) {
  if (P.Text.size() == 3)
    return std::to_string((unsigned char)P.Text[1]);
  Diags.error(P.Loc, "expected one character between the quotes in an "
                     "asm block (text goes between double quotes)");
  return std::nullopt;
}

/// The symbol of label P, or an error.
std::optional<std::string> Checker::asmLabel(const AsmPiece &P, AsmText &A) {
  if (A.Labels.count(asmLabelKey(P.Text)))
    return labelSymbol(P.Text);
  Diags.error(P.Loc, "label '" + P.Text + "' is not defined in this asm block");
  return std::nullopt;
}

/// Register P (Name: lower case, without '%') is used by Mnemonic.
void Checker::asmRegister(llvm::StringRef Name, const AsmPiece &P,
                          llvm::StringRef Mnemonic, AsmText &A) {
  std::string Whole = A.whole(Name);
  if (Whole.empty() || Whole == "-")
    return;
  if (A.Arm)
    return A.use(Whole, P);
  if (Mnemonic.starts_with("push"))
    A.Pushed.insert(Whole);
  else if (Mnemonic.starts_with("pop") && !Mnemonic.starts_with("popcnt"))
    A.Popped.insert(Whole);
  A.use(Whole, P);
}

/// Warns, once in a block, that register P hides a variable or constant of the
/// same name, unless it is the parameter that this register has.
void Checker::asmHides(const AsmPiece &P, AsmText &A) {
  std::string Name = P.Text.lower();
  Decl *D = Cur->lookup(Ctx.getStrings().intern(Name));
  if (!D || (!llvm::isa<VarDecl>(D) && !llvm::isa<ConstDecl>(D)))
    return;
  auto It = A.Places.find(D);
  if (It != A.Places.end() && !It->second.Register.empty() &&
      It->second.Register == A.whole(Name))
    return;
  if (A.Hidden.insert(D).second)
    Diags.warning(P.Loc,
                  "'" + P.Text + "' is the register here, not the " +
                      (llvm::isa<VarDecl>(D) ? "variable" : "constant") +
                      " of that name",
                  {SourceRange(P.Loc, P.Loc.getLocWithOffset(
                                          static_cast<int>(P.Text.size())))});
}

/// Warns if Mnemonic works on Size bytes of memory at P, which has fewer.
void Checker::asmCheckSize(const AsmPiece &P, llvm::StringRef Mnemonic,
                           unsigned Size, const AsmRef &R) {
  if (R.Bytes && Size > R.Bytes)
    Diags.warning(P.Loc,
                  "'" + Mnemonic + "' uses " + llvm::Twine(Size) +
                      " bytes of memory, but '" + P.Text + "' has " +
                      llvm::Twine(R.Bytes),
                  {SourceRange(P.Loc, P.Loc.getLocWithOffset(
                                          (int)P.Text.size()))});
}

/// The operands Ps of an instruction (or directive) in AT&T syntax, as LLVM
/// has them; nullopt: reported.
std::optional<std::string>
Checker::attOperands(llvm::ArrayRef<AsmPiece> Ps, llvm::StringRef Mnemonic,
                     bool Directive, AsmText &A) {
  std::string Line;
  auto Is = [&](size_t K, llvm::StringRef T) {
    return K < Ps.size() && Ps[K].Text == T;
  };
  bool Constant = Directive, AfterWord = true;
  int Parens = 0;
  if (Ps.size() > 1 && Ps[0].Text.starts_with("%") && Is(Ps.size() - 1, ")") &&
      Mnemonic.contains("mov"))
    A.Stored.insert(x86::wholeRegister(Ps[0].Text.drop_front().lower()));
  for (size_t K = 0; K < Ps.size(); ++K) {
    const AsmPiece &P = Ps[K];
    llvm::StringRef W = P.Text;
    std::string Out;
    bool Word = true;
    if (W == "#") {
      Diags.error(P.Loc, "'#' does not start a comment in an asm block: use "
                         "'//' or '{ }'");
      return std::nullopt;
    }
    if (W == "{") { // {%k1}, {z}, {1to16}, {rn-sae}
      for (;; ++K) {
        std::string L = Ps[K].Text.lower();
        Out += L;
        if (L[0] == '%')
          asmRegister(llvm::StringRef(L).drop_front(), Ps[K], Mnemonic, A);
        if (L == "}" || K + 1 == Ps.size())
          break;
      }
      Word = AfterWord = false;
      if (Line.empty())
        Line += ' ';
    } else if (W == "$") {
      Constant = true;
      Out = "$$";
    } else if (W == "," && !Parens) {
      Constant = Directive;
      Out = ", ";
      Word = false;
    } else if (W[0] == '%' && W.size() > 1) {
      Out = W.lower();
      if (A.X32 && !x86::wholeRegister(Out.substr(1)).empty() &&
          A.whole(Out.substr(1)).empty()) {
        Diags.error(P.Loc, "'" + W + "' is not a register of 32-bit x86",
                    {SourceRange(P.Loc,
                                 P.Loc.getLocWithOffset((int)W.size()))});
        return std::nullopt;
      }
      asmRegister(llvm::StringRef(Out).drop_front(), P, Mnemonic, A);
      if ((!K || Is(K - 1, ",")) && (K + 1 == Ps.size() || Is(K + 1, "{")) &&
          x86::changesRegister(Mnemonic))
        A.Changed.insert(x86::wholeRegister(Out.substr(1)));
    } else if (W[0] == '\'') { // 'c': its code
      std::optional<std::string> C = asmChar(P);
      if (!C)
        return std::nullopt;
      Out = *C;
    } else if (W[0] == '"') {
      for (char C : W)
        Out += C == '$' ? "$$" : std::string(1, C);
    } else if (isLabelName(W)) {
      std::optional<std::string> L = asmLabel(P, A);
      if (!L)
        return std::nullopt;
      Out = *L;
    } else if (isNameStart(W)) {
      // N, N+8, N-8(%rip): a global as Free Pascal has it is N
      size_t Next = K + 1;
      int64_t Offset = 0;
      auto Number = [&](size_t I) {
        uint64_t V;
        if (I >= Ps.size() || Ps[I].Text.getAsInteger(0, V))
          return false;
        Offset += Ps[I - 1].Text == "-" ? -(int64_t)V : (int64_t)V;
        return true;
      };
      bool Start = K == 0 || Is(K - 1, ",") || Is(K - 1, "*") ||
                   (K > 1 && Is(K - 1, "+") && llvm::isDigit(Ps[K - 2].Text[0]));
      while (!Constant && (Is(Next, "+") || Is(Next, "-")) && Number(Next + 1))
        Next += 2;
      if (Is(Next, "(") && Next + 2 < Ps.size() &&
          Ps[Next + 1].Text.equals_insensitive("%rip") && Is(Next + 2, ")"))
        Next += 3;
      bool Whole = Start && !Parens &&
                   (Next == Ps.size() || Is(Next, ",") || Is(Next, "{"));
      AsmRef R = asmName(P, W,
                         Whole && Next == Ps.size() &&
                             x86::writesLastOperand(Mnemonic),
                         A);
      auto Bad = [&](const llvm::Twine &Text) {
        Diags.error(P.Loc, Text,
                    {SourceRange(P.Loc,
                                 P.Loc.getLocWithOffset((int)W.size()))});
        return std::nullopt;
      };
      std::string Base;
      switch (R.K) {
      case AsmRef::None:
        return std::nullopt;
      case AsmRef::Constant:
        // (N(%rax): a constant is a displacement)
        if (!Constant && !Is(K + 1, "(") && !Is(K + 1, "+") &&
            !Is(K + 1, "-") && !(K && (Is(K - 1, "+") || Is(K - 1, "-"))))
          return Bad("a constant needs '$' in an asm block: '$" + W + "'");
        Next = K + 1;
        Out = std::to_string(R.Value);
        break;
      case AsmRef::Register:
        if (Constant || Next != K + 1)
          return Bad("parameter '" + W + "' is a register here");
        Out = "%" + asmParameter(R, x86::operandSize(Mnemonic));
        if (!R.Bytes || R.Reg[0] != 'x')
          asmRegister(A.shown(R.Reg), P, Mnemonic, A);
        break;
      case AsmRef::Routine:
        if (Constant || !Whole || Next != K + 1)
          return Bad("a routine can only be called in an asm block: '" + W +
                     "'");
        Out = "${" + std::to_string(R.Index) + ":c}";
        break;
      default:
        if (Constant)
          return Bad("'" + W + "' is a variable: only a constant can follow "
                               "'$' in an asm block");
        if (!Whole)
          return Bad("variable '" + W +
                     "' must be a whole operand in an asm block");
        if (!Offset)
          asmCheckSize(P, Mnemonic, x86::operandSize(Mnemonic), R);
        Offset += R.Value;
        Base = std::to_string(R.Index);
        if (R.K == AsmRef::Slot)
          Out = std::to_string(Offset) + (A.X32 ? "(%ebp)" : "(%rbp)");
        else if (R.K == AsmRef::Symbol)
          Out = "${" + Base + ":c}" + (Offset ? signedText(Offset) : "") +
                (A.X32 ? "" : "(%rip)");
        else
          Out = (Offset ? std::to_string(Offset) + "+" : "") + "${" + Base +
                "}";
      }
      K = Next - 1;
    } else if (llvm::isDigit(W[0])) {
      Out = W.str();
    } else {
      Parens += W == "(" ? 1 : W == ")" ? -1 : 0;
      Out = W.str();
      Word = false;
    }
    if (AfterWord && (Word || K == 0))
      Line += ' ';
    Line += Out;
    AfterWord = Word && W != "$";
  }
  return Line;
}

/// The operands Ps of an instruction or directive of ARM64.
std::optional<std::string>
Checker::armOperands(llvm::ArrayRef<AsmPiece> Ps, llvm::StringRef Mnemonic,
                     bool Directive, AsmText &A) {
  std::string Line;
  auto Is = [&](size_t K, llvm::StringRef T) {
    return K < Ps.size() && Ps[K].Text.equals_insensitive(T);
  };
  auto Bad = [&](const AsmPiece &P, const llvm::Twine &Text) {
    Diags.error(P.Loc, Text,
                {SourceRange(P.Loc, P.Loc.getLocWithOffset(
                                        (int)P.Text.size()))});
    return std::nullopt;
  };
  unsigned Operand = 0, Changed = arm64::changedRegisters(Mnemonic);
  unsigned FirstBytes = 0; // of the first register
  int Brackets = 0;        // inside [ ] or { }
  bool AfterWord = false;
  // Register L (lower case; Bytes: its size) at P.
  auto Register = [&](std::string L, const AsmPiece &P, bool Address) {
    asmRegister(L, P, Mnemonic, A);
    std::string Whole = A.whole(L);
    if (Operand < Changed && !Address)
      A.Changed.insert(Whole);
    if (Mnemonic.starts_with("st") && !Address)
      A.Stored.insert(Whole);
    if (!Operand && !Address)
      FirstBytes = arm64::registerBytes(L);
  };
  bool Address = false; // inside [ ]
  for (size_t K = 0; K < Ps.size(); ++K) {
    const AsmPiece &P = Ps[K];
    llvm::StringRef W = P.Text;
    std::string L = W.lower(), Out;
    bool Word = true;
    // :lo12:Name, as ELF has what Mach-O calls Name@PAGEOFF
    bool Low = W == ":" && Is(K + 1, "lo12") && Is(K + 2, ":") &&
               K + 3 < Ps.size() &&
               (isNameStart(Ps[K + 3].Text) || isLabelName(Ps[K + 3].Text));
    if (Low)
      K += 3;
    const AsmPiece &Q = Ps[K];
    llvm::StringRef N = Q.Text;
    bool Page = false;
    size_t Next = K + 1;
    int64_t Offset = 0;
    // What follows the name: +8, @PAGE, @PAGEOFF.
    auto Suffix = [&] {
      for (;;) {
        uint64_t V;
        if ((Is(Next, "+") || Is(Next, "-")) && Next + 1 < Ps.size() &&
            !Ps[Next + 1].Text.getAsInteger(0, V)) {
          Offset += Is(Next, "-") ? -(int64_t)V : (int64_t)V;
          Next += 2;
        } else if (Is(Next, "@page") || Is(Next, "@pageoff")) {
          (Is(Next, "@page") ? Page : Low) = true;
          ++Next;
        } else {
          return;
        }
      }
    };
    // The address of symbol S, or the part of it that the text asks for.
    auto Symbol = [&](const std::string &S) {
      std::string More = Offset ? signedText(Offset) : "";
      if (A.Apple)
        return S + (Low ? "@PAGEOFF" : Page ? "@PAGE" : "") + More;
      return (Low ? ":lo12:" : "") + S + More;
    };
    if (W == "$" && K + 1 < Ps.size() &&
        llvm::all_of(Ps[K + 1].Text, llvm::isHexDigit)) { // $1F
      Out = "0x" + Ps[++K].Text.lower();
    } else if (W[0] == '\'') { // 'c': its code
      std::optional<std::string> C = asmChar(P);
      if (!C)
        return std::nullopt;
      Out = *C;
    } else if (W[0] == '"' && Directive) {
      for (char C : W)
        Out += C == '$' ? "$$" : std::string(1, C);
    } else if (isLabelName(N)) {
      std::optional<std::string> S = asmLabel(Q, A);
      if (!S)
        return std::nullopt;
      if (!Directive) {
        Suffix();
        Page |= Mnemonic == "adrp" && !Low;
        K = Next - 1;
      }
      Out = Symbol(*S);
    } else if (!Low && !A.whole(L).empty()) {
      Out = L;
      asmHides(P, A);
      // {v0.4s-v3.4s} has those between them too (after v31 comes v0)
      if (std::string Last = A.whole(L), First;
          K > 1 && Is(K - 1, "-") && Last[0] == 'v' &&
          (First = A.whole(Ps[K - 2].Text.lower()))[0] == 'v') {
        unsigned From = 0, To = 0;
        llvm::StringRef(First).drop_front().getAsInteger(10, From);
        llvm::StringRef(Last).drop_front().getAsInteger(10, To);
        for (unsigned N = (From + 1) % 32; From != To && N != To;
             N = (N + 1) % 32)
          Register("v" + std::to_string(N), P, Address);
      }
      Register(L, P, Address);
    } else if (!Low && (((Operand > 1 || Brackets) && arm64::isShift(L)) ||
                        (Operand && K + 1 == Ps.size() &&
                         arm64::isCondition(L, Mnemonic)) ||
                        (arm64::hasOwnWords(Mnemonic) && !Brackets &&
                         isNameStart(W)) ||
                        (K && Is(K - 1, "/") && (L == "z" || L == "m")))) {
      Out = L;
    } else if (isNameStart(N)) {
      if (!Cur->lookup(Ctx.getStrings().intern(L)) &&
          !x86::wholeRegister(L).empty())
        return Bad(P, "'" + W + "' is a register of x86, and this program is "
                                "built for ARM64");
      if (!Directive)
        Suffix();
      Page |= Mnemonic == "adrp" && !Low;
      bool Last = !Brackets && K && Is(K - 1, ",") && Next == Ps.size();
      AsmRef R = asmName(Q, N, Last && arm64::writesMemory(Mnemonic), A,
                         Low || Page);
      if (R.K != AsmRef::None && R.K != AsmRef::Constant && Directive)
        return Bad(Q, "expected a constant in an asm block, not '" + N + "'");
      switch (R.K) {
      case AsmRef::None:
        return std::nullopt;
      case AsmRef::Constant:
        Next = K + 1;
        Out = std::to_string(R.Value);
        break;
      case AsmRef::Register: {
        if (Next != K + 1)
          return Bad(Q, "parameter '" + N + "' is a register here");
        bool Whole = R.Bytes == 8 || (Address && Is(K - 1, "["));
        Out = (R.Reg[0] == 'v' ? Whole ? "d" : "s" : Whole ? "x" : "w") +
              R.Reg.substr(1);
        Register(Out, Q, Address);
        break;
      }
      case AsmRef::Routine:
        Offset += R.Value;
        Out = Symbol("${" + std::to_string(R.Index) + "}");
        break;
      case AsmRef::Symbol:
        if (!Low && !Page)
          return Bad(Q, "'" + N + "' is a global variable: load its address "
                                  "first, with adrp and " +
                            N + "@PAGE and with add and " + N + "@PAGEOFF");
        Offset += R.Value;
        Out = Symbol("${" + std::to_string(R.Index) + "}");
        break;
      default:
        if (!Last || !arm64::hasMemory(Mnemonic))
          return Bad(Q, "'" + N + "' is in memory: only a load or a store can "
                                  "have it, as its last operand");
        if (Offset && R.K == AsmRef::Operand)
          return Bad(Q, "nothing can be added to '" + N + "' in an asm block "
                        "for ARM64: load its address from a pointer");
        if (!Offset)
          asmCheckSize(Q, Mnemonic, arm64::memoryBytes(Mnemonic, FirstBytes),
                       R);
        Offset += R.Value;
        // (\1: from the end of the frame, which asmFrame knows)
        Out = R.K == AsmRef::Operand ? "${" + std::to_string(R.Index) + "}"
              : R.Caller ? "[x29, #\1" + std::to_string(Offset) + "\1]"
                         : "[x29, #" + std::to_string(Offset) + "]";
      }
      K = Next - 1;
    } else if (llvm::isDigit(W[0])) {
      Out = L;
    } else if (W[0] == '%' && W.size() > 1) {
      return Bad(P, "'" + W + "' is a register of x86, and this program is "
                              "built for ARM64");
    } else if (W[0] == '"' || W == "$") {
      return Bad(P, "unexpected '" + W + "' in an operand of an asm block");
    } else {
      Brackets += W == "[" || W == "{" ? 1 : W == "]" || W == "}" ? -1 : 0;
      Address = W == "[" || (W != "]" && Address);
      Operand += W == "," && !Brackets;
      Out = W == "," ? ", " : W.str();
      Word = false;
    }
    if ((AfterWord && (Word || W == "#")) || Line.empty())
      Line += ' ';
    Line += Out;
    AfterWord = Word;
  }
  return Line;
}

/// The operands of a data directive (db, dw, ...): numbers, constants,
/// characters and, of bytes, text.
std::optional<std::string>
Checker::intelData(llvm::ArrayRef<AsmPiece> Ps, bool Bytes, AsmText &A) {
  std::string Line = " ";
  for (size_t K = 0; K < Ps.size(); ++K) {
    const AsmPiece &P = Ps[K];
    llvm::StringRef W = P.Text;
    bool Hex = W == "$" && K + 1 < Ps.size();
    if (Hex)
      W = Ps[++K].Text;
    if (W == ",") {
      Line += ", ";
    } else if (W[0] == '\'' && Bytes && W.size() > 3) {
      for (size_t I = 1; I + 1 < W.size(); ++I)
        Line += (I > 1 ? ", " : "") + std::to_string((unsigned char)W[I]);
    } else if (W[0] == '\'') {
      std::optional<std::string> C = asmChar(P);
      if (!C)
        return std::nullopt;
      Line += *C;
    } else if (isLabelName(W)) {
      std::optional<std::string> L = asmLabel(P, A);
      if (!L)
        return std::nullopt;
      Line += *L;
    } else if (std::optional<uint64_t> N = intelNumber(W, Hex)) {
      Line += std::to_string(*N);
    } else if (isNameStart(W) && !Hex) {
      AsmRef R = asmName(P, W, false, A);
      if (R.K == AsmRef::None)
        return std::nullopt;
      if (R.K != AsmRef::Constant) {
        Diags.error(P.Loc, "expected a constant in an asm block, not '" + W +
                               "'");
        return std::nullopt;
      }
      Line += std::to_string(R.Value);
    } else if (W.size() == 1 && llvm::StringRef("+-*()").contains(W)) {
      Line += W;
    } else {
      Diags.error(P.Loc, "expected a constant in an asm block, not '" + W +
                             "'");
      return std::nullopt;
    }
  }
  return Line;
}

/// Is the `-` at K of an operand a sign, and not a subtraction?
static bool isAsmSign(llvm::ArrayRef<AsmPiece> Ps, size_t K) {
  if (K == 0)
    return true;
  std::string Before = Ps[K - 1].Text.lower();
  return llvm::is_contained({"(", "[", "+", "-", "*", "/", "shl", "shr", "and",
                             "or", "xor", "not", "mod"},
                            llvm::StringRef(Before));
}

/// One operand Ps in Intel's syntax, as LLVM has it (Written: the
/// instruction writes it; RegBytes: the size of another operand that is a
/// register, 16 for any vector register, or 0); nullopt: reported.
///
/// LLVM prints a memory operand of the block as its address in brackets, so
/// what else the source adds to the variable goes in brackets before it:
/// `dword ptr [A + rcx*4 + 8]` is `dword ptr [rcx*4 + 8]${0}`.
std::optional<std::string>
Checker::intelOperand(llvm::ArrayRef<AsmPiece> Ps, bool Written,
                      unsigned RegBytes, llvm::StringRef Mnemonic,
                      AsmText &A) {
  std::string Size, Mask, Segment;
  // {k1}, {z}, {1to16}
  auto Brace = llvm::find_if(Ps, [](const AsmPiece &P) {
    return P.Text == "{";
  });
  for (auto It = Brace; It != Ps.end(); ++It) {
    llvm::StringRef W = It->Text;
    W.consume_front("%");
    Mask += W.lower();
    if (W.starts_with_insensitive("k"))
      asmRegister(W.lower(), *It, Mnemonic, A);
  }
  Ps = Ps.take_front(Brace - Ps.begin());
  if (Ps.empty())
    return Mask;
  if (Ps.size() > 2 && Ps[1].Text.equals_insensitive("ptr"))
    if (llvm::StringRef S = x86::sizeName(Ps[0].Text.lower()); !S.empty()) {
      Size = S.str() + " ptr ";
      Ps = Ps.drop_front(2);
    }
  if (Ps.size() > 1 && (Ps[0].Text.equals_insensitive("short") ||
                        Ps[0].Text.equals_insensitive("near")))
    Ps = Ps.drop_front();
  if (Ps.size() > 2 && Ps[1].Text == ":") {
    Segment = Ps[0].Text.lower() + ":";
    Ps = Ps.drop_front(2);
  }

  std::string Terms;    // each after its sign
  bool Brackets = false, HasRegister = false;
  int Parens = 0;
  AsmRef Var;
  const AsmPiece *VarPiece = nullptr;
  std::string Sign, Term; // the current one
  auto Flush = [&] {
    if (!Term.empty())
      Terms += Sign.empty() ? (Terms.empty() ? Term : " + " + Term)
                            : " " + Sign + " " + Term;
    Term.clear();
    Sign.clear();
  };
  auto Add = [&](const llvm::Twine &T) {
    if (!Term.empty())
      Term += ' ';
    Term += T.str();
  };
  auto Bad = [&](const AsmPiece &P, const llvm::Twine &Text) {
    Diags.error(P.Loc, Text,
                {SourceRange(P.Loc,
                             P.Loc.getLocWithOffset((int)P.Text.size()))});
    return std::nullopt;
  };
  for (size_t K = 0; K < Ps.size(); ++K) {
    const AsmPiece &P = Ps[K];
    llvm::StringRef W = P.Text;
    std::string L = W.lower();
    if (W == "[" || W == "]") {
      Brackets = true;
      if (!Term.empty())
        Flush();
    } else if ((W == "+" || W == "-") && !Parens) {
      if (!Term.empty() || W == "-" || Sign.empty()) {
        std::string Before = Term.empty() ? Sign : "";
        Flush();
        Sign = (W == "-") != (Before == "-") ? "-" : "+";
      }
    } else if (W == "(" || W == ")") {
      Parens += W == "(" ? 1 : -1;
      Add(W);
    } else if (W == "*" || W == "/" || W == "+" || W == "-") {
      Add(W);
    } else if (W == "#") {
      return Bad(P, "'#' does not start a comment in an asm block: use '//' or "
                    "'{ }'");
    } else if (W[0] == '\'') {
      std::optional<std::string> C = asmChar(P);
      if (!C)
        return std::nullopt;
      Add(*C);
    } else if (isLabelName(W)) {
      std::optional<std::string> S = asmLabel(P, A);
      if (!S)
        return std::nullopt;
      Add(*S);
    } else if (L == "sizeof" || L == "type") {
      std::optional<int64_t> N = asmSizeOf(Ps, K);
      if (!N)
        return std::nullopt;
      Add(std::to_string(*N));
    } else if (L == "shl" || L == "shr" || L == "and" || L == "or" ||
               L == "xor" || L == "not" || L == "mod") {
      // LLVM's parser takes `3 + not not 5` as -10 and aborts at `not not 5`
      // and `- not 5`; it reads all of them well with parentheses
      if (L == "not" && K && (Ps[K - 1].Text.equals_insensitive("not") ||
                              (Ps[K - 1].Text == "-" && isAsmSign(Ps, K - 1))))
        return Bad(P, "'" + W + "' after '" + Ps[K - 1].Text +
                          "' needs parentheses in an asm block");
      Add(L);
    } else if (!A.whole(L).empty()) {
      asmHides(P, A);
      asmRegister(L, P, Mnemonic, A);
      HasRegister |= L != "rip";
      Add(L);
    } else if (A.X32 && !x86::wholeRegister(L).empty() &&
               !Cur->lookup(Ctx.getStrings().intern(L))) {
      return Bad(P, "'" + W + "' is not a register of 32-bit x86");
    } else if (W == "$" || llvm::isDigit(W[0]) || W[0] == '%') {
      bool Hex = W == "$" && K + 1 < Ps.size();
      std::optional<uint64_t> N = intelNumber(Hex ? Ps[++K].Text : W, Hex);
      if (!N)
        return Bad(P, "'" + W + (Hex ? Ps[K].Text : "") +
                          "' is not a number in an asm block");
      Add(std::to_string(*N));
    } else if (isNameStart(W) || (W[0] == '.' && isNameStart(W.drop_front()) &&
                                  K && Ps[K - 1].Text == "]")) {
      if (W[0] == '.') // [rax].TPoint.Y
        W = W.drop_front();
      AsmRef R = asmName(P, W, Written, A);
      if (R.K == AsmRef::None)
        return std::nullopt;
      if (R.K == AsmRef::Constant) {
        if (R.Value < 0)
          Add("(" + llvm::Twine(R.Value) + ")");
        else
          Add(llvm::Twine(R.Value));
        continue;
      }
      if (R.K == AsmRef::Register) {
        HasRegister = true;
        Add(asmParameter(R, x86::sizeOfRegister(Mnemonic) ? RegBytes : 0));
        if (R.Reg[0] != 'x')
          asmRegister(A.shown(R.Reg), P, Mnemonic, A);
        continue;
      }
      if (VarPiece)
        return Bad(P, "an operand can use one variable in an asm block, not '" +
                          VarPiece->Text + "' and '" + W + "'");
      if (!Term.empty() || Sign == "-" || Parens ||
          (K + 1 < Ps.size() && (Ps[K + 1].Text == "*" ||
                                 Ps[K + 1].Text == "/")))
        return Bad(P, "'" + W + "' can only be added to in an asm block");
      Var = R;
      VarPiece = &P;
      Sign.clear();
    } else {
      return Bad(P, "unexpected '" + W + "' in an operand of an asm block");
    }
  }
  Flush();
  // [rip + G] is G
  if (VarPiece && llvm::StringRef(Terms).starts_with("rip")) {
    Terms.erase(0, 3);
    if (llvm::StringRef(Terms).starts_with(" + "))
      Terms.erase(0, 3);
  }

  std::string N = "${" + std::to_string(Var.Index);
  if (Var.K == AsmRef::Routine) {
    if (Brackets || !Terms.empty() ||
        !(Mnemonic == "call" || Mnemonic.starts_with("j")))
      return Bad(*VarPiece, "a routine can only be called in an asm block: '" +
                                VarPiece->Text + "'");
    return N + ":c}";
  }
  if (!VarPiece) {
    if (!Brackets)
      return Size + Segment + Terms + Mask;
    if (Size.empty() && !RegBytes && Mnemonic != "lea" &&
        x86::sizeOfRegister(Mnemonic))
      return Bad(Ps[0], "this operand needs a size in an asm block, such as "
                        "'dword ptr'");
    return Size + Segment + "[" + Terms + "]" + Mask;
  }
  if (Var.Global && HasRegister && !A.X32)
    return Bad(*VarPiece, "a global variable cannot be indexed in an asm "
                          "block: load the address of '" +
                              VarPiece->Text + "' into a register with 'lea'");
  if (RegBytes && x86::sizeOfRegister(Mnemonic) && Size.empty()) {
    if (Terms.empty())
      asmCheckSize(*VarPiece, Mnemonic, RegBytes, Var);
  } else if (Size.empty() && Mnemonic != "lea" &&
             // (movups xmm0, V: an array is not used by the element there)
             (Var.Bytes || RegBytes < 16 || Mnemonic.contains("cvtsi2") ||
              Mnemonic.contains("cvtusi2"))) {
    Size = Var.Element == 1   ? "byte ptr "
           : Var.Element == 2 ? "word ptr "
           : Var.Element == 4 ? "dword ptr "
           : Var.Element == 8 ? "qword ptr "
                              : "";
  }
  std::string Offset = Var.Value ? " " + std::string(Var.Value < 0 ? "- " : "+ ") +
                                       std::to_string(std::abs(Var.Value))
                                 : "";
  std::string More =
      Terms.empty() ? "" : (Terms[0] == ' ' ? "" : " + ") + Terms;
  std::string Text;
  if (Var.K == AsmRef::Slot)
    Text = (A.X32 ? "[ebp" : "[rbp") + Offset + More + "]";
  else if (Var.K == AsmRef::Symbol && A.X32)
    Text = "[" + N + ":c}" + Offset + More + "]";
  else if (Var.K == AsmRef::Symbol)
    Text = "[rip + " + N + ":c}" + Offset + More + "]";
  else if (Offset.empty() && More.empty())
    Text = N + "}";
  else
    Text = "[" + std::to_string(Var.Value) + More + "]" + N + "}";
  return Size + Segment + Text + Mask;
}

/// The operands Ps of an instruction in Intel's syntax.
std::optional<std::string>
Checker::intelOperands(llvm::ArrayRef<AsmPiece> Ps, llvm::StringRef Mnemonic,
                       AsmText &A) {
  llvm::SmallVector<llvm::ArrayRef<AsmPiece>, 4> Operands;
  size_t From = 0;
  for (size_t K = 0; K <= Ps.size(); ++K)
    if (K == Ps.size() || Ps[K].Text == ",") {
      if (From == K) {
        Diags.error(K < Ps.size() ? Ps[K].Loc : Ps[K - 1].Loc,
                    "expected an operand in the asm block");
        return std::nullopt;
      }
      Operands.push_back(Ps.slice(From, K - From));
      From = K + 1;
    }
  auto Bytes = [&](llvm::ArrayRef<AsmPiece> O) -> unsigned {
    if (O.size() != 1)
      return 0;
    std::string L = O[0].Text.lower();
    if (unsigned N = x86::registerBytes(L))
      return N;
    if (std::string R = x86::wholeRegister(L);
        llvm::StringRef(R).starts_with("xmm") || R.starts_with("mm"))
      return 16;
    if (!A.Whole || !isNameStart(L))
      return 0;
    auto It = A.Places.find(Cur->lookup(Ctx.getStrings().intern(L)));
    if (It == A.Places.end() || It->second.Register.empty())
      return 0;
    auto *V = llvm::cast<VarDecl>(It->first);
    return V->isVarParam() || V->isConstRefParam() || !V->getType()
               ? A.pointerBytes()
               : (unsigned)sizeOfType(V->getType()).value_or(8);
  };
  if (Operands.size() == 2 && Operands[1].size() == 1 &&
      Operands[0].back().Text == "]" && Mnemonic.contains("mov"))
    A.Stored.insert(x86::wholeRegister(Operands[1][0].Text.lower()));
  if ((Operands[0].size() == 1 || Operands[0][1].Text == "{") &&
      x86::changesRegister(Mnemonic))
    A.Changed.insert(x86::wholeRegister(Operands[0][0].Text.lower()));
  std::string Line;
  for (size_t I = 0; I < Operands.size(); ++I) {
    unsigned Other = 0;
    for (size_t J = 0; J < Operands.size(); ++J)
      if (J != I && !Other)
        Other = Bytes(Operands[J]);
    std::optional<std::string> O =
        intelOperand(Operands[I], I == 0 && x86::writesLastOperand(Mnemonic),
                     Other, Mnemonic, A);
    if (!O)
      return std::nullopt;
    Line += (I ? ", " : " ") + *O;
  }
  return Line;
}

/// One instruction or directive of the block: Ps, without its labels.
void Checker::asmInstruction(llvm::ArrayRef<AsmPiece> Ps, AsmText &A) {
  std::string Line;
  size_t I = 0;
  std::string Mnemonic = Ps[0].Text.lower();
  while (!A.Arm && x86::isPrefix(Mnemonic) && I + 1 < Ps.size()) {
    Line += Mnemonic + " ";
    Mnemonic = Ps[++I].Text.lower();
  }
  const AsmPiece &Name = Ps[I];
  Ps = Ps.drop_front(I + 1);
  if (Mnemonic == ".noframe" && A.Whole && A.Template.empty() && Ps.empty()) {
    A.NoFrame = true; // Delphi's `nostackframe`
    return;
  }
  llvm::StringRef Data = A.Arm ? "" : x86::dataDirective(Mnemonic);
  bool Directive = Mnemonic[0] == '.';
  if (Data.empty() &&
      (Directive ? !x86::isDirective(Mnemonic) &&
                       !(A.Arm && Mnemonic == ".inst")
                 : !isNameStart(Mnemonic))) {
    Diags.error(Name.Loc,
                Directive ? "directive '" + Name.Text +
                                "' cannot be used in an asm block"
                          : "expected an instruction, found '" +
                                llvm::Twine(Name.Text) + "'",
                {SourceRange(Name.Loc, Name.Loc.getLocWithOffset(
                                           (int)Name.Text.size()))});
    return;
  }
  std::optional<std::string> Operands;
  if (A.Arm) {
    if (llvm::StringRef R = arm64::hiddenRegister(Mnemonic); !R.empty()) {
      A.use(R.str(), Name);
      A.Changed.insert(R.str());
    }
    Operands = armOperands(Ps, Mnemonic, Directive, A);
  } else if (!Data.empty() || (Directive && A.Intel)) {
    Mnemonic = Data.empty() ? Mnemonic : Data.str();
    Operands = Mnemonic.starts_with(".asci")
                   ? attOperands(Ps, Mnemonic, true, A)
                   : intelData(Ps, Mnemonic == ".byte", A);
  } else {
    size_t Count = Ps.empty() ? 0 : 1;
    for (const AsmPiece &P : Ps)
      Count += P.Text == ",";
    llvm::SmallVector<llvm::StringRef, 4> Hidden;
    x86::hiddenRegisters(Mnemonic, Count).split(Hidden, ' ', -1, false);
    for (llvm::StringRef R : Hidden) {
      if (A.X32 && A.whole(A.shown(R)).empty()) // (syscall's r11)
        continue;
      A.use(R.str(), Name);
      A.Changed.insert(R.str());
    }
    Operands = Ps.empty()   ? std::string()
               : A.Intel ? intelOperands(Ps, Mnemonic, A)
                         : attOperands(Ps, Mnemonic, Directive, A);
  }
  if (Operands)
    A.line(Line + Mnemonic + *Operands, Name.Loc);
}

/// The registers the block changes, as LLVM constraints; Listed: as the
/// --verbose report names them.
std::string Checker::asmRegisters(const AsmBlock &B, AsmText &A,
                                  std::string &Listed) {
  std::string Out;
  std::set<std::string> Done;
  auto Add = [&](llvm::StringRef Whole) {
    if (!Done.insert(Whole.str()).second)
      return;
    if (Whole == "st") {
      Out += ",~{st}";
      for (unsigned I = 1; I < 8; ++I)
        Out += ",~{st(" + std::to_string(I) + ")}";
    } else {
      Out += ",~{" + A.shown(Whole) + "}";
    }
  };
  auto List = [&](llvm::StringRef Name) {
    Listed += (Listed.empty() ? "" : ",") + Name.upper();
  };
  if (A.Whole) {
    if (B.HasRegisters)
      Diags.warning(B.RegistersLoc, "the list of registers means nothing here: a "
                                    "routine in asm keeps the registers it "
                                    "must keep itself");
  } else if (B.HasRegisters) {
    for (const AsmPiece &R : B.Registers) {
      std::string Whole = A.whole(R.Text.lower());
      if (Whole.empty() || Whole == "-") {
        Diags.error(R.Loc, Whole.empty()
                               ? "'" + R.Text + "' is not a register of " +
                                     A.processor()
                               : "an asm block must keep register '" +
                                     llvm::Twine(R.Text) + "'");
        continue;
      }
      Add(Whole);
      List(R.Text);
    }
  }
  // (without a list, or in the routine that the block calls)
  if (!A.Whole && (!B.HasRegisters || llvm::is_contained(A.Kinds,
                                                         AsmBlock::Routine))) {
    List("volatile");
    for (unsigned I = 0; A.Arm && I < 63; ++I)
      if (std::string N = I < 31 ? "x" + std::to_string(I)
                                 : "v" + std::to_string(I - 31);
          I != 18 && arm64::callChanges(N))
        Add(N);
    for (const char *R : {"rax", "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10",
                          "r11"})
      if (!A.Arm && (A.X32 ? R[2] == 'x' && A.mayChange(R)
                           : x86::callChanges(R, A.Windows)))
        Add(R);
    for (unsigned I = 0; !A.Arm && I < (A.X32 ? 8 : 32); ++I)
      Add("xmm" + std::to_string(I));
    for (unsigned I = 0; !A.Arm && I < 8; ++I)
      Add("k" + std::to_string(I));
  }
  for (auto &[Whole, P] : A.Used) {
    if (Done.count(Whole) || (A.Pushed.count(Whole) && A.Popped.count(Whole)))
      continue;
    llvm::StringRef Name = P.Text;
    Name.consume_front("%");
    // (as written; or a name of it that the instruction does not mention)
    bool Named = A.whole(Name.lower()) == Whole;
    if (A.Whole) {
      if (A.Changed.count(Whole) && !A.Stored.count(Whole) &&
          !A.mayChange(Whole))
        Diags.warning(P.Loc, "register '" + llvm::StringRef(A.shown(Whole)).upper() +
                                 "' must have its old value when the routine "
                                 "ends: " +
                                 (A.Arm ? "save it first and load it last"
                                        : "push it first and pop it last"));
    } else if (B.HasRegisters) {
      Diags.warning(P.Loc, (Named ? "register '" + Name.upper() + "' is"
                                  : "'" + Name.str() + "' changes register '" +
                                        llvm::StringRef(A.shown(Whole)).upper() +
                                        "', which is") +
                               " not in the asm block's list of registers; it "
                               "is taken as changed");
    }
    Add(Whole);
    List(Named ? Name.str() : A.shown(Whole));
  }
  return (A.Whole ? "" : Out) +
         (A.Arm ? ",~{memory},~{cc}" : ",~{memory},~{dirflag},~{fpsr},~{flags}");
}

/// The whole body of a routine: where its parameters are when it starts, by
/// the platform's calling convention, and the arguments of the call that
/// gives them to it.
void Checker::asmParameters(ProcCallStmt *S, AsmText &A) {
  RoutineDecl *R = CurRoutine;
  auto Error = [&](const Identifier &Id, const llvm::Twine &Text) {
    Diags.error(Id.Loc, Text, {Id.getRange()});
  };
  if (R->isAsync() || R->isIterator() || R->isConstructor() ||
      R->isDestructor() || R->isLambda())
    Error(R->getName(), "only an ordinary routine or method can have an asm "
                        "block as its body");
  static const char *const SysV[] = {"rdi", "rsi", "rdx", "rcx", "r8", "r9"};
  static const char *const Win64[] = {"rcx", "rdx", "r8", "r9"};
  unsigned Ints = 0, Reals = 0, Stack = 0;
  // 32-bit x86: Delphi's convention `register` has eax, edx and ecx for what
  // fits there, and the caller pushes the others from left to right; with
  // cdecl and stdcall all are on the stack, the first one at the top. The
  // routine takes them off the stack, but for cdecl.
  static const char *const Register32[] = {"rax", "rdx", "rcx"};
  bool Registers = !R->isCDecl() && R->getCallConv() == CallConv::Default;
  llvm::SmallVector<std::pair<VarDecl *, int64_t>, 8> Stack32;
  auto Param = [&](VarDecl *V, AsmBlock::OperandKind Kind) {
    bool Real = Kind == AsmBlock::Copy && V->getType()->isReal();
    unsigned &N = Real ? Reals : Ints;
    AsmText::Place P;
    if (A.X32) {
      int64_t Size = Kind == AsmBlock::Address || V->getType()->isStructured() ||
                             V->getType()->isPointer()
                         ? 4
                         : (int64_t)sizeOfType(V->getType()).value_or(4);
      if (!Real && Size <= 4 && Ints < 3 && Registers)
        P.Register = Register32[Ints++];
      else
        Stack32.push_back({V, (int64_t)llvm::alignTo(Size, 4)});
    } else if (A.Arm && N < 8) {
      P.Register = (Real ? "v" : "x") + std::to_string(N++);
    } else if (A.Arm) { // (macOS: each takes its own size there)
      int64_t Size = !A.Apple || Kind == AsmBlock::Address
                         ? 8
                         : (int64_t)sizeOfType(V->getType()).value_or(8);
      P.Offset = (int64_t)llvm::alignTo(Stack, Size);
      P.Caller = true;
      Stack = P.Offset + Size;
    } else if (A.Windows ? Ints < 4 : N < (Real ? 8 : 6)) {
      P.Register = Real        ? "xmm" + std::to_string(A.Windows ? Ints : N)
                   : A.Windows ? Win64[Ints]
                               : SysV[N];
      ++N;
      if (A.Windows && Real)
        ++Ints;
    } else { // (after the caller's rbp and the return address)
      P.Offset = 16 + (A.Windows ? 32 : 0) + 8 * (int64_t)Stack++;
    }
    A.Places[V] = P;
    auto *N2 = Ctx.create<NameRefExpr>(V->getName());
    N2->setDecl(V);
    N2->setType(V->getType());
    A.Args.push_back(N2);
    A.Kinds.push_back(Kind);
  };
  if (R->hasSelf()) {
    VarDecl *Self = R->getSelfVar();
    Param(Self, R->getClass() && R->getClass()->hasSelfByReference()
                    ? AsmBlock::Address
                    : AsmBlock::Copy);
  }
  for (VarDecl *V : R->getParams()) {
    Type *T = V->getType();
    if (!T || T->isError())
      continue;
    if (T->isOpenArray()) {
      Error(V->getName(), "a routine with an asm block as its body cannot have "
                          "an open array parameter yet: '" +
                              V->getName().Spelling + "'");
    } else if (V->isVarParam() || V->isConstRefParam() || T->isUntyped()) {
      Param(V, AsmBlock::Address);
    } else if (T->isOrdinal() || T->isReal() || T->isPointer() ||
               T->isClass() || T->isClassRef() || T->isAnsiString() ||
               T->isDynArray()) {
      Param(V, AsmBlock::Copy);
    } else if (V->isConstParam() && T->isStructured() &&
               (!T->isRecord() || sizeOfType(T).value_or(0) > 16)) {
      Param(V, AsmBlock::Address);
    } else {
      Error(V->getName(),
            "a routine with an asm block as its body cannot have parameter '" +
                V->getName().Spelling + "' of type " + quoted(T) +
                " yet: make it a 'constref' or 'var' parameter");
    }
  }
  if (Registers)
    std::reverse(Stack32.begin(), Stack32.end());
  int64_t At = 8; // (after the caller's ebp and the return address)
  for (auto &[V, Size] : Stack32) {
    A.Places[V].Offset = At;
    At += Size;
  }
  if (!R->isCDecl())
    A.Popped32 = At - 8;
  Type *T = R->isFunction() ? R->getResultType() : nullptr;
  if (T && !T->isError()) {
    if (!(T->isOrdinal() || T->isReal() || T->isPointer() || T->isClass() ||
          T->isClassRef()))
      Error(R->getName(), "a function with an asm block as its body cannot "
                          "return " + quoted(T) + " yet");
    auto *N = Ctx.create<NameRefExpr>(R->getResultVar()->getName());
    N->setDecl(R->getResultVar());
    N->setType(T);
    A.Args.push_back(N);
    A.Kinds.push_back(AsmBlock::Result);
    ResultAssigned.insert(R);
  }
  A.FirstSymbol = A.Args.size();
}

/// asmFrame for ARM64: x29 and x30 at the start of the frame, the variables
/// after them.
void Checker::armFrame(SourceLocation Begin, SourceLocation End, AsmText &A) {
  if (!A.NoFrame) {
    int64_t Size = (int64_t)llvm::alignTo(16 + A.FrameSize, 16);
    // (an instruction adds 12 bits, or 12 above those)
    llvm::SmallVector<std::string, 2> Parts;
    if (Size >> 12)
      Parts.push_back("#" + std::to_string(Size >> 12) + ", lsl #12");
    if (Size & 4095)
      Parts.push_back("#" + std::to_string(Size & 4095));
    std::string Text;
    for (const std::string &N : Parts)
      Text += "sub sp, sp, " + N + "\n\t";
    Text += "stp x29, x30, [sp]\n\tmov x29, sp";
    llvm::SmallVector<SourceLocation, 16> Lines(Parts.size() + 2, Begin);
    // The places counted from the frame's end, between two \1.
    llvm::SmallVector<llvm::StringRef, 8> Pieces;
    llvm::StringRef(A.Template).split(Pieces, '\1');
    std::string Body;
    for (size_t I = 0; I < Pieces.size(); ++I) {
      int64_t At = 0;
      if (I % 2 && !Pieces[I].getAsInteger(10, At))
        Body += std::to_string(Size + At);
      else
        Body += Pieces[I];
    }
    if (!Body.empty())
      Text += (Body[0] == '$' ? "\n" : "\n\t") + Body;
    Lines.append(A.Lines.begin(), A.Lines.end());
    A.Template = std::move(Text);
    A.Lines = std::move(Lines);
    if (A.ResultNamed) {
      VarDecl *V = CurRoutine->getResultVar();
      Type *T = V->getType();
      uint64_t Bytes = sizeOfType(T).value_or(8);
      A.line(llvm::Twine(Bytes == 1   ? "ldrb "
                         : Bytes == 2 ? "ldrh "
                                      : "ldr ") +
                 (T->isReal() ? Bytes == 4 ? "s0" : "d0"
                  : Bytes == 8 ? "x0"
                               : "w0") +
                 ", [x29, #" + llvm::Twine(A.Places[V].Offset) + "]",
             End);
    }
    A.line("mov sp, x29", End);
    A.line("ldp x29, x30, [sp]", End);
    for (const std::string &N : Parts)
      A.line("add sp, sp, " + N, End);
  }
  A.line("ret", End);
}

/// asmFrame for 32-bit x86. A real's result is in st(0), an Int64's in edx and
/// eax; the return takes the parameters off the stack.
void Checker::asmFrame32(SourceLocation Begin, SourceLocation End, AsmText &A) {
  bool I = A.Intel;
  if (!A.NoFrame) {
    std::string Text = I ? "push ebp\n\tmov ebp, esp"
                         : "pushl %ebp\n\tmovl %esp, %ebp";
    llvm::SmallVector<SourceLocation, 16> Lines(2, Begin);
    if (A.FrameSize) {
      std::string Size = std::to_string(llvm::alignTo(A.FrameSize, 16));
      Text += I ? "\n\tsub esp, " + Size : "\n\tsubl $$" + Size + ", %esp";
      Lines.push_back(Begin);
    }
    if (!A.Template.empty())
      Text += (A.Template[0] == '$' ? "\n" : "\n\t") + A.Template;
    Lines.append(A.Lines.begin(), A.Lines.end());
    A.Template = std::move(Text);
    A.Lines = std::move(Lines);
    if (A.ResultNamed) {
      VarDecl *V = CurRoutine->getResultVar();
      int64_t At = A.Places[V].Offset;
      uint64_t Bytes = sizeOfType(V->getType()).value_or(4);
      auto Load = [&](llvm::StringRef Intel, llvm::StringRef Att, int64_t At,
                      llvm::StringRef To) {
        A.line(I ? Intel + " ptr [ebp - " + llvm::Twine(-At) + "]"
                 : Att + " " + llvm::Twine(At) + "(%ebp)" + To,
               End);
      };
      if (V->getType()->isReal())
        Load(Bytes == 4 ? "fld dword" : "fld qword", Bytes == 4 ? "flds" : "fldl",
             At, "");
      else if (Bytes < 4)
        Load(Bytes == 1 ? "movzx eax, byte" : "movzx eax, word",
             Bytes == 1 ? "movzbl" : "movzwl", At, ", %eax");
      else
        Load("mov eax, dword", "movl", At, ", %eax");
      if (Bytes == 8 && !V->getType()->isReal())
        Load("mov edx, dword", "movl", At + 4, ", %edx");
    }
    A.line(I ? "mov esp, ebp" : "movl %ebp, %esp", End);
    A.line(I ? "pop ebp" : "popl %ebp", End);
  }
  std::string Pop = std::to_string(A.Popped32);
  A.line(!A.Popped32 ? (I ? "ret" : "retl")
         : I         ? "ret " + Pop
                     : "retl $$" + Pop,
         End);
}

/// The code around the text of a routine's whole body: its frame, the result
/// from its place there, and the return.
void Checker::asmFrame(SourceLocation Begin, AsmText &A) {
  SourceLocation End = A.Lines.empty() ? Begin : A.Lines.back();
  if (A.Arm)
    return armFrame(Begin, End, A);
  if (A.X32)
    return asmFrame32(Begin, End, A);
  if (!A.NoFrame) {
    std::string Size = std::to_string(llvm::alignTo(A.FrameSize, 16));
    std::string Text = A.Intel ? "push rbp\n\tmov rbp, rsp"
                               : "pushq %rbp\n\tmovq %rsp, %rbp";
    llvm::SmallVector<SourceLocation, 16> Lines(2, Begin);
    if (A.FrameSize) {
      Text += A.Intel ? "\n\tsub rsp, " + Size : "\n\tsubq $$" + Size + ", %rsp";
      Lines.push_back(Begin);
    }
    if (!A.Template.empty())
      Text += (A.Template[0] == '$' ? "\n" : "\n\t") + A.Template;
    Lines.append(A.Lines.begin(), A.Lines.end());
    A.Template = std::move(Text);
    A.Lines = std::move(Lines);
    if (A.ResultNamed) {
      VarDecl *V = CurRoutine->getResultVar();
      int64_t At = A.Places[V].Offset;
      Type *T = V->getType();
      uint64_t Bytes = sizeOfType(T).value_or(8);
      std::string M = T->isReal() ? (Bytes == 4 ? "movss" : "movsd")
                      : Bytes < 4 ? "movzx"
                                  : "mov";
      std::string To = T->isReal() ? "xmm0" : Bytes == 8 ? "rax" : "eax";
      std::string Name = Bytes == 1   ? "byte"
                         : Bytes == 2 ? "word"
                         : Bytes == 4 ? "dword"
                                      : "qword";
      if (A.Intel)
        A.line(M + " " + To + ", " + Name + " ptr [rbp - " +
                   llvm::Twine(-At) + "]",
               End);
      else
        A.line((M == "movzx" ? Bytes == 1 ? "movzbl" : "movzwl"
                : M == "mov" ? Bytes == 8 ? "movq" : "movl"
                             : M.c_str()) +
                   llvm::Twine(" ") + llvm::Twine(At) + "(%rbp), %" + To,
               End);
    }
    A.line(A.Intel ? "mov rsp, rbp" : "movq %rbp, %rsp", End);
    A.line(A.Intel ? "pop rbp" : "popq %rbp", End);
  }
  A.line(A.Intel ? "ret" : "retq", End);
}

/// asm ... end: the statement gets its operands, as the var arguments of an
/// external routine, and the block its LLVM text.
void Checker::checkAsm(ProcCallStmt *S) {
  AsmBlock &B = *S->getAsm();
  llvm::Triple T(LangOpts.Triple);
  if (!LangOpts.Triple.empty() && !T.isX86() &&
      T.getArch() != llvm::Triple::aarch64) {
    Diags.error(S->getBeginLoc(),
                "asm blocks are for x86-64, ARM64 and 32-bit x86 only, and this "
                "program is built for " +
                    llvm::Twine(T.getArchName()) +
                    ": put it between {$ifdef CPUX86_64} (or CPUAARCH64, "
                    "CPUX86) and {$endif}",
                {S->getCallee().getRange()});
    if (B.Whole && CurRoutine)
      ResultAssigned.insert(CurRoutine);
    for (const AsmPiece &P : B.Pieces) // the variables that it names are used
      if (auto *V = llvm::dyn_cast_or_null<VarDecl>(Cur->lookup(
              Ctx.getStrings().intern(P.Text.split('.').first.lower()))))
        Used.insert(V);
    return;
  }
  if (LangOpts.Safe == SafeLevel::Verified && !isUnsafe(S->getBeginLoc()))
    Diags.error(S->getBeginLoc(),
                B.Whole ? "with --safe=verified a routine's body cannot be an asm "
                          "block: put the block inside 'unsafe' in its body"
                        : "with --safe=verified an asm block must be inside "
                          "'unsafe'",
                {S->getCallee().getRange()});
  warnUnsafe(S->getBeginLoc(), "asm block outside 'unsafe'",
             {S->getCallee().getRange()});

  // The instructions: a line, or a part of one between semicolons.
  llvm::SmallVector<llvm::SmallVector<AsmPiece, 8>, 16> Instructions(1);
  for (const AsmPiece &P : B.Pieces)
    if (P.Text.empty() || P.Text == ";")
      Instructions.emplace_back();
    else
      Instructions.back().push_back(P);
  AsmText A;
  A.Arm = T.getArch() == llvm::Triple::aarch64;
  A.Apple = T.isOSDarwin();
  A.X32 = T.getArch() == llvm::Triple::x86;
  if (A.Arm)
    B.Intel = false;
  A.Intel = B.Intel;
  A.Whole = B.Whole;
  A.NoFrame = B.NoFrame;
  if (B.Whole && B.ABI == AsmBlock::PlatformABI)
    B.ABI = CurRoutine->getAsmABI();
  A.Windows = B.ABI == AsmBlock::PlatformABI ? T.isOSWindows()
                                             : B.ABI == AsmBlock::MicrosoftABI;
  if (B.Whole)
    asmParameters(S, A);
  auto IsLabel = [](llvm::ArrayRef<AsmPiece> Ps) {
    return Ps.size() > 1 && Ps[1].Text == ":";
  };
  for (llvm::ArrayRef<AsmPiece> Ps : Instructions)
    for (; IsLabel(Ps); Ps = Ps.drop_front(2)) {
      llvm::StringRef L = Ps[0].Text;
      if (!isLabelName(L) || L.drop_front(1).contains('.') ||
          (L[0] == '.' && L.size() < 3))
        Diags.error(Ps[0].Loc,
                    A.Intel || A.Arm ? "a label in an asm block must start with '@' or "
                              "'.L', such as '@loop'"
                            : "a label in an asm block must start with '.L', "
                              "such as '.Lloop'");
      else if (!A.Labels.try_emplace(asmLabelKey(L), Ps[0].Loc).second)
        Diags.error(Ps[0].Loc, "label '" + L + "' is defined twice in this asm "
                               "block");
    }
  for (llvm::ArrayRef<AsmPiece> Ps : Instructions) {
    for (; IsLabel(Ps); Ps = Ps.drop_front(2)) {
      if (!A.Labels.count(asmLabelKey(Ps[0].Text))) // (a wrong one, reported)
        continue;
      if (!A.Template.empty())
        A.Template += "\n";
      A.Template += labelSymbol(Ps[0].Text) + ":";
      A.Lines.push_back(Ps[0].Loc);
    }
    if (!Ps.empty())
      asmInstruction(Ps, A);
  }
  std::string Listed;
  std::string Clobbers = asmRegisters(B, A, Listed);
  if (B.Whole)
    asmFrame(S->getBeginLoc(), A);

  B.Template = Ctx.getStrings().intern(A.Template);
  B.Clobbers = Ctx.getStrings().intern(Clobbers);
  B.Operands = Ctx.copyArray<AsmBlock::OperandKind>(A.Kinds);
  B.Lines = Ctx.copyArray<SourceLocation>(A.Lines);
  B.Refs = Ctx.copyArray<Expr *>(A.Refs);
  S->setArgs(Ctx.copyArray<Expr *>(A.Args));

  // The routine it is to the analyses: external, nothing known of it.
  llvm::SmallVector<VarDecl *, 8> Params;
  for (AsmBlock::OperandKind K : A.Kinds) {
    auto *P = Ctx.create<VarDecl>(predeclaredName("operand"), nullptr,
                                  K == AsmBlock::Copy || K == AsmBlock::Fixed ||
                                          K == AsmBlock::Routine
                                      ? VarDecl::ConstParam
                                      : VarDecl::VarParam);
    P->setType(Ctx.getUntypedType());
    Params.push_back(P);
  }
  auto *R = Ctx.create<RoutineDecl>(S->getBeginLoc(), S->getCallee(),
                                    /*IsFunction=*/false,
                                    Ctx.copyArray<VarDecl *>(Params),
                                    /*HasParamList=*/true, nullptr, nullptr,
                                    /*IsForward=*/false);
  R->setExternal("");
  S->setDecl(R);

  if (Directives && !CheckingInterfaceOnly)
    Directives->mark(SafetyMark::AsmBlock, S->getBeginLoc(),
                     ((CurRoutine ? CurRoutine->getName().Spelling
                                  : llvm::StringRef()) +
                      "|" + A.processor() + "|" +
                      (A.Arm ? "|" : B.Intel ? "Intel|" : "AT&T|") + Listed +
                      (B.Whole ? "|whole" : ""))
                         .str());
}
