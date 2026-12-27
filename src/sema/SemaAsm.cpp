// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//===- SemaAsm.cpp - asm blocks -------------------------------------------===//
//
// `asm ... end ['EAX', ...]` becomes LLVM inline assembly: this file resolves
// the names in the text, says which registers the block changes, and writes
// the template. Code generation emits it; LLVM's assembler checks it.
//
//===----------------------------------------------------------------------===//

#include "Checker.h"
#include "p3/Basic/AsmX86.h"
#include "llvm/TargetParser/Triple.h"

#include <set>

using namespace p3;
using namespace p3::detail;

/// An asm block being translated.
struct p3::detail::AsmText {
  std::string Template; ///< LLVM's: $$ is a dollar, ${N} operand N
  llvm::SmallVector<SourceLocation, 16> Lines;
  llvm::SmallVector<Expr *, 8> Args;
  llvm::SmallVector<AsmBlock::OperandKind, 8> Kinds;
  std::map<Decl *, unsigned> Operand; ///< each variable is one operand
  llvm::StringMap<SourceLocation> Labels; ///< .Lname, as defined
  /// The registers the text uses, in the order they are met, and where (a
  /// whole register, its name as written); those it pushes and pops.
  llvm::SmallVector<std::pair<std::string, AsmPiece>, 8> Used;
  std::set<std::string> Pushed, Popped;

  void use(std::string Whole, AsmPiece P) {
    for (auto &[W, X] : Used)
      if (W == Whole)
        return;
    Used.push_back({std::move(Whole), P});
  }
};

static bool isNameStart(llvm::StringRef W) {
  return !W.empty() && (llvm::isAlpha(W[0]) || W[0] == '_');
}

/// Variable or constant N of an operand: an operand of the block, or the
/// constant's value (WantConst). Memory: N is the whole operand, a memory operand;
/// Written: the instruction writes it.
std::string Checker::asmName(const AsmPiece &P, bool WantConst, bool Memory,
                             bool Written, llvm::StringRef Mnemonic,
                             AsmText &A) {
  Identifier Id{Ctx.getStrings().intern(P.Text.lower()), P.Text, P.Loc};
  WithContext *W = nullptr;
  if (P.Text.contains('.')) {
    Diags.error(P.Loc, "a field or a unit's name cannot be used in an asm "
                       "block yet: '" + P.Text + "'",
                {Id.getRange()});
    return "";
  }
  Decl *D = Cur->lookup(Id.Name, &W);
  if (!D) {
    diagUndeclared(Id);
    return "";
  }
  auto Cannot = [&](const llvm::Twine &What) {
    Diags.error(P.Loc, What + " cannot be used in an asm block yet: '" +
                           P.Text + "'",
                {Id.getRange()});
    return "";
  };
  if (W || llvm::isa<FieldDecl>(D))
    return Cannot("a field");
  auto *V = llvm::dyn_cast<VarDecl>(D);
  if (!V) {
    if (!llvm::isa<ConstDecl>(D))
      return Cannot(llvm::isa<RoutineDecl>(D) || llvm::isa<BuiltinDecl>(D)
                        ? "a routine"
                        : "this name");
    if (!WantConst) {
      Diags.error(P.Loc, "a constant needs '$' in an asm block: '$" + P.Text +
                             "'",
                  {Id.getRange()});
      return "";
    }
    auto *N = Ctx.create<NameRefExpr>(Id);
    Type *T = check(N);
    std::optional<Constant> C = T->isOrdinal() ? fold(N) : std::nullopt;
    if (!C)
      return T->isError() ? "" : Cannot("a constant that is not an ordinal");
    return std::to_string(C->Value.Int);
  }
  if (WantConst) {
    Diags.error(P.Loc, "'" + P.Text + "' is a variable: only a constant can "
                       "follow '$' in an asm block",
                {Id.getRange()});
    return "";
  }
  if (!Memory) {
    Diags.error(P.Loc, "variable '" + P.Text +
                           "' must be a whole operand in an asm block",
                {Id.getRange()});
    return "";
  }
  if (V->getOwner() && V->getOwner() != CurRoutine)
    return Cannot("a variable of an enclosing routine");
  auto [It, New] = A.Operand.try_emplace(V, A.Args.size());
  bool Loop = llvm::any_of(ActiveFors, [&](const ActiveFor &F) {
    return F.Var == V;
  });
  AsmBlock::OperandKind Kind =
      V->isVarParam() || V->isConstRefParam() ? AsmBlock::Address
      : V->isConstParam() || V->isReadOnly() || Loop ? AsmBlock::Copy
                                                     : AsmBlock::Variable;
  auto *N = Ctx.create<NameRefExpr>(Id);
  Type *T = checkAllowingUntyped(N);
  if (T->isError())
    return "";
  bool Scalar = T->isOrdinal() || T->isReal() || T->isPointer();
  bool Plain = Kind == AsmBlock::Address &&
               (T->isUntyped() ||
                ((T->isRecord() || T->isArray()) && !isManaged(T) &&
                 !containsOwned(T)));
  if (!Scalar && !Plain)
    return Cannot("a variable of type " + quoted(T));
  if (Kind != AsmBlock::Variable && Written) {
    if (Kind == AsmBlock::Address)
      Diags.error(P.Loc, "'" + P.Text + "' is a variable's address here: load "
                         "it into a register and write through that",
                  {Id.getRange()});
    else if (Loop)
      checkNotForControlVar(N);
    else
      checkModifiable(N);
    return "";
  }
  if (Kind == AsmBlock::Variable && !checkModifiable(N))
    return "";
  unsigned Size = x86::operandSize(Mnemonic);
  std::optional<uint64_t> Bytes =
      Kind == AsmBlock::Address ? 8 : sizeOfType(T);
  if (Size && Bytes && Size > *Bytes)
    Diags.warning(P.Loc, "'" + Mnemonic + "' uses " + llvm::Twine(Size) +
                             " bytes of memory, but '" + P.Text + "' has " +
                             llvm::Twine(*Bytes),
                  {Id.getRange()});
  if (New) {
    markAliasedBase(N);
    A.Args.push_back(N);
    A.Kinds.push_back(Kind);
  }
  return "${" + std::to_string(It->second) + "}";
}

/// One instruction or directive of the block: Ps, without its labels.
void Checker::asmInstruction(llvm::ArrayRef<AsmPiece> Ps, AsmText &A) {
  std::string Line;
  size_t I = 0;
  std::string Mnemonic = Ps[0].Text.lower();
  while (x86::isPrefix(Mnemonic) && I + 1 < Ps.size()) {
    Line += Mnemonic + " ";
    Mnemonic = Ps[++I].Text.lower();
  }
  const AsmPiece &Name = Ps[I];
  bool Directive = Mnemonic[0] == '.';
  if (Directive ? !x86::isDirective(Mnemonic) : !isNameStart(Mnemonic)) {
    Diags.error(Name.Loc,
                Directive ? "directive '" + Name.Text +
                                "' cannot be used in an asm block"
                          : "expected an instruction, found '" +
                                llvm::Twine(Name.Text) + "'",
                {SourceRange(Name.Loc, Name.Loc.getLocWithOffset(
                                           (int)Name.Text.size()))});
    return;
  }
  Line += Mnemonic;
  llvm::SmallVector<llvm::StringRef, 4> Hidden;
  x86::hiddenRegisters(Mnemonic).split(Hidden, ' ', -1, false);
  for (llvm::StringRef R : Hidden)
    A.use(R.str(), Name);
  Ps = Ps.drop_front(I + 1);
  auto Is = [&](size_t K, llvm::StringRef T) {
    return K < Ps.size() && Ps[K].Text == T;
  };
  bool Constant = Directive, AfterWord = true;
  for (size_t K = 0; K < Ps.size(); ++K) {
    const AsmPiece &P = Ps[K];
    llvm::StringRef W = P.Text;
    std::string Out;
    bool Word = true;
    if (W == "#") {
      Diags.error(P.Loc, "'#' does not start a comment in an asm block: use "
                         "'//' or '{ }'");
      return;
    }
    if (W == "$") {
      Constant = true;
      Out = "$$";
    } else if (W == ",") {
      Constant = Directive;
      Out = ", ";
      Word = false;
    } else if (W[0] == '%' && W.size() > 1) {
      Out = W.lower();
      std::string Whole = x86::wholeRegister(llvm::StringRef(Out).drop_front());
      if (!Whole.empty() && Whole != "-") {
        if (llvm::StringRef(Mnemonic).starts_with("push"))
          A.Pushed.insert(Whole);
        else if (llvm::StringRef(Mnemonic).starts_with("pop") &&
                 !llvm::StringRef(Mnemonic).starts_with("popcnt"))
          A.Popped.insert(Whole);
        A.use(Whole, P);
      }
    } else if (W[0] == '\'') { // 'c': its code
      if (W.size() != 3) {
        Diags.error(P.Loc, "expected one character between the quotes in an "
                           "asm block (text goes between double quotes)");
        return;
      }
      Out = std::to_string((unsigned char)W[1]);
    } else if (W[0] == '"') {
      for (char C : W)
        Out += C == '$' ? "$$" : std::string(1, C);
    } else if (W.starts_with_insensitive(".l")) {
      if (!A.Labels.count(W)) {
        Diags.error(P.Loc, "label '" + W + "' is not defined in this asm block");
        return;
      }
      Out = "${:private}asm_" + W.drop_front(2).str() + "_${:uid}";
    } else if (isNameStart(W)) {
      // G(%rip), a global as Free Pascal has it: G
      bool Rip = Is(K + 1, "(") && K + 2 < Ps.size() &&
                 Ps[K + 2].Text.equals_insensitive("%rip") && Is(K + 3, ")");
      size_t Next = Rip ? K + 4 : K + 1;
      bool Whole = (K == 0 || Is(K - 1, ",") || Is(K - 1, "*")) &&
                   (Next == Ps.size() || Is(Next, ","));
      // (N(%rax): a constant is a displacement)
      bool Displacement = Is(K + 1, "(") || Is(K + 1, "+") || Is(K + 1, "-") ||
                          (K && (Is(K - 1, "+") || Is(K - 1, "-")));
      Out = asmName(P, Constant ||
                           (Displacement && !Rip &&
                            llvm::isa_and_nonnull<ConstDecl>(
                                Cur->lookup(Ctx.getStrings().intern(W.lower())))),
                    Whole,
                    Next == Ps.size() && x86::writesLastOperand(Mnemonic),
                    Mnemonic, A);
      if (Out.empty())
        return;
      K = Next - 1;
    } else if (llvm::isDigit(W[0])) {
      Out = W.str();
    } else {
      Out = W.str();
      Word = false;
    }
    if (AfterWord && (Word || K == 0))
      Line += ' ';
    Line += Out;
    AfterWord = Word && W != "$";
  }
  if (!A.Template.empty())
    A.Template += "\n\t";
  A.Template += Line;
  A.Lines.push_back(Name.Loc);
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
      Out += (",~{" + Whole + "}").str();
    }
  };
  auto List = [&](llvm::StringRef Name) {
    Listed += (Listed.empty() ? "" : ",") + Name.upper();
  };
  bool Windows = llvm::Triple(LangOpts.Triple).isOSWindows();
  if (B.HasRegisters) {
    for (const AsmPiece &R : B.Registers) {
      std::string Whole = x86::wholeRegister(R.Text.lower());
      if (Whole.empty() || Whole == "-") {
        Diags.error(R.Loc, Whole.empty()
                               ? "'" + R.Text + "' is not a register of x86-64"
                               : "an asm block must keep register '" +
                                     llvm::Twine(R.Text) + "'");
        continue;
      }
      Add(Whole);
      List(R.Text);
    }
  } else {
    List("volatile");
    for (const char *R : {"rax", "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10",
                          "r11"})
      if (x86::callChanges(R, Windows))
        Add(R);
    for (unsigned I = 0; I < 32; ++I)
      Add("xmm" + std::to_string(I));
    for (unsigned I = 0; I < 8; ++I)
      Add("k" + std::to_string(I));
  }
  for (auto &[Whole, P] : A.Used) {
    if (Done.count(Whole) || (A.Pushed.count(Whole) && A.Popped.count(Whole)))
      continue;
    llvm::StringRef Name = P.Text;
    bool Named = Name.consume_front("%");
    if (B.HasRegisters)
      Diags.warning(P.Loc, (Named ? "register '" + Name.upper() + "' is"
                                  : "'" + Name.str() + "' changes register '" +
                                        llvm::StringRef(Whole).upper() +
                                        "', which is") +
                               " not in the asm block's list of registers; it "
                               "is taken as changed");
    Add(Whole);
    List(Named ? Name : llvm::StringRef(Whole));
  }
  return Out + ",~{memory},~{dirflag},~{fpsr},~{flags}";
}

/// asm ... end: the statement gets its operands, as the var arguments of an
/// external routine, and the block its LLVM text.
void Checker::checkAsm(ProcCallStmt *S) {
  AsmBlock &B = *S->getAsm();
  llvm::Triple T(LangOpts.Triple);
  if (!LangOpts.Triple.empty() && T.getArch() != llvm::Triple::x86_64) {
    Diags.error(S->getBeginLoc(),
                "asm blocks are for x86-64 only, and this program is built for " +
                    llvm::Twine(T.getArchName()) +
                    ": put it between {$ifdef CPUX86_64} and {$endif}",
                {S->getCallee().getRange()});
    return;
  }
  if (LangOpts.Safe == SafeLevel::Verified && !isUnsafe(S->getBeginLoc()))
    Diags.error(S->getBeginLoc(),
                "with --safe=verified an asm block must be inside 'unsafe'",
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
  auto IsLabel = [](llvm::ArrayRef<AsmPiece> Ps) {
    return Ps.size() > 1 && Ps[1].Text == ":";
  };
  for (llvm::ArrayRef<AsmPiece> Ps : Instructions)
    for (; IsLabel(Ps); Ps = Ps.drop_front(2)) {
      llvm::StringRef L = Ps[0].Text;
      if (!L.starts_with_insensitive(".l") || L.size() < 3 ||
          L.drop_front(1).contains('.'))
        Diags.error(Ps[0].Loc, "a label in an asm block must start with '.L', "
                               "such as '.Lloop'");
      else if (!A.Labels.try_emplace(L, Ps[0].Loc).second)
        Diags.error(Ps[0].Loc, "label '" + L + "' is defined twice in this asm "
                               "block");
    }
  for (llvm::ArrayRef<AsmPiece> Ps : Instructions) {
    for (; IsLabel(Ps); Ps = Ps.drop_front(2)) {
      if (!A.Labels.count(Ps[0].Text)) // (a wrong one, reported)
        continue;
      if (!A.Template.empty())
        A.Template += "\n";
      A.Template += "${:private}asm_" + Ps[0].Text.drop_front(2).str() +
                    "_${:uid}:";
      A.Lines.push_back(Ps[0].Loc);
    }
    if (!Ps.empty())
      asmInstruction(Ps, A);
  }
  std::string Listed;
  std::string Clobbers = asmRegisters(B, A, Listed);

  B.Template = Ctx.getStrings().intern(A.Template);
  B.Clobbers = Ctx.getStrings().intern(Clobbers);
  B.Operands = Ctx.copyArray<AsmBlock::OperandKind>(A.Kinds);
  B.Lines = Ctx.copyArray<SourceLocation>(A.Lines);
  S->setArgs(Ctx.copyArray<Expr *>(A.Args));

  // The routine it is to the analyses: external, nothing known of it.
  llvm::SmallVector<VarDecl *, 8> Params;
  for (AsmBlock::OperandKind K : A.Kinds) {
    auto *P = Ctx.create<VarDecl>(predeclaredName("operand"), nullptr,
                                  K == AsmBlock::Copy ? VarDecl::ConstParam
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
                      "|x86-64|AT&T|" + Listed)
                         .str());
}
